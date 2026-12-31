-- Store part: plan items, the send queue and runs. Mixed into store.lua, which owns the connection and helpers.
local FINISHED = require("hardcoveroffline/lib/constants/hardcover").STATUS.FINISHED

local Plan = {}

local ATTENTION_STATES = "'unlinked', 'needs_confirm', 'no_pages', 'conflict', 'error'"
local REVIEW_STATES = "'new', 'matched', 'unlinked', 'needs_confirm'"

-- A status that used up its attempts holds its whole book: what follows it would land without the user's status.
local STATUS_GAVE_UP = [[
  EXISTS(SELECT 1 FROM action gave_up WHERE gave_up.link_id = %s AND gave_up.type = 'status'
    AND gave_up.state = 'failed' AND gave_up.attempts >= %d)
]]

-- What the engine may send now: a book the user decided (a status action on its link) or one the shelf already
-- agrees with. A conflict or a shared Hardcover book waits for the user's choice.
local function linkSendable(max_attempts)
  return [[
    link.confirmed = 1 AND coalesce(plan_item.state, 'new') NOT IN ('conflict', 'needs_confirm')
      AND (plan_item.state = 'in_sync'
        OR EXISTS(SELECT 1 FROM action decided WHERE decided.link_id = link.id AND decided.type = 'status'))
      AND NOT ]] .. STATUS_GAVE_UP:format("link.id", max_attempts)
end

-- The link is the outer loop (CROSS JOIN keeps SQLite from reordering): its checks run once per link, not once
-- per action, 10 times cheaper on a two-month backlog. action.book_id puts the lookup on action_book_state.
local function sendable(max_attempts)
  return [[
    FROM link LEFT JOIN plan_item ON plan_item.book_id = link.book_id
      CROSS JOIN action ON action.book_id = link.book_id AND action.link_id = link.id
      JOIN book ON book.id = link.book_id
    WHERE link.active = 1 AND action.state = 'pending' AND ]] .. linkSendable(max_attempts)
end

function Plan:pendingBooks()
  return self.queryRows("SELECT DISTINCT book.id, book.title " .. sendable(self.MAX_ATTEMPTS) .. " ORDER BY book.title")
end

-- Calendar days with reading that wait: a day read in two books counts once.
function Plan:pendingDays()
  return self.queryRow("SELECT count(DISTINCT substr(action.key, 7)) AS days " .. sendable(self.MAX_ATTEMPTS)
    .. " AND action.type = 'day'").days
end

-- An action stuck in 'sending' counts too: only a run settles it (Recovery), so the run must not be skipped.
-- One on a replaced link does not: the run settles it as superseded, nothing goes out for it.
function Plan:pendingCount()
  return self.queryRow("SELECT (SELECT count(*) " .. sendable(self.MAX_ATTEMPTS) .. [[)
    + (SELECT count(*) FROM action JOIN link ON link.id = action.link_id
      WHERE action.state = 'sending' AND link.active = 1) AS count]]).count
end

-- Per book with an active link: records as pendingCount counts them, and what kind they are. Flat days are settled
-- as skipped and are not here: the user hears of them only in the book's history. group (a volume group key or a
-- lone book's id) narrows it to that book.
-- link_state is grouped, so SQLite computes it once per link before the actions are read.
local function pendingRows(self, group)
  local only = group and "AND coalesce(link.volume_group, link.book_id) = ?" or ""
  local sql = ([[
    WITH link_state AS (
      SELECT link.id, link.book_id, link.volume_group, coalesce((%s), 0) AS sendable
      FROM link LEFT JOIN plan_item ON plan_item.book_id = link.book_id
      WHERE link.active = 1 %s GROUP BY link.id),
    entry AS (
      SELECT link.book_id, link.volume_group, action.type, action.key, action.state, action.sent_at,
        link.sendable AND action.state = 'pending' AS sendable
      FROM link_state link CROSS JOIN action ON action.link_id = link.id)
    SELECT book_id, book.title, volume_group, sum(sendable) + sum(state = 'sending') AS records,
      group_concat(DISTINCT CASE WHEN sendable AND type = 'day' THEN substr(key, 7) END) AS dates,
      sum(sendable AND type = 'status') AS statuses,
      sum(sendable AND type = 'rating') AS ratings, sum(sendable AND type = 'quote') AS quotes,
      max(sent_at) AS last_sent,
      substr(min(CASE WHEN sendable AND type = 'day' THEN key END), 7) AS first_day,
      substr(max(CASE WHEN sendable AND type = 'day' THEN key END), 7) AS last_day
    FROM entry JOIN book ON book.id = entry.book_id GROUP BY book_id
  ]]):format(linkSendable(self.MAX_ATTEMPTS), only)
  if group then
    return self.queryRows(sql, group)
  end
  return self.queryRows(sql)
