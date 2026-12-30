-- Store part: plan items and runs. Mixed into store.lua, which owns the connection and helpers.
-- substr(action.key, 7) is the date of a day action: its key is "day:1:2025-11-03".
local _t = require("hardcoveroffline/lib/table_util")

local Plan = {}

local ATTENTION_STATES = "'unlinked', 'needs_confirm', 'no_pages', 'conflict', 'error'"
-- The same set as Reconcile.UNDECIDED.
local UNDECIDED_STATES = "'new', 'matched', 'unlinked', 'needs_confirm'"

function Plan:lastSync()
  return self.queryRow("SELECT max(finished_at) AS at FROM sync_run WHERE result = 'ok'").at
end

function Plan:hasSuccessfulRun()
  return self:lastSync() ~= nil
end

function Plan:startRun()
  self.run("INSERT INTO sync_run(started_at) VALUES(?)", os.time())
  return self.lastInsertId()
end

-- A run that went through ends a snooze of the offer to send: what is read after it is new.
function Plan:finishRun(run_id, result, sent, failed)
  self.run("UPDATE sync_run SET finished_at = ?, result = ?, sent = ?, failed = ? WHERE id = ?",
    os.time(), result, sent, failed, run_id)
  if result == "ok" then
    self:meta("sync_snoozed_until", 0)
  end
end

local OUTCOME_COUNTS = { "sent", "failed", "days" }
local OUTCOME_LATEST = { "last_day", "pages", "pages_before", "status_id", "status_at", "rating", "last_at", "error" }

-- A volume group is one book of the run under its lead, as in the pending view; its status and rating are the
-- lead's, the other volumes' are never sent.
local function foldVolumes(self, rows)
  local books, by_id, leads = {}, {}, {}
  for _, row in ipairs(rows) do
    local lead = self:leadOf(row, leads)
    local book = by_id[lead.book_id]
    if not book then
      row.book_id, row.title = lead.book_id, lead.title
      by_id[lead.book_id] = row
      table.insert(books, row)
    else
      for _, field in ipairs(OUTCOME_COUNTS) do
        book[field] = book[field] + row[field]
      end
      for _, field in ipairs(OUTCOME_LATEST) do
        book[field] = _t.greatest(row[field], book[field])
      end
      book.first_day = _t.least(row.first_day, book.first_day)
    end
  end
  return books
end

-- Per book, what the run sent and what failed in it: days and their range, the page reached and the page sent
-- before the run, the status and rating that went out. Days only carry progress_pages in sent_payload.
-- +before.state keeps SQLite off action_state, which would read every sent action of every book per group: the
-- page sent before goes through the link's own actions instead.
function Plan:runOutcome(run_id)
  return foldVolumes(self, self.queryRows([[
    SELECT book.id AS book_id, book.title, book.authors, link.edition_pages, link.volume_group,
      sum(action.state = 'sent') AS sent, sum(action.state = 'failed') AS failed,
      sum(action.state = 'sent' AND action.type = 'day') AS days,
      substr(min(CASE WHEN action.state = 'sent' AND action.type = 'day' THEN action.key END), 7) AS first_day,
      substr(max(CASE WHEN action.state = 'sent' AND action.type = 'day' THEN action.key END), 7) AS last_day,
      max(CASE WHEN action.state = 'sent' THEN json_extract(action.sent_payload, '$.progress_pages') END) AS pages,
      (SELECT max(json_extract(before.sent_payload, '$.progress_pages')) FROM action before
        WHERE before.link_id = link.id AND before.type = 'day' AND +before.state = 'sent'
          AND before.run_id < ?) AS pages_before,
      max(CASE WHEN action.state = 'sent' AND action.type = 'status'
        THEN json_extract(action.payload, '$.status_id') END) AS status_id,
      max(CASE WHEN action.state = 'sent' AND action.type = 'status' THEN action.occurred_at END) AS status_at,
      max(CASE WHEN action.state = 'sent' AND action.type = 'rating'
        THEN json_extract(action.payload, '$.rating') END) AS rating,
      max(CASE WHEN action.state = 'sent' THEN action.occurred_at END) AS last_at,
      max(CASE WHEN action.state = 'failed' THEN action.last_error END) AS error
    FROM action JOIN book ON book.id = action.book_id JOIN link ON link.id = action.link_id
    WHERE action.run_id = ? AND action.state IN ('sent', 'failed')
    GROUP BY action.book_id
  ]], run_id, run_id))
end

-- The run's times and the last successful run before it: «after 11 days offline», «first sync».
function Plan:runInfo(run_id)
  return self.queryRow([[
    SELECT started_at, finished_at,
      (SELECT max(finished_at) FROM sync_run before WHERE before.result = 'ok' AND before.id < sync_run.id) AS previous
    FROM sync_run WHERE id = ?
  ]], run_id)
end

function Plan:planItem(book_id)
  return self.queryRow("SELECT * FROM plan_item WHERE book_id = ?", book_id)
end

function Plan:savePlanItem(item)
  local stmt = self.prepared([[
    INSERT OR REPLACE INTO plan_item(book_id, state, candidates, suggest_status, suggest_reason, suggest_params,
      status, started_at, finished_at, rating, daily, decided_at, remote, volume_of)
    VALUES(:book_id, :state, :candidates, :suggest_status, :suggest_reason, :suggest_params,
      :status, :started_at, :finished_at, :rating, :daily, :decided_at, :remote, :volume_of)
  ]])
  local values = {}
  for k, v in pairs(item) do
    values[k] = self.JSON_FIELDS[k] and self.encode(v) or v
  end
  values.state = values.state or "new"
  values.daily = item.daily ~= nil and self.bool(item.daily and item.daily ~= 0) or nil -- read back as 0/1
  stmt:bindkv(values):step()
end

function Plan:attention()
  return self.queryRows(([[
    SELECT book.*, plan_item.state AS plan_state, plan_item.remote,
      EXISTS(SELECT 1 FROM action WHERE action.book_id = book.id AND action.state = 'failed') AS has_failed
    FROM book LEFT JOIN plan_item ON plan_item.book_id = book.id
    WHERE plan_item.state IN (%s) OR has_failed
    ORDER BY book.title
  ]]):format(ATTENTION_STATES))
end

-- md5 of every book the wizard is done with: decided, in sync with the shelf or skipped.
function Plan:settledMd5s()
  local settled = {}
  for _, row in ipairs(self.queryRows(([[
    SELECT book.md5 FROM book JOIN plan_item ON plan_item.book_id = book.id
    WHERE book.md5 IS NOT NULL AND plan_item.state NOT IN (%s)
  ]]):format(UNDECIDED_STATES))) do
    settled[row.md5] = true
  end
  return settled
end

-- Books still without a decision, as the last plan left them. The ones without a match are in attention.
function Plan:newBookCount()
  return self.queryRow("SELECT count(*) AS n FROM plan_item WHERE state IN ('new', 'matched')").n
end

-- Books the wizard still has to show, most recently opened first.
-- all: every book with a plan item, for «Wizard» opened from the menu to go over the books again.
function Plan:reviewItems(all)
  return self.queryRows(([[
    SELECT plan_item.*, book.title, book.authors, book.md5, book.source, book.last_open
    FROM plan_item JOIN book ON book.id = plan_item.book_id
    WHERE %s
    ORDER BY book.last_open DESC
  ]]):format(all and "1 = 1" or "plan_item.state IN (" .. UNDECIDED_STATES .. ")"))
end

return Plan
