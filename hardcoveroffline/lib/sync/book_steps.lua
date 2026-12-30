local json = require("json")

local PageMapper = require("hardcoveroffline/lib/page_mapper")
local Compare = require("hardcoveroffline/lib/sync/compare")
local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")
local Volumes = require("hardcoveroffline/lib/sync/volumes")

local STATUS = HARDCOVER.STATUS
-- Statuses that close a read: their event is dated with the last reading day, the others with the first.
local ENDS_READ = { [STATUS.FINISHED] = true, [STATUS.DNF] = true, [STATUS.PAUSED] = true }

-- ARCHITECTURE §5: what one book sends and in which order. Mixed into the engine, which owns send, sent and skip.
local Steps = {}

local function isoTime(ts)
  return ts and os.date("!%Y-%m-%dT%H:%M:%SZ", ts)
end

-- Only the latest status goes out; earlier ones were overtaken locally. In a volume group only the lead's status
-- and rating go out, the later volume's read dates win, and a day read in two volumes goes out once.
function Steps:groupActions(book, actions, view)
  local groups = { days = {}, journal = {} }
  for _, action in ipairs(actions) do
    action = Volumes.scale(view, action)
    if action.type == "day" then
      table.insert(groups.days, action)
    elseif action.type == "quote" or action.type == "note" then
      table.insert(groups.journal, action)
    elseif Volumes.overruled(view, action) then
      self:skip(book, action)
    else
      if groups[action.type] and (action.type == "status" or view) then
        self:skip(book, groups[action.type])
      end
      groups[action.type] = action
    end
  end
  if view then
    local overtaken
    groups.days, overtaken = Volumes.mergeDays(view, groups.days)
    for _, day in ipairs(overtaken) do
      self:skip(book, day)
    end
  end
  return groups
end

-- The pending actions of every volume the run may send, in reading order; each volume is then done for the run.
-- A volume held by Recovery waits for the next run, and so do the volumes after it: their days would put the
-- group's progress past the held volume's days.
function Steps:volumeActions(view)
  local actions, waiting = {}, false
  for _, member in ipairs(view.members) do
    waiting = waiting or self.held[member.book_id] == true
    if self.sendable[member.book_id] then
      self.handled[member.book_id] = true
      for _, action in ipairs(waiting and {} or self.store:pendingActions(member.book_id)) do
        table.insert(actions, action)
      end
    end
  end
  return actions
end

-- A Read, DNF or Paused event happened on the last reading day, not on the day the read started; a finish date the
-- user set wins over both.
local function statusTime(ctx, status)
  if ENDS_READ[status.payload.status_id] then
    return ctx.finished_ts or ctx.last_ts or status.occurred_at
  end
  return ctx.started_ts or status.occurred_at
end

-- v0: insert_user_book creates a read started today; it comes back in the answer.
-- A book already on the shelf gets update_user_book by id: an assignment, safe to repeat, no second read.
-- A book not on the shelf waits for its status: a guessed one would land on Hardcover as the user's choice.
function Steps:sendShelf(book, ctx, status)
  if not status then
    return ctx.user_book_id ~= nil
  end
  -- action_at dates the status event on both paths: UserBookUpdateInput has it too (v0 schema).
  local object = { status_id = status.payload.status_id, edition_id = ctx.link.hc_edition_id,
    action_at = isoTime(statusTime(ctx, status)) }
  local user_book
  if ctx.user_book_id then
    user_book = self:send(book, status, "updateUserBook", ctx.user_book_id, object)
  else
    object.book_id, object.privacy_setting_id = ctx.link.hc_book_id, self:privacy()
    user_book = self:send(book, status, "insertUserBook", object)
  end
  if not user_book then
    return false
  end
  self.store:saveRemote(ctx.link.id, user_book, not ctx.user_book_id)
  ctx.user_book_id = user_book.id
  ctx.read = Compare.lastRead(user_book) or ctx.read
  self:sent(book, status, user_book.id, object)
  return true
end

