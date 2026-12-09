local scheduled = {}
local connected = true
package.loaded["ui/uimanager"] = {
  scheduleIn = function(_, _, fn) table.insert(scheduled, fn) end,
  unschedule = function(_, fn)
    for i, task in ipairs(scheduled) do
      if task == fn then table.remove(scheduled, i) end
    end
  end,
}
package.loaded["ui/trapper"] = { wrap = function(_, fn) coroutine.wrap(fn)() end }
package.loaded["ui/network/manager"] = { isConnected = function() return connected end }
package.loaded["json"] = { util = { InitArray = function(t) return t end } }
package.loaded["hardcoveroffline/lib/sources/koreader"] = {}

local Engine = require("hardcoveroffline/lib/sync/engine")
local Planner = require("hardcoveroffline/lib/sync/planner")
local Limiter = require("hardcoveroffline/lib/sync/limiter")

local function drain()
  while #scheduled > 0 do
    table.remove(scheduled, 1)()
  end
end

local function fakeStore()
  local store = { books = {}, links = {}, actions = {}, items = {}, meta_values = {}, runs = {} }
  function store:transaction(fn) fn() end
  function store:volumeGroup() return nil end
  function store:readingSpan() return nil end
  function store:meta(key) return self.meta_values[key] end
  function store:activeLink(book_id) return self.links[book_id] end
  function store:planItem(book_id) return self.items[book_id] end
  function store:saveRemote(link_id, user_book, created_shelf)
    local link = self.links[link_id]
    link.remote_seen, link.user_book_id, link.created_shelf = user_book, user_book.id, created_shelf
  end
  function store:setActionState(id, state) self.actions[id].state = state end
  function store:markSending(id, run_id) self.actions[id].state, self.actions[id].run_id = "sending", run_id end
  function store:markSent(id, remote_id, payload)
    local a = self.actions[id]
    a.state, a.remote_id, a.sent_payload = "sent", remote_id, payload
  end
  function store:retryFailed(max_attempts)
    for _, a in ipairs(self:actionsInState("failed")) do
      if (a.attempts or 0) < max_attempts then a.state = "pending" end
    end
  end
  function store:markFailed(id, err) self.actions[id].state, self.actions[id].last_error = "failed", err end
  function store:actionsInState(state)
    local rows = {}
    for _, a in ipairs(self.actions) do
      if a.state == state then table.insert(rows, a) end
    end
    return rows
  end
  function store:pendingActions(book_id)
    local rows = {}
    for _, a in ipairs(self:actionsInState("pending")) do
      if a.book_id == book_id then table.insert(rows, a) end
    end
    return rows
  end
  function store:pendingBooks()
    local rows, seen = {}, {}
    for _, a in ipairs(self:actionsInState("pending")) do
      if not seen[a.book_id] then
        seen[a.book_id] = true
        table.insert(rows, self.books[a.book_id])
      end
    end
    return rows
  end
  function store:pendingCount() return #self:actionsInState("pending") end
  function store:pendingSummary() return { flat_days = 0 } end
  function store:startRun() return 1 end
  function store:finishRun(id, result) self.runs[id] = result end
  return store
end

local function fakeApi()
  local api = { calls = {}, fail = {} }
  local function record(name, result)
    api[name] = function(self, ...)
      table.insert(self.calls, { name, ... })
      local failure = self.fail[name]
      if failure then
        return nil, failure
      end
      return type(result) == "function" and result(...) or result
    end
  end
  record("me", { account_privacy_setting_id = 2 })
  record("insertUserBook", function(object)
    return { id = 30, book_id = object.book_id, status_id = object.status_id, user_book_reads = { { id = 40 } } }
  end)
  record("updateUserBook", function(id, object)
    return { id = id, status_id = object.status_id, user_book_reads = { { id = 40 } } }
  end)
  record("insertRead", 41)
  record("updateRead", { id = 40 })
  record("updateRating", { id = 30 })
  record("createJournalEntry", { id = 70 })
  return api
end

local DAY1 = os.time({ year = 2026, month = 11, day = 1, hour = 20 })
local DAY2 = DAY1 + 86400

local function addAction(store, book_id, type, key, payload, occurred_at)
  table.insert(store.actions, { id = #store.actions + 1, book_id = book_id, link_id = book_id, type = type, key = key,
    payload = payload, occurred_at = occurred_at or 0, state = "pending" })
end

local function setupBook(store, book_id, link)
  store.books[book_id] = { id = book_id, title = "Book " .. book_id }
  link.id = book_id
  store.links[book_id] = link
