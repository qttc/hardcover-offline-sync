-- Scenarios 2, 3, 8: Wi-Fi drops, lost answers, crashes between markSending and markSent, token errors.
-- Each failure is injected at every request position of a clean sync, then the user syncs again.
local Env = require("spec/e2e/support/env")
local App = require("spec/e2e/support/app")
local Fake = require("spec/e2e/support/fake_hardcover")
local Fixtures = require("spec/e2e/support/fixtures")

local STATUS = require("hardcoveroffline/lib/constants/hardcover").STATUS
local Store = require("hardcoveroffline/lib/store")

local function smallLibrary()
  return {
    Fixtures.book(1, { span = 12 }),
    Fixtures.book(2, { span = 12, final_pct = 0.6, back_and_forth = true }),
    Fixtures.book(3, { span = 10, gap = 2 }),
  }
end

local FINISHED = { true, false, true }

-- A device that went through the wizard; failures apply to requests of the sync only.
local function preparedDevice()
  local books = smallLibrary()
  App.device(books)
  local api = Fake:new(Fixtures.catalog(books))
  App.wizard(api, Fixtures.confirmAll)
  return books, api, #api.calls
end

local function syncRequestCount()
  local _, api, base = preparedDevice()
  App.sync(api)
  return #api.calls - base
end

