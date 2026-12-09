local NetworkMgr = require("ui/network/manager")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")

local _ = require("hardcoveroffline/lib/l10n")
local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")
local Log = require("hardcoveroffline/lib/debug_log")
local Planner = require("hardcoveroffline/lib/sync/planner")
local Recovery = require("hardcoveroffline/lib/sync/recovery")

local MAX_NETWORK_FAILURES = 3
-- Inserts that a repeat would duplicate: after a lost answer they wait in 'sending' for Recovery.journal.
local UNKNOWN_OUTCOME = { quote = true, note = true }

local Engine = {}
Engine.__index = Engine

function Engine:new(o)
  return setmetatable(o or {}, self)
end

for name, fn in pairs(require("hardcoveroffline/lib/sync/book_steps")) do
  Engine[name] = fn
end

-- Api:query gives nil without an error when offline and { completed = ... } when the subprocess failed.
local function failure(err)
  if not err or err.completed ~= nil then
    return "network", _("No connection")
  end
  local first = err.errors and err.errors[1]
  local message = type(first) == "table" and first.message or tostring(first)
  for _, token_error in ipairs({ HARDCOVER.ERROR.JWT, HARDCOVER.ERROR.TOKEN, HARDCOVER.ERROR.NO_TOKEN }) do
    if message:find(token_error, 1, true) then
      return "token", message
    end
  end
  return "api", message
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

local function logSend(action, result, remote_id, code)
  Log.event("send", { action_id = action.id, type = action.type, key = action.key, book_id = action.book_id,
    remote_id = remote_id, result = result, code = code })
end

function Engine:sent(book, action, remote_id, payload)
  if action then
    self.store:markSent(action.id, remote_id, payload)
    self:advance(book, "sent")
    logSend(action, "sent", remote_id)
  end
end

function Engine:skip(book, action)
  self.store:setActionState(action.id, "skipped")
  self:advance(book, "skipped")
  logSend(action, "skipped")
end

-- Network and token errors say nothing about the action: it stays queued and goes out after reconnect or sign-in.
function Engine:fail(book, action, err)
  local kind, message = failure(err)
  if action then
    logSend(action, kind == "api" and "failed" or "retry", nil, kind)
  end
  if kind == "api" and action then
    self.store:markFailed(action.id, message)
    self:advance(book, "failed")
  elseif action and not (kind == "network" and UNKNOWN_OUTCOME[action.type]) then
    self.store:setActionState(action.id, "pending")
  end
  if kind == "network" then
    self.network_failures = self.network_failures + 1
    self.interrupted = self.interrupted or self.network_failures >= MAX_NETWORK_FAILURES
    return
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

-- The account, asked once per run and only when needed: privacy without a setting, user id for shelf lookups.
function Engine:me()
  if self.account == nil then
    self:wait(self.limiter:reserve(os.time()))
    self.account = self.api:me() or false
  end
  return self.account or nil
end

function Engine:userId()
  local me = self:me()
  return me and me.id
end

function Engine:privacy()
  local setting = tonumber(self.store:meta("privacy"))
  local me = not setting and self:me()
  return setting or me and me.account_privacy_setting_id or nil
end

function Engine:finish()
  local result = self.result
  result.interrupted, result.run_id = self.interrupted, self.run_id
  self.store:finishRun(self.run_id, result.interrupted and "interrupted" or (result.failed > 0 and "failed" or "ok"),
    result.sent, result.failed)
  Log.event("sync_done", { run_id = self.run_id, sent = result.sent, skipped = result.skipped,
    failed = result.failed, interrupted = result.interrupted, ms = Log.since(self.started) })
  Log.event("memory", { kb = math.floor(collectgarbage("count")) })
  self.on_done(result)
end

-- A volume group goes out with its first book in the list; handled keeps its other volumes from going again.
function Engine:sendAll()
  local held = Recovery.settle(self.store)
  self.run_id = self.store:startRun()
  Recovery.journal(self)
  self.total = self.store:pendingCount()
  Log.event("sync_start", { run_id = self.run_id, pending = self.total })
  local books = self.store:pendingBooks()
  self.sendable, self.handled, self.held = {}, {}, held
  for _, book in ipairs(books) do
    self.sendable[book.id] = true
  end
  for _, book in ipairs(books) do
    if self.interrupted then
      break
    end
    if not held[book.id] and not self.handled[book.id] then
      self:sendBook(book)
    end
  end
end

-- Runs only on a build that read the shelf after the last decision and not long ago: conflicts, skips and
-- recovery all compare with it. Recovery runs first in every run, so a stuck send is settled even with nothing new.
function Engine:run(on_progress, on_done)
  self.on_progress, self.on_done = on_progress, on_done
  self.interrupted = false
  self.network_failures, self.done = 0, 0
  self.account = nil
  self.result = { sent = 0, skipped = 0, failed = 0, flat = 0, errors = {} }
  if not Planner.shelfFresh() then
    self.result.interrupted = true
    local message = _("The plan is out of date, nothing was sent: open the sync again")
    table.insert(self.result.errors, { title = "", message = message })
    on_done(self.result)
    return
  end
  -- The flat days the «Waiting to send» screen showed, settled offline on close or by this build.
  self.result.flat = self.store:pendingSummary().flat_days
  Planner.fresh = nil
  self.started = Log.now()
  Trapper:wrap(function()
    local ok, err = pcall(self.sendAll, self)
    if not ok then
      Log.event("error", { where = "engine", message = tostring(err) })
      self.interrupted = true
      table.insert(self.result.errors, { title = "", message = tostring(err) })
    end
    self:finish()
  end)
end

return Engine
