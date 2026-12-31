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
    expect.ok(headline(resultPage(result)):match("^%d+ reading days? sent$"), headline(resultPage(result)))

    Gen.append(Env.dir, book.md5, { { page = 290, start_time = Gen.midnight(0) + 3600, duration = 600,
      total_pages = 300 } })
    KoreaderSource:deriveDays(book.md5)
    local second = App.sync(api)
    local next_row = Store:runOutcome(second.run_id)[1]
    expect.eq(next_row.pages_before, row.pages, "the tick: the page the first run sent")
    expect.eq(next_row.days, 1, "only the new day")
    expect.eq(headline(resultPage(second)), "1 reading day sent")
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
    expect.eq(headline(resultPage(result)), "3 books sent")
  end)

  it("a huge journal: 46 books get the tally look; the query stays under 30 ms", function()
    local books = {}
    for n = 1, 46 do
      books[n] = Fixtures.book(n, { span = 60, final_pct = n % 3 == 0 and 0.5 or 1 })
    end
    local result = syncBooks(books, { record_args = false })
    local outcome
    local cold = Env.timed(function() outcome = Store:runOutcome(result.run_id) end)
    local warm, summary = {}, {}
    for i = 1, 9 do
      warm[i] = Env.timed(function() Store:runOutcome(result.run_id) end)
      summary[i] = Env.timed(function() Store:pendingSummary() end)
    end
    table.sort(warm)
    table.sort(summary)
    note(string.format("runOutcome on 46 books, %d records sent: first %.1f ms, then median %.1f ms here "
      .. "(pendingSummary %.1f ms)", result.sent, cold, warm[5], summary[5]))
    expect.eq(#outcome, 46)
    expect.le(cold, 30, "runOutcome ms")
    -- Measured against a query of the same store, so a busy machine does not fail it: 4x before the page sent
    -- before went through the link's actions, about 1x after.
    expect.le(warm[5], 2 * summary[5], "runOutcome against pendingSummary")
    expect.eq(caseOf(result), "huge")
    local page = resultPage(result)
    expect.eq(#page.buttons[1], 2, "Close and All books")
    local building = Env.timed(function() resultPage(result) end)
    local logged = App.journal("sync_result")
    expect.same({ logged.case, logged.books }, { "huge", "46" }, "sync_result case and books")
    note(string.format("sync result page on 46 books: %.1f ms here, data %s ms, widgets %s ms (inert)", building,
      logged.data_ms, logged.build_ms))
  end)

  it("an interrupted run: sent of all in the headline, what waits, the framed note", function()
    local books = { Fixtures.book(1), Fixtures.book(2) }
    local result = syncBooks(books, { failures = { [6] = "offline", [7] = "offline", [8] = "offline" } })
    expect.eq(result.interrupted, true)
    local waiting = #Store:pendingSummary().books
    expect.ok(waiting > 0, "something waits")
    expect.eq(caseOf(result), "interrupted")
    local page = resultPage(result)
    expect.eq(headline(page), "Sent " .. (2 - waiting) .. " of 2 books")
    expect.eq(page.body[1][5].text, "The connection dropped, the rest goes next time")
    expect.ok(page.body[#page.body][2][1].text:find(waiting .. " book", 1, true), "note")
    expect.ok(page.body[#page.body][2][1].text:find("did not go out in full", 1, true), "note")
  end)

  -- Plate.rows gives one column per book: a span, then the line whose group holds the numeral and the title.
  local function rowTitles(page)
    local titles = {}
    for _, row in ipairs(page.body[3]) do
      table.insert(titles, row[2][1][2].text)
    end
    return titles
  end

  it("an interrupted run names a partly sent book once, with its count", function()
    local books = { Fixtures.book(1), Fixtures.book(2) }
    local result = syncBooks(books, { failures = { [6] = "offline", [7] = "offline", [8] = "offline" } })
    local partly
    for _, book in ipairs(Store:pendingSummary().books) do
      for _, sent in ipairs(Store:runOutcome(result.run_id)) do
        partly = partly or book.records > 0 and sent.sent > 0 and sent.book_id == book.book_id
      end
    end
    expect.ok(partly, "a book with records both sent and waiting")
    local seen = {}
    for _, title in ipairs(rowTitles(resultPage(result))) do
      expect.eq(seen[title], nil, title .. " listed twice")
      seen[title] = true
    end
  end)

  it("a record Hardcover refused counts in the headline's total", function()
    local refused = false
    local result = syncBooks({ Fixtures.book(1) }, { failures = function(_, method)
      if method == "updateRead" and not refused then
        refused = true
        return "api"
      end
    end })
    expect.eq(result.failed, 1)
    expect.eq(headline(resultPage(result)), "Sent 0 of 1 book", "the refused record keeps its book unsent")
  end)

  it("a volume group is one book of the run, under its last volume", function()
    local vol1 = Fixtures.book(1, { span = 6, end_days_ago = 6, pages = 1710, gap = 1000, edition_pages = 1216 })
    local vol2 = Fixtures.book(2, { span = 6, end_days_ago = 1, pages = 1622, gap = 1000 })
    App.device({ vol1, vol2 })
    local api = Fake:new(Fixtures.catalog({ vol1 }))
    local services = App.services(api)
    services.planner:build()
    local id1, id2 = Store:bookByMd5(vol1.md5).id, Store:bookByMd5(vol2.md5).id
    for i, vol in ipairs({ vol1, vol2 }) do
      services.planner:decide(i == 1 and id1 or id2, { status = HARDCOVER.STATUS.FINISHED,
        started_at = vol.expected.first_at, finished_at = vol.expected.last_at,
        link = { hc_book_id = 101, hc_edition_id = i == 1 and 501 or nil, edition_pages = i == 1 and 1216 or nil,
          method = "manual", confirmed = true, volume_of = i == 2 and id1 or nil } })
    end
    local result = App.sync(api)
    local outcome = Store:runOutcome(result.run_id)
    expect.eq(#outcome, 1, "one book, as in waiting to send")
    expect.eq(outcome[1].book_id, id2, "the lead")
    expect.eq(outcome[1].sent, result.sent, "the records of both volumes")
    expect.eq(outcome[1].days, 11, "one day per calendar day")
    expect.eq(outcome[1].status_id, HARDCOVER.STATUS.FINISHED)
    expect.eq(caseOf(result), "single")
  end)

  it("the footer says only what is not zero", function()
    Ui.load()
    local SyncResult = require("hardcoveroffline/lib/ui/sync_result")
    local quiet = { sent = 1, skipped = 0, failed = 0, errors = {} }
    expect.same(SyncResult.footerLines(quiet, nil, 0), {})
    expect.same(SyncResult.footerLines({ sent = 1, skipped = 3, failed = 0, errors = {} }, "off", 0), {
      "Some of it was already on Hardcover and was left as is.", "Wi-Fi was on for the sync and is off again." })
    expect.same(SyncResult.footerLines(quiet, "on", 0), { "Wi-Fi was on before the sync and stays on." })
    expect.same(SyncResult.footerLines(quiet, nil, 2), { "2 new books are waiting in the wizard." })
    expect.eq(SyncResult.case(quiet, {}, 1), "interrupted", "a conflict for the user wins")
    expect.eq(SyncResult.case(quiet, {}, 0), "few", "nothing new went out")
  end)
end)

describe("Bookplate screens build", function()
  before_each(function()
    Env.reset()
  end)

  it("waiting to send: books and reading days in the headline, the open book's row opens it", function()
    local books = { Fixtures.book(1), Fixtures.book(2) }
    App.device(books)
    App.wizard(Fake:new(Fixtures.catalog(books)), Fixtures.confirmAll)
    local current = Store:bookByMd5(books[1].md5).id
    local page = Ui.load().pending.show { store = Store, current_book_id = current, open_book = noop, sync = noop }
    expect.eq(headline(page), "2 books, " .. Store:pendingDays() .. " reading days")
    local logged = App.journal("pending_page")
    expect.same({ logged.books, logged.records }, { "2", tostring(Store:pendingCount()) }, "pending_page counts")
    expect.ok(tonumber(logged.data_ms) and tonumber(logged.build_ms) and tonumber(logged.ms), "pending_page times")
    expect.eq((page.body[1][1][1].text:gsub("\xE2\x80\x89", "")), "HARDCOVER · NEVER SYNCED", "kicker in capitals")
    local rows = page.body[3]
    expect.eq(#rows, 2)
    expect.eq(page.buttons[1][2].primary, true, "Sync now is the main button")
    local texts = table.concat(Ui.texts(page), "\n")
    expect.ok(texts:find("Everything is kept on the reader, nothing gets lost.", 1, true), "the sub-line")
    expect.ok(texts:find("status · .+ – "), "what waits per book: " .. texts)
    expect.ok(not texts:find("record", 1, true), "no records on the page: " .. texts)

    Env.reset()
    local empty = Ui.load().pending.show { store = Store, open_book = noop, sync = noop }
    expect.eq(headline(empty), "Nothing waits")
    expect.eq(rawget(empty, "footer"), nil, "no flat days, no footer")
  end)

  it("the numerals go past 89", function()
    Ui.load()
    local Plate = require("hardcoveroffline/lib/ui/plate")
    expect.eq(Plate.roman(46), "xlvi.")
    expect.eq(Plate.roman(90), "xc.")
    expect.eq(Plate.roman(149), "cxlix.")
  end)

  -- A TextBoxWidget paints its whole width: two of the full width in one place leave only the second on screen.
  it("book page: the page caption and the share stand side by side", function()
    local BookPage = Ui.load().book_page
    local bar = BookPage.progressBar({ progress = function() return 0.38, nil, "page 187 of 497" end }, 900)
    local line = bar[#bar]
    expect.eq(line[1].text, "page 187 of 497")
    expect.eq(line[2].text, "38%")
    expect.eq(line[1].width + line[2].width, 900, "no overlap")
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
    expect.eq(headline(summary), "2 books, " .. Store:pendingDays() .. " reading days")
    local rows = summary.body[3]
    expect.eq(#rows, 2, "one row per book")

    -- The matcher's accepted books are on the list, decided: auto_count must not count them twice.
    local skipped = Store:planItem(wizard.books[1].id)
    skipped.state = "skipped"
    Store:savePlanItem(skipped)
    wizard.auto_count = 1
    wizard:showSummary()
    summary = Ui.shown[#Ui.shown]
    expect.ok(headline(summary):find("^1 book, "), headline(summary))
    expect.eq(summary.buttons[1][2].text, "Send 1 book", "the button counts the same books")
    expect.eq(wizard:summaryRows()[1].value, "skipped")
    skipped.state = "in_sync"
    Store:savePlanItem(skipped)
    expect.eq(wizard:summaryRows()[1].value, "same on Hardcover")
  end)
end)
