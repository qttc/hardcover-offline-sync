-- The wizard's "Send" as the UI runs it: card decisions, then sync_progress builds the plan again and the engine
-- sends. Second-round review: stale plans, books already on the shelf, legacy links, stuck and in-flight actions.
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

local function legacyStart(book, hc_book_id)
  App.legacyStart({ [App.bookPath(book)] = { book_id = hc_book_id, edition_id = hc_book_id + 400, pages = 400,
    title = book.title } })
end

local function recordStatus(book_id, status_id)
  local link = Store:activeLink(book_id)
  Store:upsertAction({ book_id = book_id, link_id = link.id, type = "status", key = "status:1",
    payload = { status_id = status_id }, occurred_at = os.time(), source = "user" })
end

local function leaveCard()
  return false
end

describe("Wizard send on a fresh plan", function()
  before_each(function()
    Env.reset()
  end)

  it("N1. the engine refuses the wizard's own build: decisions came after it", function()
    local book = Fixtures.book(1, { span = 20 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    local _, services = App.wizard(api, Fixtures.confirmAll)
    expect.ok(#App.actions("pending", "status") > 0, "the card queued a status")

    local result = App.run(services)

    expect.ok(result.interrupted, "stale plan stops the run")
    expect.eq(#App.writes(api), 0, "nothing sent")
    local sent = App.sync(api)
    expect.ok(not sent.interrupted and sent.sent > 0, "the rebuilt plan sends")
  end)

  it("N1. legacy link, Read on the server, Reading on the card: a conflict, nothing sent", function()
    local book = Fixtures.book(3, { span = 30, final_pct = 0.6, title = "Standalone" })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    api:seedShelf(103, STATUS.FINISHED, 503, { started_at = "2025-01-01", finished_at = "2025-02-01",
      progress_pages = 400, edition_id = 503 })
    legacyStart(book, 103)

    App.wizard(api, Fixtures.confirmAll)
    App.sync(api)

    expect.eq(Store:planItem(bookId(book)).state, "conflict", "card state")
    expect.eq(#App.writes(api), 0, "nothing sent")
    expect.eq(api:userBookByBook(103).status_id, STATUS.FINISHED, "server status kept")
    expect.eq(api:readsOf(103)[1].finished_at, "2025-02-01", "finish date kept")
  end)

  it("5. a book matched in the wizard and already on the shelf keeps its remote dates and rating", function()
    local book = Fixtures.book(1, { span = 20 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    local user_book = api:seedShelf(101, STATUS.FINISHED, 501, { started_at = "2025-01-01",
      finished_at = "2025-02-01", progress_pages = 400, edition_id = 501 })
    user_book.rating = 5

    App.wizard(api, function(_, draft)
      Fixtures.confirmAll(_, draft)
      draft.rating = 2
    end)
    App.sync(api)

    expect.eq(#api:callsOf("insertUserBook"), 0, "no second user_book over the shelf entry")
    expect.eq(Store:activeLink(bookId(book)).user_book_id, user_book.id, "link follows the shelf entry")
    local reads = api:readsOf(101)
    expect.eq(#reads, 1, "one read")
    expect.eq(reads[1].started_at, "2025-01-01", "remote start kept")
    expect.eq(reads[1].finished_at, "2025-02-01", "remote finish kept")
    expect.eq(api:userBookByBook(101).rating, 5, "remote rating kept")
    expect.eq(Store:planItem(bookId(book)).state, "conflict", "differences go to the conflict card")
  end)

  it("legacy link, Reading on the server, DNF decided: sent as an update, no insert", function()
    local book = Fixtures.book(3, { span = 30, final_pct = 0.6, end_days_ago = 90, title = "Standalone" })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    api:seedShelf(103, STATUS.READING, 503, { started_at = "2025-01-01", progress_pages = 100, edition_id = 503 })
    legacyStart(book, 103)

    App.wizard(api, Fixtures.confirmAll)
    App.sync(api)

    expect.eq(api:userBookByBook(103).status_id, STATUS.DNF, "server status")
    expect.eq(#api:callsOf("insertUserBook"), 0, "no insert")
    expect.eq(api:readsOf(103)[1].started_at, "2025-01-01", "earlier remote start kept")
  end)
end)

describe("Legacy links in the matcher", function()
  before_each(function()
    Env.reset()
  end)

  it("N3/N5. matchAll and ISBN auto-accept leave a legacy-linked book to its card", function()
    local legacy_book = Fixtures.book(1, { span = 20 })
    local new_book = Fixtures.book(2, { span = 20, isbn = false, hc_title = "Synthetic Book 2" })
    App.device({ legacy_book, new_book })
    Store:meta("isbn_auto_accept", "1")
    local api = Fake:new(Fixtures.catalog({ legacy_book, new_book }))
    legacyStart(legacy_book, 101)

    local wizard = App.wizard(api, leaveCard)

    local id = bookId(legacy_book)
    expect.eq(wizard.accepted, 0, "no auto-accept over a legacy link")
    expect.eq(Store:planItem(id).state, "new", "legacy state kept")
    expect.eq(Store:planItem(id).candidates, nil, "no title candidates for a linked book")
    expect.eq(Store:activeLink(id).method, "legacy", "link untouched")
    expect.eq(#App.actions("pending", "status"), 0, "no status decided for it")
    expect.eq(Store:planItem(bookId(new_book)).state, "matched", "an unrelated book is no duplicate")
    App.sync(api)
    expect.eq(#App.writes(api), 0, "nothing sent")
  end)
end)

describe("Stuck and in-flight actions", function()
  before_each(function()
    Env.reset()
  end)

  it("N2. a quote stuck in sending is settled by the next sync though nothing else is pending", function()
    local book = Fixtures.book(2, { span = 30, final_pct = 0.6 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    App.wizard(api, Fixtures.confirmAll)
    App.sync(api)
    local link = Store:activeLink(bookId(book))
    Store:upsertAction({ book_id = bookId(book), link_id = link.id, type = "quote", key = "quote:abc",
      payload = { entry = "A quote", pct = 0.5 }, occurred_at = os.time(), source = "user" })
    api.failures = function(_, method) return method == "createJournalEntry" and "lost_response" or nil end
    App.sync(api)
    api.failures = {}
    expect.eq(#App.actions("sending", "quote"), 1, "quote waits in sending")

    expect.eq(Store:pendingCount(), 1, "the stuck quote counts")
    local result = App.sync(api)

    expect.ok(not result.nothing, "the engine ran")
    expect.eq(#App.actions("sent", "quote"), 1, "recovered as sent")
    expect.eq(#api:callsOf("createJournalEntry"), 1, "not sent twice")
  end)

  it("N4. a book removed on the website with only days pending goes to attention, not stuck", function()
    local book = Fixtures.book(2, { span = 20, final_pct = 0.5, end_days_ago = 3 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    App.wizard(api, Fixtures.confirmAll)
    App.sync(api)
    api:removeFromShelf(102)
    Gen.append(Env.dir, book.md5, { { page = 200, start_time = Gen.midnight(1) + 36000, duration = 60,
      total_pages = 300 } })
    local writes = #App.writes(api)

    local result = App.sync(api)

    local item = Store:planItem(bookId(book))
    expect.eq(item.state, "conflict", "attention state")
    expect.eq(item.suggest_reason, "removed_from_shelf", "reason key")
    expect.eq(Store:pendingCount(), 0, "its days are not pending")
    expect.ok(result.nothing, "nothing to send")
    expect.eq(#App.writes(api), writes, "nothing written")

    App.services(api).planner:decide(bookId(book), { status = STATUS.READING, started_at = item.started_at })
    App.sync(api)
    expect.eq(api:userBookByBook(102).status_id, STATUS.READING, "back on the shelf after the user's choice")
    expect.eq(#App.actions("pending"), 0, "the days went out")
  end)

  it("N6. a status recorded while its action is in flight goes out next", function()
    local book = Fixtures.book(2, { span = 30, final_pct = 0.6 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    App.wizard(api, Fixtures.confirmAll)
    App.sync(api)
    local id = bookId(book)
    recordStatus(id, STATUS.DNF)
    api.failures = function(_, method)
      if method == "updateUserBook" then
        recordStatus(id, STATUS.FINISHED) -- the user changes their mind while the request is out
      end
    end

    App.sync(api)
    api.failures = {}
    expect.eq(api:userBookByBook(102).status_id, STATUS.DNF, "the in-flight status arrived")
    local queued = App.actions("pending", "status")
    expect.eq(#queued, 1, "the later choice is queued")
    expect.eq(queued[1].payload.status_id, STATUS.FINISHED, "with its payload")

    App.sync(api)
    expect.eq(api:userBookByBook(102).status_id, STATUS.FINISHED, "the latest choice wins")
  end)

  it("N6. a choice changed back while in flight, or after a failed send, settles right", function()
    local book = Fixtures.book(2, { span = 30, final_pct = 0.6 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    App.wizard(api, Fixtures.confirmAll)
    App.sync(api)
    local id = bookId(book)
    recordStatus(id, STATUS.DNF)
    local action = App.actions("pending", "status")[1]

    Store:markSending(action.id, 1)
    recordStatus(id, STATUS.FINISHED)
    recordStatus(id, STATUS.DNF)
    Store:markSent(action.id, 1, {})
    expect.eq(#App.actions("sent", "status"), 1, "back to the sent value: nothing queued")

    recordStatus(id, STATUS.READING)
    Store:markSending(action.id, 1)
    recordStatus(id, STATUS.FINISHED)
    Store:setActionState(action.id, "pending")
    local queued = App.actions("pending", "status")
    expect.eq(queued[1].payload.status_id, STATUS.FINISHED, "a send put back takes the newer choice")
  end)
end)
