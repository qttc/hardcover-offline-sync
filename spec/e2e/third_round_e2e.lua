-- Third-round review: the sync as main.lua starts it (startSync → wizard → sync_progress → engine), a book that
-- left the shelf before any status went out, a choice recorded during an interrupted status send, a stuck quote of
-- a replaced link.
local Env = require("spec/e2e/support/env")
local App = require("spec/e2e/support/app")
local Fake = require("spec/e2e/support/fake_hardcover")
local Fixtures = require("spec/e2e/support/fixtures")
local Gen = require("spec/e2e/support/stats_gen")
local Ui = require("spec/e2e/support/ui")

local STATUS = require("hardcoveroffline/lib/constants/hardcover").STATUS
local Store = require("hardcoveroffline/lib/store")

local function bookId(book)
  return Store:bookByMd5(book.md5).id
end

local function leaveCard()
  return false
end

local function recordStatus(book_id, status_id)
  local link = Store:activeLink(book_id)
  Store:upsertAction({ book_id = book_id, link_id = link.id, type = "status", key = "status:1",
    payload = { status_id = status_id }, occurred_at = os.time(), source = "user" })
end

describe("Sync now as main.lua runs it", function()
  before_each(function()
    Env.reset()
  end)

  it("a book linked in the old plugin gets its card on the first sync", function()
    local book = Fixtures.book(1, { span = 20 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    App.legacyStart({ [App.bookPath(book)] = { book_id = 101, edition_id = 501, pages = 400, title = book.title } })

    Ui.app(App.services(api)):startSync()

    local start = Ui.lastWith("title")
    expect.eq(start and start.title, "First sync", "the wizard opens instead of «Nothing to send»")
    start.buttons[1][2].callback()
    local card = Ui.lastWith("book")
    expect.eq(card and card.book.id, bookId(book), "the legacy-linked book's card")
    expect.eq(#App.writes(api), 0, "nothing sent before the card")
  end)

  it("ISBN auto-accept with no card left: the send builds the plan again and goes out", function()
    local book = Fixtures.book(1, { span = 20 })
    App.device({ book })
    Store:meta("isbn_auto_accept", "1")
    local api = Fake:new(Fixtures.catalog({ book }))

    Ui.app(App.services(api)):startSync()
    Ui.lastWith("ok_callback").ok_callback()
    Env.drain()

    local user_book = api:userBookByBook(101)
    expect.ok(user_book, "the auto-accepted book is on the shelf, not «plan is out of date»")
    expect.eq(user_book.status_id, STATUS.FINISHED, "as Read")
  end)
end)

describe("Sync now after the first sync", function()
  before_each(function()
    Env.reset()
  end)

  it("sends what waits without the card of a new book, and the result names the book", function()
    local known, new = Fixtures.book(1, { final_pct = 0.6, span = 20 }), Fixtures.book(2)
    App.device({ known, new })
    local api = Fake:new(Fixtures.catalog({ known, new }))
    App.wizard(api, function(book, draft)
      return book.md5 == known.md5 and Fixtures.confirmAll(book, draft)
    end)
    App.sync(api)
    require("spec/e2e/support/stats_gen").append(Env.dir, known.md5, { { page = 99, start_time = os.time() - 600,
      duration = 60, total_pages = 100 } })
    require("hardcoveroffline/lib/sources/koreader"):deriveDays(known.md5)
    expect.ok(Store:pendingCount() > 0, "something waits")

    Ui.app(App.services(api)):startSync({ agreed = true })
    Env.drain()

    expect.eq(Store:pendingCount(), 0, "sent at once")
    expect.eq(Store:newBookCount(), 1, "the new book still waits for its card")
  end)
end)

describe("Third-round engine and planner fixes", function()
  before_each(function()
    Env.reset()
  end)

  it("a book whose status matched the shelf and was never sent, removed on the website, goes to attention", function()
    -- Read to 60%: the day after the removal reaches a new page, a flat one would have nothing to send.
    local book = Fixtures.book(1, { span = 20, end_days_ago = 3, final_pct = 0.6 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    api:seedShelf(101, STATUS.READING, 501)
    App.wizard(api, Fixtures.confirmAll)
    App.sync(api)
    expect.eq(#App.actions("skipped", "status"), 1, "the status was already on the shelf")
    expect.eq(#App.actions("sent", "status"), 0, "and never sent")
    api:removeFromShelf(101)
    Gen.append(Env.dir, book.md5, { { page = 290, start_time = Gen.midnight(1) + 36000, duration = 60,
      total_pages = 300 } })

    local result = App.sync(api)

    local item = Store:planItem(bookId(book))
    expect.eq(item.state, "conflict", "attention state")
    expect.eq(item.suggest_reason, "removed_from_shelf", "reason key")
    expect.eq(Store:pendingCount(), 0, "no sync offered forever")
    expect.ok(result.nothing, "nothing to send")
  end)

  it("a choice recorded during an interrupted status send waits for a fresh plan", function()
    local book = Fixtures.book(2, { span = 30, final_pct = 0.6 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    App.wizard(api, Fixtures.confirmAll)
    App.sync(api)
    local id = bookId(book)
    recordStatus(id, STATUS.DNF)
    api.failures = function(_, method)
      if method == "updateUserBook" then
        recordStatus(id, STATUS.FINISHED)
        return "kill_before"
      end
    end
    expect.eq(App.sync(api), nil, "killed mid-send")
    Env.restart()
    api.failures = {}
    local updates = #api:callsOf("updateUserBook")

    App.sync(api)

    expect.eq(#api:callsOf("updateUserBook"), updates, "not sent in the recovering run")
    local queued = App.actions("pending", "status")
    expect.eq(#queued, 1, "left pending")
    expect.eq(queued[1].payload.status_id, STATUS.FINISHED, "with the later choice")
    App.sync(api)
    expect.eq(api:userBookByBook(102).status_id, STATUS.FINISHED, "the next plan sends it")
  end)

  it("a quote stuck in sending on a replaced link is not counted and settles as superseded", function()
    local book = Fixtures.book(2, { span = 20 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    local services = App.services(api)
    services.planner:build()
    local id = bookId(book)
    local function decide(hc_book_id)
      services.planner:decide(id, { status = STATUS.READING, link = { hc_book_id = hc_book_id,
        hc_edition_id = hc_book_id + 400, edition_pages = 400, method = "isbn", confirmed = true } })
    end
    decide(102)
    local old_link = Store:activeLink(id)
    Store:upsertAction({ book_id = id, link_id = old_link.id, type = "quote", key = "quote:abc",
      payload = { entry = "A quote" }, occurred_at = os.time(), source = "user" })
    Store:markSending(App.actions("pending", "quote")[1].id, 1)
    decide(103)

    expect.eq(Store:pendingCount(), #Store:pendingActions(id), "the old link's quote is not pending")
    App.sync(api)

    expect.eq(#App.actions("superseded", "quote"), 1, "settled as superseded")
    expect.eq(#App.actions("sending"), 0, "nothing stuck")
    expect.eq(#api:callsOf("createJournalEntry") + #api:callsOf("findJournalEntries"), 0, "no request for it")
  end)
end)
