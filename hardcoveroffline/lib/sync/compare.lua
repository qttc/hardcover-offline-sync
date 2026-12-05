local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")
local PageMapper = require("hardcoveroffline/lib/page_mapper")

local STATUS = HARDCOVER.STATUS
-- Want → Reading → Read/DNF: a status further down the chain wins over a server change.
local STATUS_RANK = { [STATUS.TO_READ] = 1, [STATUS.READING] = 2, [STATUS.FINISHED] = 3, [STATUS.DNF] = 3 }

-- Local actions against the shelf: what already arrived, what would overwrite the user's own changes.
local Compare = {}

function Compare.isoDate(ts)
  return ts and os.date("%Y-%m-%d", ts)
end

-- user_book_reads come ordered by id, the last one is the current read.
function Compare.lastRead(user_book)
  local reads = user_book and user_book.user_book_reads
  return reads and reads[#reads]
end

-- Whether the server already holds what the action would send, and the remote id it lives under.
-- Progress goes out in ascending order, so a server page at or past the day's page means the day arrived.
function Compare.onServer(action, user_book, edition_pages)
  if not user_book then
    return false
  end
  local payload = action.payload or {}
  local read = Compare.lastRead(user_book)
  if action.type == "status" then
    return user_book.status_id == payload.status_id, user_book.id
  elseif action.type == "rating" then
    return user_book.rating == payload.rating, user_book.id
  elseif action.type == "day" then
    return read ~= nil and edition_pages ~= nil
      and (read.progress_pages or 0) >= PageMapper.mapPct(payload.pct, edition_pages), read and read.id
  elseif action.type == "read" then
    for _, remote_read in ipairs(user_book.user_book_reads or {}) do
      if remote_read.started_at == Compare.isoDate(payload.started_at) then
        return true, remote_read.id
      end
    end
  end
  return false
end

-- What the shelf looked like when the plugin last had a say: the snapshot the user overrode on a conflict card
-- (payload.over), or remote_seen once a status of the link went out. Before that a legacy or newly matched shelf
-- may hold the user's own website changes, so nothing is known and a difference is a conflict, not an overwrite.
local function baseline(action, link)
  return action.payload.over or (link.status_sent == 1 and link.remote_seen or nil)
end

-- An existing finish date on the server is never changed without the user's word on the conflict card.
local function finishConflict(action, user_book)
  local read = Compare.lastRead(user_book)
  local over = action.payload.over
  return read ~= nil and read.finished_at ~= nil and read.finished_at ~= Compare.isoDate(action.payload.finished_at)
    and not (over and over.finished_at == read.finished_at)
end

function Compare.isConflict(action, link, user_book)
  if not user_book then
    return false
  end
  local seen = baseline(action, link)
  if action.type == "rating" then
    return user_book.rating ~= nil and (not seen or seen.rating ~= user_book.rating)
  elseif action.type == "read" then
    return finishConflict(action, user_book)
  end
  local changed_on_server = not seen or seen.status_id ~= user_book.status_id
  return action.type == "status" and changed_on_server
    and (STATUS_RANK[action.payload.status_id] or 0) <= (STATUS_RANK[user_book.status_id] or 0)
end

-- A read the server already holds with these dates: started no later and the same finish.
function Compare.readCovered(action, user_book)
  local read = Compare.lastRead(user_book)
  local started = Compare.isoDate(action.payload.started_at)
  return read ~= nil and read.started_at ~= nil and (not started or read.started_at <= started)
    and read.finished_at == Compare.isoDate(action.payload.finished_at)
end

-- The shelf as the card shows it: «On the shelf: Read, rated 5, no dates».
function Compare.remoteSummary(user_book)
  if not user_book then
    return nil
  end
  local read = Compare.lastRead(user_book) or {}
  local has_dates = false
  for _, r in ipairs(user_book.user_book_reads or {}) do
    has_dates = has_dates or r.started_at ~= nil or r.finished_at ~= nil
  end
  return { status_id = user_book.status_id, rating = user_book.rating, reads = #(user_book.user_book_reads or {}),
    has_dates = has_dates, started_at = read.started_at, finished_at = read.finished_at,
    progress_pages = read.progress_pages }
end

return Compare
