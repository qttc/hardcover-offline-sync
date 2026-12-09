-- The bookplate screens: the run outcome query behind the sync result, the look the result picks, the footer, and
-- every screen built over the inert widgets of support/ui.lua (what a screen was given is read, not its drawing).
local Env = require("spec/e2e/support/env")
local App = require("spec/e2e/support/app")
local Fake = require("spec/e2e/support/fake_hardcover")
local Fixtures = require("spec/e2e/support/fixtures")
local Gen = require("spec/e2e/support/stats_gen")
local Ui = require("spec/e2e/support/ui")

local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")
local KoreaderSource = require("hardcoveroffline/lib/sources/koreader")
local Store = require("hardcoveroffline/lib/store")

local function noop() end

local function syncBooks(books, fake_opts)
  App.device(books)
  local api = Fake:new(Fixtures.catalog(books), fake_opts)
  App.wizard(api, Fixtures.confirmAll)
  return App.sync(api), api
end

-- The result page as onDone builds it; Ui.load first, so the widget modules resolve to stubs.
local function resultPage(result)
  Ui.load()
  local SyncResult = require("hardcoveroffline/lib/ui/sync_result")
  local page = SyncResult.page { store = Store, result = result, wifi_off = true, on_close = noop,
    on_attention = noop }
  return page, SyncResult
end

-- Plate.head puts the headline third: kicker, span, headline.
local function headline(page)
  return page.body[1][3].text
end

local function caseOf(result)
  local _, SyncResult = resultPage(result)
  local books = SyncResult.sentBooks(result.run_id and Store:runOutcome(result.run_id) or {})
  return SyncResult.case(result, books, 0)
end