end

local function run(store, api)
  local engine = Engine:new({ store = store, api = api, limiter = Limiter:new() })
  local progress, result = {}, nil
  engine:run(function(p) table.insert(progress, p) end, function(r) result = r end)
  drain()
  return result, progress, engine
end

local function names(api)
  local list = {}
  for _, call in ipairs(api.calls) do table.insert(list, call[1]) end
  return list
end

local function newBook(store)
  setupBook(store, 1, { hc_book_id = 50, hc_edition_id = 7, edition_pages = 200 })
  store.items[1] = { book_id = 1, started_at = DAY1, finished_at = DAY2 }
  addAction(store, 1, "status", "status:1:3", { status_id = 3 }, DAY2)
  addAction(store, 1, "read", "read:1", { started_at = DAY1, finished_at = DAY2 }, DAY2)
  addAction(store, 1, "day", "day:1:2026-11-01", { pct = 0.5 }, DAY1)
  addAction(store, 1, "day", "day:1:2026-11-02", { pct = 1 }, DAY2)
  addAction(store, 1, "rating", "rating", { rating = 4.5 }, DAY2)
end

before_each(function()
  connected = true
  scheduled = {}
  Planner.fresh = { decisions = Planner.decisions, at = os.time() } -- as after a build that read the shelf
end)

