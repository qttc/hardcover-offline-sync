-- Scenario 9: the performance canon of CLAUDE.md, measured on this machine (the device is ~10x slower).
local ffi = require("ffi")

local Env = require("spec/e2e/support/env")
local App = require("spec/e2e/support/app")
local Fake = require("spec/e2e/support/fake_hardcover")
local Fixtures = require("spec/e2e/support/fixtures")
local Gen = require("spec/e2e/support/stats_gen")

local KoreaderSource = require("hardcoveroffline/lib/sources/koreader")
local Store = require("hardcoveroffline/lib/store")

ffi.cdef([[
  struct e2e_timespec { long tv_sec; long tv_nsec; };
  int clock_gettime(int clock_id, struct e2e_timespec *tp);
]])
local CLOCK_MONOTONIC = ffi.os == "OSX" and 6 or 1
local ts = ffi.new("struct e2e_timespec")

-- Wall time in ms: SQLite commits wait on the disk, CPU time alone would hide that.
local function nowMs()
  ffi.C.clock_gettime(CLOCK_MONOTONIC, ts)
  return tonumber(ts.tv_sec) * 1000 + tonumber(ts.tv_nsec) / 1e6
end

local function timed(fn)
  local start = nowMs()
  fn()
  return nowMs() - start
end

local function median(values)
  table.sort(values)
  return values[math.ceil(#values / 2)]
end

-- As onCloseDocument does it: one transaction around deriveDays.
local function deriveInTransaction(md5)
  Store:transaction(function()
    KoreaderSource:deriveDays(md5)
  end)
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
