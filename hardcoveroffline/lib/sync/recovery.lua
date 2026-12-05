local Planner = require("hardcoveroffline/lib/sync/planner")

-- An action that failed this many times stays failed and waits in "Needs attention".
local MAX_ATTEMPTS = 5

-- A request cut off mid-flight left its action in 'sending': settle it against what the plan saw on the server.
-- Failed actions get another try; attempts and last_error stay for the history.
local Recovery = {}

function Recovery.settle(store)
  store:transaction(function()
    for _, action in ipairs(store:actionsInState("sending")) do
      local link = store:activeLink(action.book_id)
      local arrived, remote_id = Planner.onServer(action, link and link.remote_seen, link and link.edition_pages)
      if arrived then
        store:markSent(action.id, remote_id, action.payload)
      else
        store:setActionState(action.id, "pending")
      end
    end
    store:retryFailed(MAX_ATTEMPTS)
  end)
end

return Recovery
