local json = require("json")

local HARDCOVER = require("hardcover/lib/constants/hardcover")
local PageMapper = require("hardcover/lib/page_mapper")
local Planner = require("hardcover/lib/sync/planner")

-- ARCHITECTURE §5: what one book sends and in which order. Mixed into the engine, which owns send, sent and skip.
local Steps = {}

local function isoTime(ts)
  return ts and os.date("!%Y-%m-%dT%H:%M:%SZ", ts)
end

-- Only the latest status goes out; earlier ones were overtaken locally.
function Steps:groupActions(book, actions)
  local groups = { days = {}, journal = {} }
  for _, action in ipairs(actions) do
    if action.type == "day" then
      table.insert(groups.days, action)
    elseif action.type == "quote" or action.type == "note" then
      table.insert(groups.journal, action)
    else
      if action.type == "status" and groups.status then
        self:skip(book, groups.status)
      end
      groups[action.type] = action
    end
  end
  return groups
end

-- v0: insert_user_book creates a read started today; it comes back in the answer.
-- A book already on the shelf gets update_user_book by id: an assignment, safe to repeat, no second read.
function Steps:sendShelf(book, ctx, status, first_day)
  if ctx.user_book_id and not status then
    return true
  end
  local object = { status_id = status and status.payload.status_id or HARDCOVER.STATUS.READING,
    edition_id = ctx.link.hc_edition_id }
  local user_book
  if ctx.user_book_id then
    user_book = self:send(book, status, "updateUserBook", ctx.user_book_id, object)
  else
    local occurred_at = first_day and first_day.occurred_at or status and status.occurred_at
    object.book_id, object.privacy_setting_id = ctx.link.hc_book_id, self:privacy()
    object.action_at = isoTime(occurred_at)
    user_book = self:send(book, status, "insertUserBook", object)
  end
  if not user_book then
    return false
  end
  self.store:saveRemote(ctx.link.id, user_book, not ctx.user_book_id)
  ctx.user_book_id = user_book.id
  ctx.read = Planner.lastRead(user_book) or ctx.read
  self:sent(book, status, user_book.id, object)
  return true
end

-- Puts the real started_at on the read; finished_at waits for the last day when days follow.
function Steps:sendRead(book, ctx, read_action, days)
  if not read_action and (ctx.read or #days == 0) then
    return true
  end
  local dates = { started_at = ctx.started_at, edition_id = ctx.link.hc_edition_id }
  if #days == 0 then
    dates.finished_at = ctx.finished_at
  end
  local method, target_id = "insertRead", ctx.user_book_id
  if ctx.read then
    method, target_id = "updateRead", ctx.read.id
  end
  local result = self:send(book, read_action, method, target_id, dates)
  if not result then
    return false
  end
  ctx.read = ctx.read or { id = result }
  self:sent(book, read_action, ctx.read.id, dates)
  return true
end

-- Each update is a separate progress event dated action_at (v0); daily = 0 sends only the last day.
function Steps:sendDays(book, ctx, days, daily)
  local pages = ctx.link.edition_pages
  if #days == 0 or not pages or not ctx.read then
    return true
  end
  local first = daily == 0 and #days or 1
  for i = 1, first - 1 do
    self:skip(book, days[i])
  end
  for i = first, #days do
    local day = days[i]
    local dates = { started_at = ctx.started_at, edition_id = ctx.link.hc_edition_id,
      progress_pages = PageMapper.mapPct(day.payload.pct, pages), action_at = isoTime(day.occurred_at),
      finished_at = i == #days and ctx.finished_at or nil }
    if not self:send(book, day, "updateRead", ctx.read.id, dates) then
      return false
    end
    self:sent(book, day, ctx.read.id, dates)
  end
  return true
end

function Steps:sendRating(book, ctx, rating)
  if not rating then
    return true
  end
  if not self:send(book, rating, "updateRating", ctx.user_book_id, rating.payload.rating) then
    return false
  end
  self:sent(book, rating, ctx.user_book_id, rating.payload)
  return true
end

function Steps:sendJournal(book, ctx, entries)
  for _, action in ipairs(entries) do
    local payload = action.payload
    local object = { book_id = ctx.link.hc_book_id, edition_id = ctx.link.hc_edition_id, event = action.type,
      entry = payload.entry, privacy_setting_id = payload.privacy or self:privacy(), tags = json.util.InitArray({}) }
    if payload.pct and ctx.link.edition_pages then
      object.metadata = { position = { type = "pages", value = PageMapper.mapPct(payload.pct, ctx.link.edition_pages),
        possible = ctx.link.edition_pages } }
    end
    local entry = self:send(book, action, "createJournalEntry", object)
    if not entry then
      return false
    end
    self:sent(book, action, entry.id, object)
  end
  return true
end

-- Dates come from the wizard decision; a book linked without one starts on its first pending day.
function Steps:context(book, groups)
  local link = self.store:activeLink(book.id)
  local item = self.store:planItem(book.id) or {}
  local dates = groups.read and groups.read.payload or item
  local read = Planner.lastRead(link.remote_seen)
  local first_day = groups.days[1]
  return {
    link = link,
    user_book_id = link.user_book_id,
    read = read,
    started_at = Planner.isoDate(dates.started_at or first_day and first_day.occurred_at) or read and read.started_at,
    finished_at = Planner.isoDate(dates.finished_at),
    daily = item.daily,
  }
end

-- §5 order: shelf and status, read dates, days, rating, journal. A failure ends the book, not the run.
function Steps:sendBook(book)
  local groups = self:groupActions(book, self.store:pendingActions(book.id))
  local ctx = self:context(book, groups)
  return self:sendShelf(book, ctx, groups.status, groups.days[1])
    and self:sendRead(book, ctx, groups.read, groups.days)
    and self:sendDays(book, ctx, groups.days, ctx.daily)
    and self:sendRating(book, ctx, groups.rating)
    and self:sendJournal(book, ctx, groups.journal)
end

return Steps
