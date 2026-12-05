local NetworkMgr = require("ui/network/manager")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local json = require("json")

local HARDCOVER = require("hardcover/lib/constants/hardcover")
local PageMapper = require("hardcover/lib/page_mapper")
local Planner = require("hardcover/lib/sync/planner")

local MAX_NETWORK_FAILURES = 3

local Engine = {}
Engine.__index = Engine

function Engine:new(o)
  return setmetatable(o or {}, self)
end

local function isoTime(ts)
  return ts and os.date("!%Y-%m-%dT%H:%M:%SZ", ts)
end

-- Api:query gives nil without an error when offline and { completed = ... } when the subprocess failed.
local function failure(err)
  if not err or err.completed ~= nil then
    return "network", "Нет связи"
  end
  local first = err.errors and err.errors[1]
  local message = type(first) == "table" and first.message or tostring(first)
  local token = message:find(HARDCOVER.ERROR.JWT, 1, true) or message:find(HARDCOVER.ERROR.TOKEN, 1, true)
  return token and "token" or "api", message
end

function Engine:hasPending()
  return self.store:pendingCount() > 0
end

function Engine:stop()
  self.interrupted = true
  local resume = self.resume
  if resume then
    UIManager:unschedule(resume)
    resume()
  end
end

function Engine:wait(seconds)
  if seconds <= 0 then
    return
  end
  local co = coroutine.running()
  self.resume = function()
    self.resume = nil
    coroutine.resume(co)
  end
  UIManager:scheduleIn(seconds, self.resume)
  coroutine.yield()
end

function Engine:advance(book, counter)
  self.result[counter] = self.result[counter] + 1
  self.done = self.done + 1
  self.on_progress({ done = self.done, total = self.total, title = book.title })
end

function Engine:sent(book, action, remote_id, payload)
  if action then
    self.store:markSent(action.id, remote_id, payload)
    self:advance(book, "sent")
  end
end

function Engine:skip(book, action)
  self.store:setActionState(action.id, "skipped")
  self:advance(book, "skipped")
end

function Engine:fail(book, action, err)
  local kind, message = failure(err)
  if kind == "network" then
    if action then
      self.store:setActionState(action.id, "pending")
    end
    self.network_failures = self.network_failures + 1
    self.interrupted = self.interrupted or self.network_failures >= MAX_NETWORK_FAILURES
    return
  end
  if action then
    self.store:markFailed(action.id, message)
    self:advance(book, "failed")
  end
  table.insert(self.result.errors, { title = book.title, message = message })
  self.interrupted = self.interrupted or kind == "token"
end

-- One request behind the limiter. action may be nil for a request the journal does not track.
function Engine:send(book, action, method, ...)
  self:wait(self.limiter:reserve(os.time()))
  if self.interrupted or not NetworkMgr:isConnected() then
    self.interrupted = true
    return
  end
  if action then
    self.store:markSending(action.id, self.run_id)
  end
  local result, err = self.api[method](self.api, ...)
  if result then
    self.network_failures = 0
    return result
  end
  self:fail(book, action, err)
end

function Engine:privacy()
  if self.privacy_setting_id == nil then
    self.privacy_setting_id = tonumber(self.store:meta("privacy")) or false
    if not self.privacy_setting_id then
      self:wait(self.limiter:reserve(os.time()))
      self.privacy_setting_id = self.api:me().account_privacy_setting_id or false
    end
  end
  return self.privacy_setting_id or nil
end

-- Only the latest status goes out; earlier ones were overtaken locally.
function Engine:groupActions(book, actions)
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
function Engine:sendShelf(book, ctx, status, first_day)
  if ctx.user_book_id and not status then
    return true
  end
  local occurred_at = first_day and first_day.occurred_at or status and status.occurred_at
  local object = { book_id = ctx.link.hc_book_id, edition_id = ctx.link.hc_edition_id,
    status_id = status and status.payload.status_id or HARDCOVER.STATUS.READING,
    privacy_setting_id = self:privacy(), action_at = isoTime(occurred_at) }
  local user_book = self:send(book, status, "insertUserBook", object)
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
function Engine:sendRead(book, ctx, read_action, days)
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
function Engine:sendDays(book, ctx, days, daily)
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

function Engine:sendRating(book, ctx, rating)
  if not rating then
    return true
  end
  if not self:send(book, rating, "updateRating", ctx.user_book_id, rating.payload.rating) then
    return false
  end
  self:sent(book, rating, ctx.user_book_id, rating.payload)
  return true
end

function Engine:sendJournal(book, ctx, entries)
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
function Engine:context(book, groups)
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
function Engine:sendBook(book)
  local groups = self:groupActions(book, self.store:pendingActions(book.id))
  local ctx = self:context(book, groups)
  return self:sendShelf(book, ctx, groups.status, groups.days[1])
    and self:sendRead(book, ctx, groups.read, groups.days)
    and self:sendDays(book, ctx, groups.days, ctx.daily)
    and self:sendRating(book, ctx, groups.rating)
    and self:sendJournal(book, ctx, groups.journal)
end

-- A request cut off mid-flight left its action in 'sending': settle it against what the plan saw on the server.
function Engine:recoverStale()
  for _, action in ipairs(self.store:actionsInState("sending")) do
    local link = self.store:activeLink(action.book_id)
    local arrived, remote_id = Planner.onServer(action, link and link.remote_seen, link and link.edition_pages)
    if arrived then
      self.store:markSent(action.id, remote_id, action.payload)
    else
      self.store:setActionState(action.id, "pending")
    end
  end
end

function Engine:finish()
  local result = self.result
  result.interrupted = self.interrupted
  self.store:finishRun(self.run_id, result.interrupted and "interrupted" or (result.failed > 0 and "failed" or "ok"),
    result.sent, result.failed)
  self.on_done(result)
end

function Engine:sendAll()
  self.store:transaction(function() self:recoverStale() end)
  self.total = self.store:pendingCount()
  self.run_id = self.store:startRun()
  for _, book in ipairs(self.store:pendingBooks()) do
    if self.interrupted then
      break
    end
    self:sendBook(book)
  end
end

function Engine:run(on_progress, on_done)
  self.on_progress, self.on_done = on_progress, on_done
  self.interrupted = false
  self.network_failures, self.done = 0, 0
  self.result = { sent = 0, skipped = 0, failed = 0, errors = {} }
  Trapper:wrap(function()
    local ok, err = pcall(self.sendAll, self)
    if not ok then
      self.interrupted = true
      table.insert(self.result.errors, { title = "", message = tostring(err) })
    end
    self:finish()
  end)
end

return Engine
