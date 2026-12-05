local Compare = require("hardcoveroffline/lib/sync/compare")

local JOURNAL = { quote = true, note = true }

-- A request cut off mid-flight left its action in 'sending': settle it against what the plan saw on the server.
-- Failed actions get another try; attempts and last_error stay for the history.
local Recovery = {}

-- Journal entries are not in the shelf answer: they stay in 'sending' for journal() to look up.
function Recovery.settle(store)
  store:transaction(function()
    for _, action in ipairs(store:actionsInState("sending")) do
      local link = store:activeLink(action.book_id)
      local arrived, remote_id = Compare.onServer(action, link and link.remote_seen, link and link.edition_pages)
      if arrived then
        store:markSent(action.id, remote_id, action.payload)
      elseif not JOURNAL[action.type] then
        store:setActionState(action.id, "pending")
      end
    end
    store:retryFailed()
  end)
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
      if found then
        store:markSent(action.id, found.id, action.payload)
      else
        store:setActionState(action.id, "pending")
      end
    end
  end
end

return Recovery
