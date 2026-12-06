local PageMapper = require("hardcoveroffline/lib/page_mapper")
local Volumes = require("hardcoveroffline/lib/sync/volumes")

-- A day whose progress maps to no new page of the Hardcover edition (1746 pages on the reader, 497 in the
-- edition) would be skipped online as already there; it is settled offline so every count leaves it out.
local FlatDays = {}

local function higher(a, b)
  return a and (not b or a > b) and a or b
end

-- Days of the book, or of its whole volume group in reading order.
local function groupDays(store, book_id, view)
  local days = {}
  for _, member in ipairs(view and view.members or { { book_id = book_id } }) do
    local link = store:activeLink(member.book_id)
    for _, day in ipairs(link and store:dayActions(link.id) or {}) do
      table.insert(days, day)
    end
  end
  return days
end

-- Settles the pending days of the book and of its volume group; a flat day no longer flat (an edition with more
-- pages) is pending again. daily = 0 sends only the last day, so only sent days are its baseline.
-- Returns the number of days settled flat now.
function FlatDays.settle(store, book_id)
  local view = Volumes.of(store, book_id)
  local lead = view and view.lead or book_id
  local link = store:activeLink(lead)
  local pages = link and link.edition_pages
  local only_sent = (store:planItem(lead) or {}).daily == 0
  local settled, top = 0, nil
  store:transaction(function()
    for _, day in ipairs(groupDays(store, book_id, view)) do
      local page = pages and PageMapper.mapPct(Volumes.scale(view, day).payload.pct or 0, pages)
      -- The page the day went out with; it stays when the day grows and goes back to the queue.
      local own = day.sent_payload and day.sent_payload.progress_pages
      local was_flat = day.state == "skipped" and day.last_error == "flat"
      if day.state == "pending" or was_flat then
        local base = higher(top, own)
        local flat = page ~= nil and base ~= nil and page <= base
        if flat ~= was_flat then
          store:setFlat(day.id, flat)
          settled = settled + (flat and 1 or 0)
        end
      end
      top = higher(top, higher(own, not only_sent and page or nil))
    end
  end)
  return settled
end

return FlatDays
