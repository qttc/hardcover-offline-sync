local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")

local STATUS = HARDCOVER.STATUS

-- A volume group as Hardcover sees it: one read over all volumes. Day actions keep each volume's own share in
-- the payload; here it becomes the share of the whole, weighted by KOReader page counts.
local Volumes = {}

local function shares(members)
  local total, missing = 0, false
  for _, member in ipairs(members) do
    total = total + (member.pages or 0)
    missing = missing or not member.pages or member.pages <= 0
  end
  local result, base = {}, 0
  for i, member in ipairs(members) do
    local share = missing and 1 / #members or member.pages / total
    result[member.book_id] = { base = base, share = share, index = i }
    base = base + share
  end
  return result
end

-- nil for a book alone. Start: the first volume's first day (or an earlier date the user gave it); finish: the
-- last volume's finish date (its last reading day unless the user set one), only when that volume is finished.
-- Never the day of the sync.
function Volumes.of(store, book_id)
  local members = store:volumeGroup(book_id)
  if not members then
    return nil
  end
  local first, last = members[1], members[#members]
  local first_item = store:planItem(first.book_id) or {}
  local last_item = store:planItem(last.book_id) or {}
  local started = first.first_at
  if first_item.started_at and (not started or first_item.started_at < started) then
    started = first_item.started_at
  end
  local finished = last_item.status == STATUS.FINISHED and (last_item.finished_at or last.last_at) or nil
  return { members = members, shares = shares(members), lead = last.book_id, first_at = first.first_at,
    last_at = last.last_at or last_item.finished_at, dates = { started_at = started, finished_at = finished } }
end

-- A group has one status and rating, its lead's: a finished earlier volume does not finish the book.
function Volumes.overruled(view, action)
  return view ~= nil and action.book_id ~= view.lead and (action.type == "status" or action.type == "rating")
end

local function copy(action, payload)
  local result = {}
  for k, v in pairs(action) do
    result[k] = v
  end
  result.payload = payload
  return result
end

-- The action as the group sends it: a day with the share of the whole, a read with the group's dates.
function Volumes.scale(view, action)
  local place = view and view.shares[action.book_id]
  if not place or (action.type ~= "day" and action.type ~= "read") then
    return action
  end
  local payload = action.payload or {}
  if action.type == "read" then
    return copy(action, { started_at = view.dates.started_at, finished_at = view.dates.finished_at,
      over = payload.over })
  end
  local scaled = {}
  for k, v in pairs(payload) do
    scaled[k] = v
  end
  scaled.pct = place.base + place.share * (payload.pct or 0)
  return copy(action, scaled)
end

-- One record per calendar day: a day read in two volumes keeps the later volume's value. Returns the days to
-- send, by date, and the overtaken ones.
function Volumes.mergeDays(view, days)
  local by_date, overtaken = {}, {}
  for _, day in ipairs(days) do
    local date = day.key:sub(#"day:1:" + 1)
    local kept = by_date[date]
    if not kept then
      by_date[date] = day
    elseif view.shares[day.book_id].index > view.shares[kept.book_id].index then
      table.insert(overtaken, kept)
      by_date[date] = day
    else
      table.insert(overtaken, day)
    end
  end
  local merged = {}
  for _, day in pairs(by_date) do
    table.insert(merged, day)
  end
  table.sort(merged, function(a, b) return a.key < b.key end)
  return merged, overtaken
end

return Volumes
