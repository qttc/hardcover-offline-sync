-- Scenario 9: the performance canon of CLAUDE.md, measured on this machine (the device is ~10x slower).
local Env = require("spec/e2e/support/env")
local App = require("spec/e2e/support/app")
local Fake = require("spec/e2e/support/fake_hardcover")
local Fixtures = require("spec/e2e/support/fixtures")
local Gen = require("spec/e2e/support/stats_gen")

local KoreaderSource = require("hardcoveroffline/lib/sources/koreader")
local StatisticsDb = require("hardcoveroffline/lib/sources/statistics_db")
local Store = require("hardcoveroffline/lib/store")

local timed = Env.timed

local function median(values)
  table.sort(values)
  return values[math.ceil(#values / 2)]
end

-- As onCloseDocument does it: one transaction around deriveDays.
local function deriveInTransaction(md5, ui)
  Store:transaction(function()
    KoreaderSource:deriveDays(md5, ui)
  end)
end

local function medianOf(runs, fn)
  local times = {}
  for i = 1, runs do
    times[i] = timed(fn)
  end
  return median(times)
end

-- The 20 000-row book, linked, its days recorded once as a close records them.
local function denseLinkedBook()
  local book = Fixtures.book(1, { span = 101, gap = 100000, rows_per_day = 200 })
  App.device({ book })
  KoreaderSource:scanBooks()
  Store:setLink(Store:bookByMd5(book.md5).id, { hc_book_id = 101, hc_edition_id = 501, edition_pages = 400,
    method = "isbn", confirmed = true })
  deriveInTransaction(book.md5)
  return book
end

describe("9. Performance canon", function()
  before_each(function()
    Env.reset()
  end)

  it("deriveDays on a book with 20 000 page rows: <= 200 ms here", function()
    local book = Fixtures.book(1, { span = 101, gap = 100000, rows_per_day = 200 })
    App.device({ book })
    KoreaderSource:scanBooks()
    local book_id = Store:bookByMd5(book.md5).id
    Store:setLink(book_id, { hc_book_id = 101, hc_edition_id = 501, edition_pages = 400, method = "isbn",
      confirmed = true })

    local first = timed(function() deriveInTransaction(book.md5) end)
    local repeats = {}
    for i = 1, 5 do
      repeats[i] = timed(function() deriveInTransaction(book.md5) end)
    end
    local steady = median(repeats)
    note(string.format("deriveDays, %d rows / %d days: first %.1f ms (inserts days), then median %.1f ms; "
      .. "%.0f rows/ms; device estimate x10: %.0f ms", #book.rows, #book.expected.days, first, steady,
      #book.rows / steady, steady * 10))
    expect.ok(#book.rows >= 20000, "20 000 rows")
    -- The fixture reaches the end on day 2: the other days are flat.
    expect.eq(#App.actions("pending", "day") + #App.actions("skipped", "day"), #book.expected.days,
      "one day action per reading day")
    expect.le(first, 200, "first deriveDays ms")
    expect.le(steady, 200, "steady deriveDays ms")
  end)

  it("book page days on 20 000 page rows: the journal and the last day, 3x cheaper than every row", function()
    local book = denseLinkedBook()
    local before = medianOf(9, function() KoreaderSource.aggregateDays(StatisticsDb:pageRows(book.md5)) end)
    local after = medianOf(9, function() KoreaderSource.readingStats(book.md5) end)
    note(string.format("book page days, %d rows / %d days: every row %.1f ms, journal + last day %.1f ms here; "
      .. "device estimate x10: %.0f -> %.0f ms", #book.rows, #book.expected.days, before, after, before * 10,
      after * 10))
    expect.le(after * 3, before, "journal read ms x3")
  end)

  -- The reader sleeps and wakes many times a day without reading: each sleep records the days again.
  it("sleep with nothing read since the last record: no statistics flush, no writes, no settling", function()
    local book = denseLinkedBook()
    local flushes = 0
    local ui = { statistics = { page_stat = { [12] = { { os.time(), 0 } } },
      insertDB = function() flushes = flushes + 1 end } }
    local changes = App.changes()
    local idle = medianOf(9, function() deriveInTransaction(book.md5, ui) end)
    expect.eq(App.changes() - changes, 0, "rows written")
    expect.eq(flushes, 0, "insertDB with only the page open now")
    ui.statistics.page_stat[12][1][2] = 40
    deriveInTransaction(book.md5, ui)
    expect.eq(flushes, 1, "a page read is flushed")
    Gen.append(Env.dir, book.md5, { { page = 7, start_time = os.time() - 60, duration = 40, total_pages = 300 } })
    changes = App.changes()
    local grown = timed(function() deriveInTransaction(book.md5, ui) end)
    expect.ok(App.changes() > changes, "a grown day is recorded")
    note(string.format("sleep on the 20 000-row book: %.1f ms with nothing new (no writes), %.1f ms with a page "
      .. "read; device estimate x10: %.0f / %.0f ms plus the flash commits saved", idle, grown, idle * 10,
      grown * 10))
  end)

  it("store open + scanBooks of 200 books", function()
    local books = {}
    for n = 1, 200 do
      books[n] = Fixtures.book(n, { span = 3, gap = 100000 })
    end
    App.device(books)
    Env.restart()
    local cold = timed(function()
      Store:open()
      KoreaderSource:scanBooks()
    end)
    Env.restart()
    local warm = timed(function()
      Store:open()
      KoreaderSource:scanBooks()
    end)
    expect.eq(#App.query("SELECT id FROM book"), 200, "200 books in the store")
    note(string.format("store open + scanBooks, 200 books: %.1f ms on a new database, %.1f ms on an existing one",
      cold, warm))
  end)

  it("memory: a full plan + wizard + sync of 46 books grows the heap by <= 1 MB after collectgarbage()", function()
    local books = {}
    for n = 1, 46 do
      books[n] = Fixtures.book(n, { span = 60, final_pct = n % 3 == 0 and 0.5 or 1, isbn = n % 5 ~= 0 })
    end
    App.device(books)
    local api = Fake:new(Fixtures.catalog(books), { record_args = false })
    collectgarbage()
    collectgarbage()
    local before = collectgarbage("count")
    local elapsed = timed(function()
      App.wizard(api, Fixtures.confirmAll)
      App.sync(api)
    end)
    local requests, limiter_s = #api.calls, Env.clock.now
    api:forget() -- the fake server's own data is not the plugin's
    collectgarbage()
    collectgarbage()
    local growth = collectgarbage("count") - before
    note(string.format("46 books: %d requests, ~%.0f min at the 1 req/s limiter, plan+wizard+sync %.0f ms here; "
      .. "heap growth after GC %.0f KB", requests, limiter_s / 60, elapsed, growth))
    expect.eq(#App.actions("pending"), 0, "everything sent")
    expect.le(growth, 1024, "heap growth KB")
  end)
end)