describe("Run outcome and the result look", function()
  before_each(function()
    Env.reset()
  end)

  it("one book: its days, range, page reached of the edition; the stage look; next run ticks the old page", function()
    local book = Fixtures.book(1, { span = 10, final_pct = 0.5 })
    local result, api = syncBooks({ book })
    local outcome = Store:runOutcome(result.run_id)
    expect.eq(#outcome, 1, "one book")
    local row = outcome[1]
    expect.eq(row.sent, result.sent, "every sent record of the run")
    expect.ok(row.days > 0 and row.first_day <= row.last_day, "days and their range")
    expect.eq(row.edition_pages, 400)
    expect.ok(row.pages > 0 and row.pages <= 400, "page reached")
    expect.eq(row.pages_before, nil, "nothing before the first run")
    expect.eq(caseOf(result), "single")
    expect.ok(headline(resultPage(result)):match("^%d+ records? delivered$"), headline(resultPage(result)))

    Gen.append(Env.dir, book.md5, { { page = 290, start_time = Gen.midnight(0) + 3600, duration = 600,
      total_pages = 300 } })
    KoreaderSource:deriveDays(book.md5)
    local second = App.sync(api)
    local next_row = Store:runOutcome(second.run_id)[1]
    expect.eq(next_row.pages_before, row.pages, "the tick: the page the first run sent")
    expect.eq(next_row.days, 1, "only the new day")
    expect.eq(headline(resultPage(second)), "1 day delivered")
  end)

  it("a few books: finished first, one row each, the list look", function()
    local books = { Fixtures.book(1, { final_pct = 0.5 }), Fixtures.book(2), Fixtures.book(3, { final_pct = 0.3 }) }
    local result = syncBooks(books)
    local _, SyncResult = resultPage(result)
    local sorted = SyncResult.sentBooks(Store:runOutcome(result.run_id))
    expect.eq(#sorted, 3)
    expect.eq(sorted[1].status_id, HARDCOVER.STATUS.FINISHED, "the finished book on top")
    expect.ok(sorted[1].status_at, "dated finish")
    expect.eq(caseOf(result), "few")
    expect.eq(headline(resultPage(result)), "3 books, " .. result.sent .. " records")
  end)

  it("a huge journal: 46 books get the tally look; the query stays under 30 ms", function()
    local books = {}
    for n = 1, 46 do
      books[n] = Fixtures.book(n, { span = 60, final_pct = n % 3 == 0 and 0.5 or 1 })
    end
    local result = syncBooks(books, { record_args = false })
    local outcome
    local cold = Env.timed(function() outcome = Store:runOutcome(result.run_id) end)
    local warm = Env.timed(function() Store:runOutcome(result.run_id) end)
    note(string.format("runOutcome on 46 books, %d records sent: first %.1f ms, then %.1f ms here",
      result.sent, cold, warm))
    expect.eq(#outcome, 46)
    expect.le(cold, 30, "runOutcome ms")
    expect.eq(caseOf(result), "huge")
    local page = resultPage(result)
    expect.eq(#page.buttons[1], 2, "Close and All books")
    local building = Env.timed(function() resultPage(result) end)
    note(string.format("sync result page data and widgets on 46 books: %.1f ms here", building))
  end)

  it("an interrupted run: sent of all in the headline, what waits, the framed note", function()
    local books = { Fixtures.book(1), Fixtures.book(2) }
    local result = syncBooks(books, { failures = { [6] = "offline", [7] = "offline", [8] = "offline" } })
    expect.eq(result.interrupted, true)
    local waiting = Store:pendingSummary().records
    expect.ok(waiting > 0, "something waits")
    expect.eq(caseOf(result), "interrupted")
    local page = resultPage(result)
    expect.eq(headline(page), result.sent .. " of " .. (result.sent + waiting) .. " records")
    expect.eq(page.body[1][5].text, "the connection dropped, the rest waits on the reader")
    expect.ok(page.body[#page.body][2][1].text:find(waiting .. " records that did not go out", 1, true), "note")
  end)

  it("the footer says only what is not zero", function()
    Ui.load()
    local SyncResult = require("hardcoveroffline/lib/ui/sync_result")
    local quiet = { sent = 1, skipped = 0, failed = 0, flat = 0, errors = {} }
    expect.same(SyncResult.footerLines(quiet, false), {})
    expect.same(SyncResult.footerLines({ sent = 1, skipped = 3, failed = 0, flat = 1, errors = {} }, true), {
      "1 day without a new page was left out.", "3 records were already on Hardcover.",
      "Wi-Fi was turned on for the sync and is off again." })
    expect.eq(SyncResult.case(quiet, {}, 1), "interrupted", "a conflict for the user wins")
    expect.eq(SyncResult.case(quiet, {}, 0), "few", "nothing new went out")
  end)
end)

describe("Bookplate screens build", function()
  before_each(function()
    Env.reset()
  end)

  it("waiting to send: books and records in the headline, the open book's row opens it", function()
    local books = { Fixtures.book(1), Fixtures.book(2) }
    App.device(books)
    App.wizard(Fake:new(Fixtures.catalog(books)), Fixtures.confirmAll)
    local current = Store:bookByMd5(books[1].md5).id
    local page = Ui.load().pending.show { store = Store, current_book_id = current, open_book = noop, sync = noop }
    expect.eq(headline(page), "2 books, " .. Store:pendingCount() .. " records")
    expect.eq((page.body[1][1][1].text:gsub("\xE2\x80\x89", "")), "HARDCOVER · NEVER SYNCED", "kicker in capitals")
    local rows = page.body[3]
    expect.eq(#rows, 2)
    expect.eq(page.buttons[1][2].primary, true, "Sync now is the main button")

    Env.reset()
    local empty = Ui.load().pending.show { store = Store, open_book = noop, sync = noop }
    expect.eq(headline(empty), "Nothing waits")
    expect.eq(rawget(empty, "footer"), nil, "no flat days, no footer")
  end)

  it("wizard start and summary: tally, found rows without zeros, summary rows back to the card", function()
    local books = { Fixtures.book(1), Fixtures.book(2, { final_pct = 0.4 }) }
    App.device(books)
    App.wizard(Fake:new(Fixtures.catalog(books)), Fixtures.confirmAll)
    local wizard = Ui.load().wizard:new { store = Store }
    wizard.books = { Store:book(Store:bookByMd5(books[1].md5).id), Store:book(Store:bookByMd5(books[2].md5).id) }
    for _, book in ipairs(wizard.books) do
      book.book_id = book.id
    end
    wizard.first_run = true
    wizard:showStart()
    local start = Ui.shown[#Ui.shown]
    expect.eq(headline(start), "2 books with reading history")
    expect.eq(start.buttons[1][2].primary, true)
    wizard.showCard = noop
    wizard:showSummary()
    local summary = Ui.shown[#Ui.shown]
    expect.eq(headline(summary), "2 books, " .. Store:pendingCount() .. " records")
    local rows = summary.body[3]
    expect.eq(#rows, 2, "one row per book")
  end)
end)