-- update_user_book may answer without a read although one exists: the shelf is asked again before an insert,
-- since a second read rewrites the first one's «started» event (v0, risk 3a).
function Steps:currentRead(book, ctx)
  local user_books = self:send(book, nil, "findUserBooks", { ctx.link.hc_book_id }, self:userId())
  if not user_books then
    return nil, false
  end
  return Compare.lastRead(user_books[1]), true
end

-- Puts the real started_at on the read; finished_at waits for the last day when days follow.
-- action_at dates the «started» event: the first page of the first day, not the last one.
function Steps:sendRead(book, ctx, read_action, days)
  if not read_action and (ctx.read or #days == 0) then
    return true
  end
  if not ctx.read then
    local read, ok = self:currentRead(book, ctx)
    if not ok then
      return false
    end
    ctx.read = read
  end
  local dates = { started_at = ctx.started_date, edition_id = ctx.link.hc_edition_id }
  if #days == 0 then
    dates.finished_at = ctx.finished_date
  end
  local method, target_id = "insertRead", ctx.user_book_id
  if ctx.read then
    method, target_id = "updateRead", ctx.read.id
  else
    dates.action_at = isoTime(ctx.started_ts)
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
    local dates = { started_at = ctx.started_date, edition_id = ctx.link.hc_edition_id,
      progress_pages = PageMapper.mapPct(day.payload.pct, pages), action_at = isoTime(day.occurred_at),
      finished_at = i == #days and ctx.finished_date or nil }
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

-- Tags as Hardcover takes them: hidden tags are spoilers.
local function journalTags(payload)
  local tags = json.util.InitArray({})
  for _, field in ipairs({ "tags", "hidden_tags" }) do
    for _, tag in ipairs(payload[field] or {}) do
      table.insert(tags, { category = "Tag", tag = tag, spoiler = field == "hidden_tags" })
    end
  end
  return tags
end

function Steps:sendJournal(book, ctx, entries)
  for _, action in ipairs(entries) do
    local payload = action.payload
    local object = { book_id = ctx.link.hc_book_id, edition_id = ctx.link.hc_edition_id, event = action.type,
      entry = payload.entry, privacy_setting_id = payload.privacy or self:privacy(), tags = journalTags(payload) }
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
-- A read on the server that started earlier keeps its date: statistics may begin after the user started the book.
-- A finish date already on the server stays unless the user overrode it on the conflict card (payload.over).
-- A volume group goes out under its last volume's link and choices.
-- *_ts are unix times, for action_at; *_date are ISO dates, as the read's started_at and finished_at take them.
function Steps:context(book, groups, view)
  local book_id = view and view.lead or book.id
  local link = self.store:activeLink(book_id)
  local item = self.store:planItem(book_id) or {}
  local dates = groups.read and groups.read.payload or view and view.dates or item
  local read = Compare.lastRead(link.remote_seen)
  local first_day = groups.days[1]
  local span = view or self.store:readingSpan(book_id) or {}
  local started_ts = dates.started_at or span.first_at or first_day and first_day.occurred_at
  local started_date = Compare.isoDate(started_ts)
  local remote_started = read and read.started_at
  if remote_started and (not started_date or remote_started < started_date) then
    started_date = remote_started
  end
  local over = dates.over
  local keep_finish = read and read.finished_at and not (over and over.finished_at == read.finished_at)
  return {
    link = link,
    user_book_id = link.user_book_id,
    read = read,
    started_ts = started_ts,
    last_ts = span.last_at,
    finished_ts = dates.finished_at,
    started_date = started_date,
    finished_date = not keep_finish and Compare.isoDate(dates.finished_at) or nil,
    daily = item.daily,
  }
end

-- §5 order: shelf and status, read dates, days, rating, journal. A failure ends the book, not the run.
function Steps:sendBook(book)
  local view = Volumes.of(self.store, book.id)
  local actions = view and self:volumeActions(view) or self.store:pendingActions(book.id)
  local groups = self:groupActions(book, actions, view)
  local ctx = self:context(book, groups, view)
  return self:sendShelf(book, ctx, groups.status)
    and self:sendRead(book, ctx, groups.read, groups.days)
    and self:sendDays(book, ctx, groups.days, ctx.daily)
    and self:sendRating(book, ctx, groups.rating)
    and self:sendJournal(book, ctx, groups.journal)
end

return Steps
