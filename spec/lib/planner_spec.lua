local scanned, derived = {}, {}
package.loaded["hardcoveroffline/lib/sources/koreader"] = {
  scanBooks = function() return scanned end,
  deriveDays = function(_, md5) derived[md5] = true return scanned.days and scanned.days[md5] or {} end,
}

local Planner = require("hardcoveroffline/lib/sync/planner")

local DAY = 86400
local NOW = os.time()

local function fakeStore()
  local store = { books = {}, links = {}, actions = {}, items = {}, meta_values = {}, updated_links = 0 }
  function store:transaction(fn) fn() end
  function store:meta(key) return self.meta_values[key] end
  function store:book(id) return self.books[id] end
  function store:activeLink(book_id) return self.links[book_id] end
  function store:planItem(book_id) return self.items[book_id] end
  function store:savePlanItem(item) self.items[item.book_id] = item end
  function store:attention() return {} end
  function store:setActionState(id, state) self.actions[id].state = state end
  function store:saveRemote(link_id, user_book)
    for _, link in pairs(self.links) do
      if link.id == link_id then link.remote_seen = user_book end
    end
  end
  function store:setLink(book_id, link)
    link.id = 100 + book_id
    self.links[book_id] = link
    return link.id
  end
  function store:updateLink() self.updated_links = self.updated_links + 1 end
  function store:upsertAction(action)
    for _, existing in ipairs(self.actions) do
      if existing.link_id == action.link_id and existing.key == action.key then
        existing.payload = action.payload
        return
      end
    end
    action.id, action.state = #self.actions + 1, "pending"
    table.insert(self.actions, action)
  end
  function store:pendingActions(book_id)
    local rows = {}
    for _, action in ipairs(self.actions) do
      if action.book_id == book_id and action.state == "pending" then table.insert(rows, action) end
    end
    return rows
  end
  function store:pendingCount()
    local count = 0
    for _, action in ipairs(self.actions) do
      if action.state == "pending" then count = count + 1 end
    end
    return count
  end
  return store
end

local function action(book_id, type, key, payload)
  return { book_id = book_id, link_id = 1, type = type, key = key, payload = payload }
end

local function setup(user_books)
  local store = fakeStore()
  local api = { calls = 0 }
  function api:findUserBooks()
    self.calls = self.calls + 1
    return user_books
  end
  scanned = { { id = 1, md5 = "a", title = "Book", last_open = NOW } }
  store.books[1] = scanned[1]
  store.links[1] = { id = 1, hc_book_id = 50, hc_edition_id = 7, edition_pages = 200, confirmed = 1 }
  return store, api, Planner:new({ store = store, api = api, user_id = 9 })
end

describe("Planner:build", function()
  it("suggests a status, asks the server once and counts the review", function()
    local store, api, planner = setup({})
    scanned.days = { a = { { date = "2026-11-01", pct = 0.4, last_at = NOW - DAY } } }

    local summary = planner:build()

    assert.are.equal(1, api.calls)
    assert.is_true(derived.a)
    assert.are.equal(2, store.items[1].suggest_status)
    assert.are.same({ books = 1, review = 1, actions = 0, attention = 0 }, summary)
    scanned.days = nil
  end)

  it("reports a failed shelf request and leaves actions alone", function()
    local store, api, planner = setup(nil)
    function api:findUserBooks() return nil, { completed = false } end
    store:upsertAction(action(1, "day", "day:1:2026-11-01", { pct = 0.1 }))

    local summary = planner:build()

    assert.are.same({ completed = false }, summary.error)
    assert.are.equal("pending", store.actions[1].state)
  end)

  it("marks an undecided book in sync when the shelf already has the suggestion", function()
    local store, _, planner = setup({ { id = 3, book_id = 50, status_id = 2 } })
    store.items[1] = { book_id = 1, state = "matched" }

    planner:build()

    assert.are.equal("in_sync", store.items[1].state)
  end)
end)