-- The state after recovery must equal a clean sync: every day once, one read, one user_book, nothing left over.
local function assertConverged(api, books)
  expect.eq(#App.actions("pending"), 0, "pending left")
  expect.eq(#App.actions("sending"), 0, "sending left")
  expect.eq(#App.actions("failed"), 0, "failed left")
  for i, book in ipairs(books) do
    Fixtures.assertBookOnServer(api, book, 400, FINISHED[i])
    expect.eq(api:userBookByBook(book.hc.id).status_id, FINISHED[i] and STATUS.FINISHED or STATUS.READING,
      book.title .. " status")
  end
  expect.eq(#api:callsOf("insertRead"), 0, "no extra read inserted")
end

-- kind: offline | lost_response | lost_response_offline | kill_before | kill_after at sync request k.
local function failAndRecover(kind, k)
  local books, api, base = preparedDevice()
  api.failures = function(n)
    if n ~= base + k then
      return nil
    end
    if kind == "lost_response_offline" then
      Env.connected = false
      return "lost_response"
    end
    return kind
  end
  local result = App.sync(api)
  local killed = result == nil
  if killed then
    Env.restart()
  end
  api.failures = {}
  Env.connected = true
  local second = App.sync(api)
  expect.ok(second and not second.interrupted, "second sync finishes")
  assertConverged(api, books)
  return killed, result
end

-- Runs the injection at every position and reports positions that did not converge.
local function sweep(kind)
  local total = syncRequestCount()
  local broken = {}
  for k = 1, total do
    local ok, err = pcall(failAndRecover, kind, k)
    if not ok then
      table.insert(broken, "k=" .. k .. ": " .. tostring(err):match("[^\n]*"))
    end
  end
  note(string.format("%s: %d positions swept, %d diverged", kind, total, #broken))
  expect.eq(#broken, 0, kind .. " diverged at " .. table.concat(broken, " | ", 1, math.min(#broken, 3)))
end

describe("2. Wi-Fi drops mid-sync", function()
  before_each(function()
    Env.reset()
  end)

  it("network lost at request k: run is interrupted and leaves pending, nothing sending", function()
    local books, api, base = preparedDevice()
    api.failures = { [base + 10] = "offline" }
    local result = App.sync(api)
    expect.ok(result.interrupted, "interrupted")
    expect.eq(#api.calls, base + 10, "no request after the drop")
    expect.eq(#App.actions("sending"), 0, "nothing stuck in sending")
    expect.ok(#App.actions("pending") > 0, "the rest waits")
    expect.eq(App.query("SELECT result FROM sync_run ORDER BY id DESC LIMIT 1")[1].result, "interrupted",
      "sync_run closed as interrupted")
    Env.connected, api.failures = true, {}
    App.sync(api)
    assertConverged(api, books)
  end)

  it("three lost answers in a row interrupt the run", function()
    local _, api, base = preparedDevice()
    api.failures = function(n) return n > base + 4 and "lost_request" or nil end
    local result = App.sync(api)
    expect.ok(result.interrupted, "interrupted")
    expect.eq(#api.calls, base + 7, "stops after the third network failure")
  end)

  it("offline at every request position: rerun converges without duplicates", function()
    sweep("offline")
  end)

  it("answer lost after the server applied it, at every position: no duplicate reads or day events", function()
    sweep("lost_response")
  end)

  it("answer lost and Wi-Fi gone, at every position", function()
    sweep("lost_response_offline")
  end)
end)

describe("3. Crash between markSending and markSent", function()
  before_each(function()
    Env.reset()
  end)

  it("killed after the server applied the request: recovery marks it sent, nothing duplicated", function()
    local books, api, base = preparedDevice()
    -- sync request 4: the first book's read dates, right after insert_user_book
    api.failures = { [base + 4] = "kill_after" }
    local result = App.sync(api)
    expect.eq(result, nil, "run never finished")
    expect.eq(#App.actions("sending"), 1, "one action left in sending")
    Env.restart()
    api.failures = {}
    App.sync(api)
    assertConverged(api, books)
  end)

  it("killed before the request left: recovery returns it to pending and sends it once", function()
    sweep("kill_before")
  end)

  it("killed after the request was applied, at every position", function()
    sweep("kill_after")
  end)
end)

describe("8. Token error", function()
  before_each(function()
    Env.reset()
  end)

  it("stops the run at once and marks nothing sent", function()
    local _, api, base = preparedDevice()
    api.failures = function(_, method) return method == "insertUserBook" and "token" or nil end
    local result = App.sync(api)
    expect.ok(result.interrupted, "interrupted")
    expect.eq(#App.actions("sent"), 0, "nothing sent")
    local writes = App.writes(api)
    expect.eq(#writes, 1, "the failing request is the last one")
    expect.eq(#api.calls, base + 3, "shelf lookup, me, insert_user_book, nothing after")
    expect.eq(result.errors[1].message, "invalid-jwt", "error surfaced")
  end)

  it("after signing in again the next sync sends the book as decided (Read), not as Reading", function()
    local books, api = preparedDevice()
    api.failures = function(_, method) return method == "insertUserBook" and "token" or nil end
    App.sync(api)
    api.failures = {}
    App.sync(api)
    expect.eq(#App.actions("failed"), 0, "the token error left a failed action that is never retried")
    expect.eq(api:userBookByBook(books[1].hc.id).status_id, STATUS.FINISHED, "decided status reached Hardcover")
  end)

  it("a one-off API error on a day is retried by the next sync (sync screen promises it)", function()
    local books, api = preparedDevice()
    local seen = 0
    api.failures = function(_, method, args)
      if method == "updateRead" and args[2].progress_pages then
        seen = seen + 1
        return seen == 2 and "api" or nil
      end
    end
    App.sync(api)
    api.failures = {}
    App.sync(api)
    expect.eq(#api:progressEvents(books[1].hc.id), #books[1].expected.days, "the failed day never reaches Hardcover")
  end)

  it("an action that keeps failing stops after 5 attempts and stays in Needs attention", function()
    local books, api = preparedDevice()
    api.failures = function(_, method) return method == "insertUserBook" and "api" or nil end
    for _ = 1, 6 do
      App.sync(api)
    end
    local inserts = App.writes(api, function(call) return call.args[1].book_id == books[1].hc.id end)
    expect.eq(#inserts, 5, "five attempts for one book")
    local failed = App.actions("failed")
    expect.ok(#failed > 0, "left failed")
    for _, action in ipairs(failed) do
      expect.eq(action.attempts, 5, "attempts kept")
      expect.ok(action.last_error ~= nil, "last error kept")
    end
    expect.eq(Store:attention()[1].has_failed, 1, "surfaced in Needs attention")
  end)
end)

local STUBBED = { "socket.http", "ltn12", "socketutil", "hardcoveroffline/lib/api/client" }

-- The real client over a stubbed socket that answers with this status and body.
local function clientAnswer(status, body)
  local Token = require("hardcoveroffline/lib/token")
  local real, settings = {}, Token.settings
  for _, name in ipairs(STUBBED) do
    real[name], package.loaded[name] = package.loaded[name], nil
  end
  package.loaded["socket.http"] = { request = function(o)
    o.sink(body)
    return 1, status
  end }
  package.loaded["ltn12"] = { source = { string = function(text) return text end } }
  package.loaded["socketutil"] = { set_timeout = function() end, reset_timeout = function() end,
    table_sink = function(t) return function(chunk) table.insert(t, chunk) end end }
  Token.settings = { readSetting = function(_, key) return key == "token" and "secret" or nil end }
  local ok, result, err = pcall(function()
    return require("hardcoveroffline/lib/api/client"):query("{ me { id } }")
  end)
  for _, name in ipairs(STUBBED) do
    package.loaded[name] = real[name]
  end
  Token.settings = settings
  assert(ok, result)
  return result, err
end

describe("the API client and answers that are not from the API", function()
  before_each(function()
    Env.reset()
  end)

  it("a page, a throttled request and an empty answer count as no connection", function()
    for _, case in ipairs({ { 502, "<html>Bad Gateway</html>" }, { 200, "<html>Sign in to Wi-Fi</html>" },
      { 429, '{"error":"Throttled"}' }, { 503, '{"message":"maintenance"}' }, { 200, "null" }, { 200, "" } }) do
      local result, err = clientAnswer(case[1], case[2])
      expect.eq(result, nil)
      expect.eq(err and err.completed, false, case[1] .. " " .. case[2])
    end
  end)

  it("an answer of the API passes on, with its own error", function()
    expect.eq(clientAnswer(200, '{"data":{"me":7}}').me, 7)
    local _, err = clientAnswer(200, '{"errors":[{"message":"bad field"}]}')
    expect.eq(err.errors[1].message, "bad field")
    _, err = clientAnswer(500, '{"message":"broken"}')
    expect.eq(err.errors[1].message, "broken")
  end)
end)
