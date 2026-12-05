-- Store part: plan items, the send queue and runs. Mixed into store.lua, which owns the connection and helpers.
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
local function sendable(max_attempts)
  return [[
    FROM action JOIN link ON link.id = action.link_id JOIN book ON book.id = action.book_id
      LEFT JOIN plan_item ON plan_item.book_id = action.book_id
    WHERE action.state = 'pending' AND link.active = 1 AND link.confirmed = 1
      AND coalesce(plan_item.state, 'new') NOT IN ('conflict', 'needs_confirm')
      AND (plan_item.state = 'in_sync'
        OR EXISTS(SELECT 1 FROM action decided WHERE decided.link_id = link.id AND decided.type = 'status'))
      AND NOT ]] .. STATUS_GAVE_UP:format("link.id", max_attempts)
end

function Plan:pendingBooks()
  return self.queryRows("SELECT DISTINCT book.id, book.title " .. sendable(self.MAX_ATTEMPTS) .. " ORDER BY book.title")
end

-- An action stuck in 'sending' counts too: only a run settles it (Recovery), so the run must not be skipped.
-- One on a replaced link does not: the run settles it as superseded, nothing goes out for it.
function Plan:pendingCount()
  return self.queryRow("SELECT (SELECT count(*) " .. sendable(self.MAX_ATTEMPTS) .. [[)
    + (SELECT count(*) FROM action JOIN link ON link.id = action.link_id
      WHERE action.state = 'sending' AND link.active = 1) AS count]]).count
end

function Plan:hasSuccessfulRun()
  return self.queryRow("SELECT 1 AS ok FROM sync_run WHERE result = 'ok' LIMIT 1") ~= nil
end

function Plan:startRun()
  self.run("INSERT INTO sync_run(started_at) VALUES(?)", os.time())
  return self.lastInsertId()
end

function Plan:finishRun(run_id, result, sent, failed)
  self.run("UPDATE sync_run SET finished_at = ?, result = ?, sent = ?, failed = ? WHERE id = ?",
    os.time(), result, sent, failed, run_id)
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
    SELECT book.*, plan_item.state AS plan_state,
      EXISTS(SELECT 1 FROM action WHERE action.book_id = book.id AND action.state = 'failed') AS has_failed
    FROM book LEFT JOIN plan_item ON plan_item.book_id = book.id
    WHERE plan_item.state IN (%s) OR has_failed
    ORDER BY book.title
  ]]):format(ATTENTION_STATES))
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