describe("Engine:run", function()
  it("sends a new book in the order of the plan", function()
    local store, api = fakeStore(), fakeApi()
    newBook(store)

    local result, progress = run(store, api)

    assert.are.same({ "me", "insertUserBook", "updateRead", "updateRead", "updateRead", "updateRating" }, names(api))
    local object = api.calls[2][2]
    assert.are.equal(2, object.privacy_setting_id)
    assert.are.equal(3, object.status_id)
    assert.are.equal(os.date("!%Y-%m-%dT%H:%M:%SZ", DAY2), object.action_at, "a Read event is dated on the finish")
    assert.are.same({ started_at = "2026-11-01", edition_id = 7 }, api.calls[3][3])
    assert.are.equal(100, api.calls[4][3].progress_pages)
    assert.is_nil(api.calls[4][3].finished_at)
    assert.are.equal("2026-11-02", api.calls[5][3].finished_at)
    assert.are.same({ sent = 5, skipped = 0, failed = 0, flat = 0, interrupted = false, errors = {}, run_id = 1 }, result)
    assert.are.same({ done = 5, total = 5, title = "Book 1" }, progress[#progress])
    assert.are.equal(30, store.links[1].user_book_id)
    assert.are.equal("ok", store.runs[1])
  end)

  it("dates Read, DNF and Paused with the last reading day and Reading with the first", function()
    for status, expected in pairs({ [3] = DAY2 + 3600, [5] = DAY2 + 3600, [4] = DAY2 + 3600, [2] = DAY1 }) do
      Planner.fresh = { decisions = Planner.decisions, at = os.time() }
      local store, api = fakeStore(), fakeApi()
      newBook(store)
      store.items[1].finished_at = nil
      store.actions[1].payload.status_id = status
      store.actions[2].payload.finished_at = nil
      function store:readingSpan() return { first_at = DAY1 - 3600, last_at = DAY2 + 3600 } end
      run(store, api)
      assert.are.equal(os.date("!%Y-%m-%dT%H:%M:%SZ", expected), api.calls[2][2].action_at, "status " .. status)
    end
  end)

  it("updates the existing read and takes privacy from the settings", function()
    local store, api = fakeStore(), fakeApi()
    store.meta_values.privacy = "3"
    setupBook(store, 1, { hc_book_id = 50, hc_edition_id = 7, edition_pages = 200, user_book_id = 30,
      remote_seen = { id = 30, user_book_reads = { { id = 40, started_at = "2026-10-30" } } } })
    addAction(store, 1, "day", "day:1:2026-11-01", { pct = 0.25 }, DAY1)
    addAction(store, 1, "quote", "quote:x", { entry = "text", pct = 0.5 }, DAY1)

    run(store, api)

    assert.are.same({ "updateRead", "createJournalEntry" }, names(api))
    assert.are.equal(40, api.calls[1][2])
    assert.are.equal("2026-10-30", api.calls[1][3].started_at, "the earlier start on the server stays")
    assert.are.equal(3, api.calls[2][2].privacy_setting_id)
    assert.are.equal(100, api.calls[2][2].metadata.position.value)
  end)

  it("changes the status of a book already on the shelf by id, without inserting it again", function()
    local store, api = fakeStore(), fakeApi()
    setupBook(store, 1, { hc_book_id = 50, hc_edition_id = 7, user_book_id = 30,
      remote_seen = { id = 30, status_id = 2, user_book_reads = { { id = 40 } } } })
    addAction(store, 1, "status", "status:1:5", { status_id = 5 }, DAY1)

    run(store, api)

    assert.are.same({ "updateUserBook" }, names(api))
    assert.are.equal(30, api.calls[1][2])
    local object = api.calls[1][3]
    assert.are.same({ 5, 7 }, { object.status_id, object.edition_id })
    assert.is_truthy(object.action_at:match("^%d%d%d%d%-%d%d%-%d%dT")) -- the status event keeps its reading-day date
    assert.are.equal("sent", store.actions[1].state)
  end)

  it("sends only the last day when the book is not tracked by day", function()
    local store, api = fakeStore(), fakeApi()
    setupBook(store, 1, { hc_book_id = 50, edition_pages = 100, user_book_id = 30,
      remote_seen = { user_book_reads = { { id = 40 } } } })
    store.items[1] = { book_id = 1, daily = 0 }
    addAction(store, 1, "day", "day:1:2026-11-01", { pct = 0.2 }, DAY1)
    addAction(store, 1, "day", "day:1:2026-11-02", { pct = 0.3 }, DAY2)

    local result = run(store, api)

    assert.are.equal(1, #api.calls)
    assert.are.equal("skipped", store.actions[1].state)
    assert.are.equal(1, result.skipped)
  end)

  it("fails one action, drops the rest of its book and goes on with the next", function()
    local store, api = fakeStore(), fakeApi()
    newBook(store)
    setupBook(store, 2, { hc_book_id = 51, user_book_id = 31 })
    addAction(store, 2, "rating", "rating", { rating = 3 })
    api.fail.insertUserBook = { errors = { { message = "bad edition" } } }

    local result = run(store, api)

    assert.are.equal("failed", store.actions[1].state)
    assert.are.equal("pending", store.actions[2].state)
    assert.are.equal("sent", store.actions[6].state)
    assert.are.same({ { title = "Book 1", message = "bad edition" } }, result.errors)
    assert.are.equal("failed", store.runs[1])
  end)

  it("stops as interrupted after three network failures in a row", function()
    local store, api = fakeStore(), fakeApi()
    for id = 1, 4 do
      setupBook(store, id, { hc_book_id = 50 + id, user_book_id = 30 + id })
      addAction(store, id, "rating", "rating", { rating = 3 })
    end
    api.fail.updateRating = { completed = false }

    local result = run(store, api)

    assert.are.equal(3, #api.calls)
    assert.is_true(result.interrupted)
    assert.are.equal(4, store:pendingCount())
  end)

  it("stops at once on an invalid token", function()
    local store, api = fakeStore(), fakeApi()
    for id = 1, 2 do
      setupBook(store, id, { hc_book_id = 50 + id, user_book_id = 30 + id })
      addAction(store, id, "rating", "rating", { rating = 3 })
    end
    api.fail.updateRating = { errors = { { message = "invalid-jwt" } } }

    local result = run(store, api)

    assert.are.equal(1, #api.calls)
    assert.is_true(result.interrupted)
  end)

  it("stops when the network is gone and leaves everything pending", function()
    local store, api = fakeStore(), fakeApi()
    newBook(store)
    connected = false

    local result = run(store, api)

    assert.are.same({ "me" }, names(api))
    assert.is_true(result.interrupted)
    assert.are.equal(5, store:pendingCount())
  end)

  it("stops gracefully while waiting for the limiter", function()
    local store, api = fakeStore(), fakeApi()
    newBook(store)
    local engine = Engine:new({ store = store, api = api, limiter = Limiter:new() })
    local result
    engine:run(function() end, function(r) result = r end)

    engine:stop()

    assert.is_true(result.interrupted)
    assert.are.equal(0, #scheduled)
    assert.are.equal("pending", store.actions[3].state)
  end)

  it("settles actions left in sending against the shelf seen by the plan", function()
    local store, api = fakeStore(), fakeApi()
    setupBook(store, 1, { hc_book_id = 50, edition_pages = 100, user_book_id = 30,
      remote_seen = { id = 30, status_id = 2, user_book_reads = { { id = 40, progress_pages = 50 } } } })
    addAction(store, 1, "day", "day:1:2026-11-01", { pct = 0.5 }, DAY1)
    addAction(store, 1, "day", "day:1:2026-11-02", { pct = 0.7 }, DAY2)
    store.actions[1].state, store.actions[2].state = "sending", "sending"

    run(store, api)

    assert.are.equal(40, store.actions[1].remote_id)
    assert.are.equal(1, #api.calls)
    assert.are.equal(70, api.calls[1][3].progress_pages)
  end)
end)

describe("Engine:run without a fresh plan", function()
  it("sends nothing when no build read the shelf since the last run", function()
    local store, api = fakeStore(), fakeApi()
    newBook(store)
    run(store, api)
    local calls = #api.calls
    store.actions[3].state = "pending"

    local result = run(store, api)

    assert.are.equal(calls, #api.calls)
    assert.is_true(result.interrupted)
    assert.are.equal(1, #result.errors)
  end)

  it("sends nothing when a decision came after the build", function()
    local store, api = fakeStore(), fakeApi()
    newBook(store)
    Planner.decisions = Planner.decisions + 1 -- planner:decide after the build

    local result = run(store, api)

    assert.are.equal(0, #api.calls)
    assert.is_true(result.interrupted)
  end)

  it("sends nothing when the build is older than ten minutes", function()
    local store, api = fakeStore(), fakeApi()
    newBook(store)
    Planner.fresh.at = os.time() - 601

    local result = run(store, api)

    assert.are.equal(0, #api.calls)
    assert.is_true(result.interrupted)
  end)
end)

describe("Engine journal", function()
  it("sends the stored tags, hidden ones as spoilers", function()
    local store, api = fakeStore(), fakeApi()
    setupBook(store, 1, { hc_book_id = 50, user_book_id = 30, remote_seen = { id = 30 } })
    addAction(store, 1, "quote", "quote:x", { entry = "text", privacy = 1, tags = { "a" }, hidden_tags = { "b" } })

    run(store, api)

    assert.are.same({ { category = "Tag", tag = "a", spoiler = false },
      { category = "Tag", tag = "b", spoiler = true } }, api.calls[1][2].tags)
  end)

  it("looks up an entry left in sending instead of sending it again", function()
    local store, api = fakeStore(), fakeApi()
    function store:book(id) return self.books[id] end
    setupBook(store, 1, { hc_book_id = 50, user_book_id = 30, remote_seen = { id = 30 } })
    addAction(store, 1, "quote", "quote:x", { entry = "text", privacy = 1 })
    addAction(store, 1, "note", "note:y", { entry = "other", privacy = 1 })
    store.actions[1].state, store.actions[2].state = "sending", "sending"
    api.findJournalEntries = function(self, ...)
      table.insert(self.calls, { "findJournalEntries", ... })
      return { { id = 77, event = "quote", entry = "text" } }
    end

    run(store, api)

    assert.are.equal("sent", store.actions[1].state)
    assert.are.equal(77, store.actions[1].remote_id)
    assert.are.same({ "me", "findJournalEntries", "findJournalEntries", "createJournalEntry" }, names(api))
    assert.are.equal("other", api.calls[4][2].entry)
  end)
end)

describe("Engine read insert", function()
  it("asks the shelf for a read before inserting one", function()
    local store, api = fakeStore(), fakeApi()
    setupBook(store, 1, { hc_book_id = 50, user_book_id = 30, remote_seen = { id = 30, status_id = 1 } })
    addAction(store, 1, "status", "status:1", { status_id = 3 }, DAY2)
    addAction(store, 1, "read", "read:1", { started_at = DAY1, finished_at = DAY2 }, DAY2)
    api.updateUserBook = function(self, ...)
      table.insert(self.calls, { "updateUserBook", ... })
      return { id = 30, status_id = 3, user_book_reads = {} }
    end
    api.findUserBooks = function(self, ...)
      table.insert(self.calls, { "findUserBooks", ... })
      return { { id = 30, user_book_reads = { { id = 45 } } } }
    end

    run(store, api)

    assert.are.same({ "updateUserBook", "me", "findUserBooks", "updateRead" }, names(api))
    assert.are.equal(45, api.calls[4][2])
  end)
end)

describe("Engine:hasPending", function()
  it("asks the store for a count only", function()
    local store = fakeStore()
    local engine = Engine:new({ store = store })
    assert.is_false(engine:hasPending())
    addAction(store, 1, "rating", "rating", {})
    assert.is_true(engine:hasPending())
  end)
end)
