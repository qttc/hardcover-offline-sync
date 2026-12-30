-- Store part: the action journal. Mixed into store.lua, which owns the connection and helpers.
local Actions = {}

-- A changed payload of an already sent or skipped action (a day read further) goes back to the queue; a flat day
-- loses its mark, FlatDays judges it again.
-- An action in flight keeps the payload being sent; the new one waits in next_payload and becomes the queued
-- payload once the send settles, so the user's latest choice is never lost. Changing it back clears the wait.
function Actions:upsertAction(action)
  self.run([[
    INSERT INTO action(book_id, link_id, read_no, type, key, payload, occurred_at, source)
    VALUES(?, ?, ?, ?, ?, ?, ?, ?)
    ON CONFLICT(link_id, key) DO UPDATE SET
      next_payload = CASE WHEN state = 'sending' AND payload IS NOT excluded.payload THEN excluded.payload END,
      payload = CASE WHEN state = 'sending' THEN payload ELSE excluded.payload END,
      occurred_at = excluded.occurred_at,
      state = CASE WHEN state IN ('sent', 'skipped', 'failed') THEN 'pending' ELSE state END,
      last_error = CASE WHEN last_error = 'flat' THEN NULL ELSE last_error END
    WHERE (payload IS NOT excluded.payload OR next_payload IS NOT NULL) AND state != 'superseded'
  ]], action.book_id, action.link_id, action.read_no or 1, action.type, action.key, self.encode(action.payload),
    action.occurred_at, action.source)
end

-- The send of an action settled: a payload recorded meanwhile goes to the queue.
local function queueNext(self, action_id)
  self.run([[
    UPDATE action SET payload = next_payload, next_payload = NULL, state = 'pending'
    WHERE id = ? AND next_payload IS NOT NULL
  ]], action_id)
end

function Actions:pendingActions(book_id)
  return self.queryRows([[
    SELECT action.* FROM action JOIN link ON link.id = action.link_id
    WHERE action.book_id = ? AND action.state = 'pending' AND link.active = 1 AND link.confirmed = 1
    ORDER BY action.occurred_at, action.id
  ]], book_id)
end

function Actions:markSending(action_id, run_id)
  self.run("UPDATE action SET state = 'sending', attempts = attempts + 1, run_id = ? WHERE id = ?", run_id, action_id)
end

function Actions:markSent(action_id, remote_id, sent_payload)
  self.run([[
    UPDATE action SET state = 'sent', remote_id = ?, sent_payload = ?, sent_at = ?, last_error = NULL
    WHERE id = ?
  ]], remote_id, self.encode(sent_payload), os.time(), action_id)
  queueNext(self, action_id)
end

function Actions:markFailed(action_id, err)
  self.run("UPDATE action SET state = 'failed', last_error = ? WHERE id = ?", tostring(err), action_id)
  queueNext(self, action_id)
end

-- A failed action goes back to the queue at the start of a run until it has used up its attempts.
function Actions:retryFailed()
  self.run("UPDATE action SET state = 'pending' WHERE state = 'failed' AND attempts < ?", self.MAX_ATTEMPTS)
end

-- A superseded action's link is gone: a choice waiting in next_payload is not queued on it.
function Actions:setActionState(action_id, state)
  self.run("UPDATE action SET state = ? WHERE id = ?", state, action_id)
  if state ~= "sending" and state ~= "superseded" then
    queueNext(self, action_id)
  end
end

-- Only a waiting day or one settled flat can change in FlatDays.settle.
function Actions:hasDaysToSettle(book_id)
  return self.queryRow([[
    SELECT 1 AS found FROM action WHERE book_id = ? AND state IN ('pending', 'skipped') AND type = 'day'
      AND (state = 'pending' OR last_error = 'flat') LIMIT 1
  ]], book_id) ~= nil
end

-- Day actions of a link in date order, for FlatDays.
function Actions:dayActions(link_id)
  return self.queryRows([[
    SELECT * FROM action WHERE link_id = ? AND type = 'day' AND state != 'superseded'
    ORDER BY key
  ]], link_id)
end

function Actions:setFlat(action_id, flat)
  self.run("UPDATE action SET state = ?, last_error = ? WHERE id = ?", flat and "skipped" or "pending",
    flat and "flat" or nil, action_id)
end

function Actions:actionsInState(state)
  return self.queryRows("SELECT * FROM action WHERE state = ?", state)
end

-- The book's history: every action of every link, newest first.
function Actions:bookActions(book_id)
  return self.queryRows("SELECT * FROM action WHERE book_id = ? ORDER BY occurred_at DESC, id DESC", book_id)
end

return Actions
