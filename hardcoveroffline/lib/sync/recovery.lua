local Compare = require("hardcoveroffline/lib/sync/compare")
local Log = require("hardcoveroffline/lib/debug_log")
local Volumes = require("hardcoveroffline/lib/sync/volumes")

local JOURNAL = { quote = true, note = true }

-- A request cut off mid-flight left its action in 'sending': settle it against what the plan saw on the server.
-- Failed actions get another try; attempts and last_error stay for the history.
local Recovery = {}

-- Journal entries are not in the shelf answer: they stay in 'sending' for journal() to look up. An action of a
-- link replaced since has nowhere to go. A choice recorded while the request was out (next_payload) was not
-- compared with the shelf by this run's plan: its book waits for the next one. Returns those books' ids as a set.
function Recovery.settle(store)
  local held = {}
  store:transaction(function()
    for _, action in ipairs(store:actionsInState("sending")) do
      local link = store:activeLink(action.book_id)
      -- A volume's day is compared as the share of the whole group: that is what was sent.
      local sent_as = link and Volumes.scale(Volumes.of(store, action.book_id), action) or action
      local arrived, remote_id = Compare.onServer(sent_as, link and link.remote_seen, link and link.edition_pages)
      Log.event("recovery", { action_id = action.id, found = arrived })
      if not (link and link.id == action.link_id) then
        store:setActionState(action.id, "superseded")
      elseif arrived then
        store:markSent(action.id, remote_id, action.payload)
      elseif not JOURNAL[action.type] then
        if action.next_payload then
          held[action.book_id] = true
        end
        store:setActionState(action.id, "pending")
      end
    end
    store:retryFailed()
  end)
  return held
end

-- An insert_reading_journal repeated after a lost answer is a second entry: the book's entries are asked first.
-- A failed lookup leaves the action in 'sending', so it is neither sent twice nor lost.
function Recovery.journal(engine)
  local store = engine.store
  for _, action in ipairs(store:actionsInState("sending")) do
    local link = store:activeLink(action.book_id)
    local book = store:book(action.book_id)
    local entries = link and engine:send(book, nil, "findJournalEntries", link.hc_book_id, engine:userId())
    if entries then
      local found
      for _, entry in ipairs(entries) do
        if entry.event == action.type and entry.entry == action.payload.entry then
          found = entry
        end
      end
      Log.event("recovery", { action_id = action.id, found = found ~= nil })
      if found then
        store:markSent(action.id, found.id, action.payload)
      else
        store:setActionState(action.id, "pending")
      end
    end
  end
end

return Recovery
