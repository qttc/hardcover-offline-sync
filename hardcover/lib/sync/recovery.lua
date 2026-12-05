local Planner = require("hardcover/lib/sync/planner")

-- A request cut off mid-flight left its action in 'sending': settle it against what the plan saw on the server.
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
  end)
end

return Recovery