describe("Planner:reconcile", function()
  local function reconcile(user_book, actions, seen)
    local store, _, planner = setup({})
    planner:build()
    store.links[1].remote_seen = seen
    for _, a in ipairs(actions) do store:upsertAction(a) end
    planner:reconcile({ user_book })
    return store
  end

  it("skips days the server progress already covers", function()
    local user_book = { id = 3, book_id = 50, status_id = 2, user_book_reads = { { id = 8, progress_pages = 100 } } }
    local store = reconcile(user_book, {
      action(1, "day", "day:1:2026-11-01", { pct = 0.5 }),
      action(1, "day", "day:1:2026-11-02", { pct = 0.6 }),
    })

    assert.are.equal("skipped", store.actions[1].state)
    assert.are.equal("pending", store.actions[2].state)
    assert.are.equal(user_book, store.links[1].remote_seen)
  end)

  it("applies a status further down the chain than the server one", function()
    local store = reconcile({ id = 3, book_id = 50, status_id = 1 },
      { action(1, "status", "status:1:3", { status_id = 3 }) })

    assert.are.equal("pending", store.actions[1].state)
    assert.are_not.equal("conflict", store.items[1].state)
  end)

  it("raises a conflict when the server moved to an equal or later status", function()
    local store = reconcile({ id = 3, book_id = 50, status_id = 3 },
      { action(1, "status", "status:1:2", { status_id = 2 }) })

    assert.are.equal("conflict", store.items[1].state)
  end)

  it("applies the local status when the server did not change since it was seen", function()
    local store = reconcile({ id = 3, book_id = 50, status_id = 3 },
      { action(1, "status", "status:1:2", { status_id = 2 }) }, { status_id = 3 })

    assert.are_not.equal("conflict", store.items[1].state)
  end)

  it("skips an equal rating and raises a conflict on a different one", function()
    local same = reconcile({ id = 3, book_id = 50, rating = 4 }, { action(1, "rating", "rating", { rating = 4 }) })
    local other = reconcile({ id = 3, book_id = 50, rating = 5 }, { action(1, "rating", "rating", { rating = 4 }) })

    assert.are.equal("skipped", same.actions[1].state)
    assert.are.equal("conflict", other.items[1].state)
  end)

  it("keeps a conflict on the next plan until the user decides", function()
    local store, _, planner = setup({})
    planner:build()
    store.items[1].state = "conflict"

    planner:reconcile({})

    assert.are.equal("conflict", store.items[1].state)
  end)

  it("puts a book with days but no edition pages aside", function()
    local store, _, planner = setup({})
    planner:build()
    store.links[1].edition_pages = nil
    store:upsertAction(action(1, "day", "day:1:2026-11-01", { pct = 0.5 }))

    planner:reconcile({})

    assert.are.equal("no_pages", store.items[1].state)
  end)
end)

describe("Planner.onServer", function()
  it("finds a read by its start date", function()
    local started = os.time({ year = 2026, month = 11, day = 1, hour = 12 })
    local arrived, id = Planner.onServer({ type = "read", payload = { started_at = started } },
      { user_book_reads = { { id = 4, started_at = "2026-10-01" }, { id = 5, started_at = "2026-11-01" } } })

    assert.is_true(arrived)
    assert.are.equal(5, id)
  end)

  it("knows nothing arrived when the book is not on the shelf", function()
    assert.is_false(Planner.onServer({ type = "status", payload = { status_id = 2 } }, nil))
  end)
end)

describe("Planner:decide", function()
  local link = { hc_book_id = 60, hc_edition_id = 8, edition_pages = 300, method = "title", confirmed = true }

  it("links the book and queues status, read and rating with their keys", function()
    local store, _, planner = setup({})
    store.links[1] = nil

    planner:decide(1, { status = 3, started_at = 10, finished_at = 20, rating = 4.5, daily = true, link = link })

    local keys = {}
    for _, a in ipairs(store.actions) do keys[a.key] = a.payload end
    assert.are.same({ status_id = 3 }, keys["status:1:3"])
    assert.are.same({ started_at = 10, finished_at = 20 }, keys["read:1"])
    assert.are.same({ rating = 4.5 }, keys["rating"])
    assert.are.equal(101, store.actions[1].link_id)
    assert.are.equal("decided", store.items[1].state)
    assert.is_true(derived.a)
  end)

  it("supersedes an earlier pending status and queues no read for Want", function()
    local store, _, planner = setup({})
    store:upsertAction(action(1, "status", "status:1:2", { status_id = 2 }))

    planner:decide(1, { status = 1 })

    assert.are.equal("superseded", store.actions[1].state)
    assert.are.equal(2, #store.actions)
  end)

  it("keeps the link when only the edition changes", function()
    local store, _, planner = setup({})

    planner:decide(1, { status = 2, link = { hc_book_id = 50, hc_edition_id = 9, confirmed = true } })

    assert.are.equal(1, store.updated_links)
    assert.are.equal(1, store.links[1].id)
  end)

  it("records a skipped book without actions", function()
    local store, _, planner = setup({})

    planner:decide(1, {})

    assert.are.equal("skipped", store.items[1].state)
    assert.are.equal(0, #store.actions)
  end)
end)
