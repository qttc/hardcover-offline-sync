-- Findings of the sync-core review and the real-data dry run: each scenario failed before its fix.
local Env = require("spec/e2e/support/env")
local App = require("spec/e2e/support/app")
local Fake = require("spec/e2e/support/fake_hardcover")
local Fixtures = require("spec/e2e/support/fixtures")
local Gen = require("spec/e2e/support/stats_gen")

local STATUS = require("hardcoveroffline/lib/constants/hardcover").STATUS
local Store = require("hardcoveroffline/lib/store")

local function bookId(book)
  return Store:bookByMd5(book.md5).id
end

-- What Hardcover:recordAction does for a confirmed link.
local function record(book_id, action)
  local link = Store:activeLink(book_id)
  action.book_id, action.link_id, action.occurred_at = book_id, link.id, os.time()
  Store:upsertAction(action)
end

local function recordStatus(book_id, status_id)
  record(book_id, { type = "status", key = "status:1", payload = { status_id = status_id }, source = "user" })
end

local function legacyStart(book, hc_book_id)
  App.legacyStart({ [App.bookPath(book)] = { book_id = hc_book_id, edition_id = hc_book_id + 400, pages = 400,
    title = book.title } })
end

describe("Review: the plan", function()
  before_each(function()
    Env.reset()
  end)

  it("A. a failed shelf request stops the sync: nothing goes out on a stale plan", function()
    local book = Fixtures.book(2, { span = 30, final_pct = 0.6 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    api:seedShelf(102, STATUS.FINISHED, 502, { started_at = "2025-01-01", finished_at = "2025-02-01",
      progress_pages = 400, edition_id = 502 })
    api.failures = function(_, method) return method == "findUserBooks" and "lost_request" or nil end
    App.wizard(api, Fixtures.confirmAll)
    local result, plan = App.sync(api)
    expect.eq(plan, nil, "build answers nil")
    expect.ok(result.interrupted, "engine refused")
    expect.eq(#App.writes(api), 0, "writes")
    expect.eq(api:userBookByBook(102).status_id, STATUS.FINISHED, "server status")
  end)

  it("B. legacy link, server Read, card Reading: a conflict, not an overwrite", function()
    local book = Fixtures.book(3, { span = 30, final_pct = 0.6, title = "Standalone" })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    api:seedShelf(103, STATUS.FINISHED, 503, { started_at = "2025-01-01", finished_at = "2025-02-01",
      progress_pages = 400, edition_id = 503 })
    legacyStart(book, 103)
    App.wizard(api, Fixtures.confirmAll)
    App.sync(api)
    expect.eq(Store:planItem(bookId(book)).state, "conflict", "plan state")
    expect.eq(#App.writes(api), 0, "writes")
    expect.eq(api:userBookByBook(103).status_id, STATUS.FINISHED, "server status")
  end)

  it("B2. the user overrides the shelf on the conflict card: then it is sent", function()
    local book = Fixtures.book(3, { span = 30, final_pct = 0.6, title = "Standalone" })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    api:seedShelf(103, STATUS.FINISHED, 503, { started_at = "2025-01-01", finished_at = "2025-02-01",
      progress_pages = 400, edition_id = 503 })
    legacyStart(book, 103)
    App.wizard(api, Fixtures.confirmAll)
    App.sync(api)
    local item = Store:planItem(bookId(book))
    expect.eq(item.remote.status_id, STATUS.FINISHED, "card sees the shelf")
    App.services(api).planner:decide(item.book_id, { status = STATUS.DNF, started_at = item.started_at })
    App.sync(api)
    expect.eq(api:userBookByBook(103).status_id, STATUS.DNF, "server status after the user's choice")
  end)

  it("C. legacy link with the suggestion on the shelf: no send without its card", function()
    local book = Fixtures.book(3, { span = 30, title = "Standalone" })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    api:seedShelf(103, STATUS.FINISHED, 503, { started_at = "2025-01-01", finished_at = "2025-02-01",
      edition_id = 503 })
    legacyStart(book, 103)
    local wizard = App.wizard(api, function() return false end)
    expect.eq(#wizard.shown, 1, "card shown")
    App.sync(api)
    expect.eq(#App.writes(api), 0, "writes")
    expect.eq(api:readsOf(103)[1].finished_at, "2025-02-01", "finish date")
  end)

  it("D. a finish date already on the server is not rewritten: conflict instead", function()
    local book = Fixtures.book(1, { span = 20 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    api:seedShelf(101, STATUS.FINISHED, 501, { started_at = "2025-01-01", finished_at = "2025-02-01",
      progress_pages = 400, edition_id = 501 })
    App.wizard(api, Fixtures.confirmAll)
    App.sync(api)
    local read = api:readsOf(101)[1]
    expect.eq(read.started_at, "2025-01-01", "started_at")
    expect.eq(read.finished_at, "2025-02-01", "finished_at")
    expect.eq(Store:planItem(bookId(book)).state, "conflict", "plan state")
  end)

  it("keeps the shelf summary on the plan item for the card", function()
    local book = Fixtures.book(3, { span = 30 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    local user_book = api:seedShelf(103, STATUS.FINISHED, 503)
    user_book.rating = 5
    legacyStart(book, 103)
    App.wizard(api, function() return false end)
    local review = Store:reviewItems()[1]
    expect.same(review.remote, { status_id = STATUS.FINISHED, rating = 5, reads = 0, has_dates = false },
      "remote summary")
  end)

  it("the wizard from the menu lists decided books too, the sync step only those waiting", function()
    local book = Fixtures.book(4, { span = 10, final_pct = 1 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    App.wizard(api, function() return true end)
    expect.eq(Store:planItem(bookId(book)).state, "decided", "decided after the card")
    expect.eq(#Store:reviewItems(), 0, "nothing waits for a card")
    expect.eq(#Store:reviewItems(true), 1, "the menu wizard still shows it")
  end)

  it("a book removed from the shelf on the website is inserted again", function()
    local book = Fixtures.book(2, { span = 10, final_pct = 0.6 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    App.wizard(api, Fixtures.confirmAll)
    App.sync(api)
    api:removeFromShelf(102)
    recordStatus(bookId(book), STATUS.FINISHED)
    App.sync(api)
    expect.ok(api:userBookByBook(102), "back on the shelf")
    expect.eq(api:userBookByBook(102).status_id, STATUS.FINISHED, "status")
  end)
end)

describe("Review: statuses", function()
  before_each(function()
    Env.reset()
  end)

  it("E. Reading → Read → Reading before a sync leaves Reading on the server", function()
    local book = Fixtures.book(2, { span = 30, final_pct = 0.6 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    App.wizard(api, Fixtures.confirmAll)
    App.sync(api)
    local id = bookId(book)
    recordStatus(id, STATUS.FINISHED)
    App.sync(api)
    recordStatus(id, STATUS.READING)
    App.sync(api)
    expect.eq(api:userBookByBook(102).status_id, STATUS.READING, "the user's last choice")
  end)

  it("a status changed in the file browser goes out with the next sync", function()
    local book = Fixtures.book(2, { span = 30, final_pct = 0.6, status = "reading" })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    App.wizard(api, Fixtures.confirmAll)
    App.sync(api)
    Env.sidecars[App.bookPath(book)].summary.status = "complete"
    App.sync(api)
    expect.eq(api:userBookByBook(102).status_id, STATUS.FINISHED, "server status")
    expect.ok(api:readsOf(102)[1].finished_at ~= nil, "finish date")
  end)

  it("a book whose status failed for good is out of the pending count", function()
    local book = Fixtures.book(2, { span = 10, final_pct = 0.6 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    api.failures = function(_, method) return method == "insertUserBook" and "api" or nil end
    App.wizard(api, Fixtures.confirmAll)
    for _ = 1, Store.MAX_ATTEMPTS do
      App.sync(api)
    end
    expect.eq(Store:pendingCount(), 0, "pending count")
    expect.eq(#Store:attention(), 1, "in attention")
  end)

  it("insert_user_book is dated by the first page of the first reading day", function()
    local book = Fixtures.book(2, { span = 10, final_pct = 0.6 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    App.wizard(api, Fixtures.confirmAll)
    App.sync(api)
    expect.eq(api:callsOf("insertUserBook")[1].args[1].action_at, Fixtures.isoTime(book.expected.first_at),
      "action_at")
  end)
end)

describe("Review: links and journal", function()
  before_each(function()
    Env.reset()
  end)

  it("F. a quote whose answer was lost is not sent twice", function()
    local book = Fixtures.book(2, { span = 30, final_pct = 0.6 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    App.wizard(api, Fixtures.confirmAll)
    App.sync(api)
    record(bookId(book), { type = "quote", key = "quote:abc", payload = { entry = "A quote", pct = 0.5 },
      source = "user" })
    api.failures = function(_, method) return method == "createJournalEntry" and "lost_response" or nil end
    App.sync(api)
    api.failures = {}
    App.sync(api)
    local quotes = 0
    for _, entry in ipairs(api.journals) do
      quotes = quotes + (entry.event == "quote" and 1 or 0)
    end
    expect.eq(quotes, 1, "quotes on the server")
    expect.eq(#App.actions("sent", "quote"), 1, "quote marked sent")
  end)

  it("H. a book something was sent for cannot move to another Hardcover book", function()
    local books = { Fixtures.book(1, { span = 10 }), Fixtures.book(2, { span = 10 }) }
    App.device({ books[1] })
    local api = Fake:new(Fixtures.catalog(books))
    App.wizard(api, Fixtures.confirmAll)
    App.sync(api)
    local id = bookId(books[1])
    expect.ok(Store:linkHasSent(id), "linkHasSent")
    local ok, err = App.services(api).planner:decide(id, { status = STATUS.FINISHED,
      link = { hc_book_id = 102, hc_edition_id = 502, edition_pages = 400, method = "manual", confirmed = true } })
    expect.eq(ok, nil, "decide refused")
    expect.eq(err, "sent", "reason")
    App.sync(api)
    expect.eq(api:userBookByBook(102), nil, "nothing on the other book")
    expect.eq(Store:activeLink(id).hc_book_id, 101, "link kept")
  end)

  it("a title match on a book already linked asks for confirmation", function()
    local books = { Fixtures.book(1, { span = 10, title = "Same Title" }),
      Fixtures.book(2, { span = 10, title = "Same Title", isbn = false }) }
    App.device(books)
    local api = Fake:new({ books[1].hc })
    legacyStart(books[1], 101)
    App.wizard(api, function() return false end)
    expect.eq(Store:planItem(bookId(books[2])).state, "needs_confirm", "second book")
  end)
end)

describe("Review: KOReader data", function()
  before_each(function()
    Env.reset()
  end)

  it("opens a WAL statistics database copied without -shm and -wal", function()
    local book = Fixtures.book(1, { span = 5 })
    App.device({ book })
    local SQ3 = require("lua-ljsqlite3/init")
    local path = Env.dir .. "/statistics.sqlite3"
    local db = SQ3.open(path)
    db:exec("PRAGMA journal_mode=WAL;")
    db:close()
    os.remove(path .. "-shm")
    os.remove(path .. "-wal")
    local books = require("hardcoveroffline/lib/sources/koreader"):scanBooks()
    expect.eq(#books, 1, "books")
  end)

  it("skips KOReader's own quickstart guide", function()
    local guide = Fixtures.book(9, { span = 2, title = "KOReader Quickstart Guide" })
    local book = Fixtures.book(1, { span = 5 })
    App.device({ guide, book })
    local books = require("hardcoveroffline/lib/sources/koreader"):scanBooks()
    expect.eq(#books, 1, "books")
    expect.eq(books[1].md5, book.md5, "the user's book")
  end)

  it("keeps the first page time of each day", function()
    local book = Fixtures.book(1, { span = 3 })
    App.device({ book })
    local days = require("hardcoveroffline/lib/sources/koreader"):deriveDays(book.md5)
    expect.eq(days[1].first_at, book.rows[1].start_time, "first page of day 1")
    expect.ok(Gen.localDate(days[1].first_at) == days[1].date, "same local date")
  end)
end)