end

local function earliest(a, b)
  return a and (not b or a < b) and a or b
end

local function latest(a, b)
  return a and (not b or a > b) and a or b
end

local COUNTS = { "records", "statuses", "ratings", "quotes" }

-- A volume group is one book under its lead, the last volume; leads caches it per group.
local function leadOf(self, row, leads)
  if not row.volume_group then
    return row
  end
  if not leads[row.volume_group] then
    local members = self:volumeGroup(row.book_id)
    leads[row.volume_group] = members and members[#members] or row
  end
  return leads[row.volume_group]
end

-- Keyed by the book_id of the book or of its group's lead. days counts dates: a date read in two volumes goes out
-- once (Volumes.mergeDays), so it counts once.
local function pendingByBook(self, group)
  local books, leads, dates = {}, {}, {}
  for _, row in ipairs(pendingRows(self, group)) do
    local lead = leadOf(self, row, leads)
    local book = books[lead.book_id] or { book_id = lead.book_id, title = lead.title, days = 0 }
    books[lead.book_id], dates[lead.book_id] = book, dates[lead.book_id] or {}
    for date in (row.dates or ""):gmatch("[^,]+") do
      book.days = book.days + (dates[lead.book_id][date] and 0 or 1)
      dates[lead.book_id][date] = true
    end
    for _, field in ipairs(COUNTS) do
      book[field] = (book[field] or 0) + row[field]
    end
    book.first_day, book.last_day = earliest(row.first_day, book.first_day), latest(row.last_day, book.last_day)
    book.last_sent = latest(row.last_sent, book.last_sent)
  end
  return books
end

-- The pending view every screen shows: books with something to send, and the totals.
function Plan:pendingSummary()
  local summary = { books = {}, records = 0, days = self:pendingDays(), last_sync = self:lastSync() }
  for _, book in pairs(pendingByBook(self)) do
    if book.records > 0 then
      table.insert(summary.books, book)
      summary.records = summary.records + book.records
    end
  end
  table.sort(summary.books, function(a, b) return (a.title or "") < (b.title or "") end)
  return summary
end

-- Only the book's own rows: the whole view reads every action of every linked book.
function Plan:bookPending(book_id)
  local members, link = self:volumeGroup(book_id), self:activeLink(book_id)
  local lead = members and members[#members].book_id or book_id
  return pendingByBook(self, link and link.volume_group or book_id)[lead]
    or { records = 0, days = 0, statuses = 0, ratings = 0, quotes = 0 }
end

-- For the reminder on book close, cheaper than pendingSummary: the count, the oldest record and whether a finished
-- book waits among them.
function Plan:pendingSince()
  local since = self.queryRow("SELECT count(*) AS records, min(action.occurred_at) AS oldest, "
    .. "count(DISTINCT CASE WHEN action.type = 'day' THEN substr(action.key, 7) END) AS days "
    .. sendable(self.MAX_ATTEMPTS))
  since.finished = false
  for _, status in ipairs(self.queryRows("SELECT action.payload " .. sendable(self.MAX_ATTEMPTS)
    .. " AND action.type = 'status'")) do
    since.finished = since.finished or status.payload.status_id == FINISHED
  end
  return since
end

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
    local lead = leadOf(self, row, leads)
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
        book[field] = latest(row[field], book[field])
      end
      book.first_day = earliest(row.first_day, book.first_day)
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
  ]]):format(REVIEW_STATES))) do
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
  ]]):format(all and "1 = 1" or "plan_item.state IN (" .. REVIEW_STATES .. ")"))
end

return Plan
