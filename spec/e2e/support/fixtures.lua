-- Synthetic libraries shared by the scenarios: local books (statistics rows) and the matching Hardcover catalog.
local Gen = require("spec/e2e/support/stats_gen")

local PageMapper = require("hardcoveroffline/lib/page_mapper")

local Fixtures = {}

-- Local book n ↔ Hardcover book 100 + n, edition 500 + n. opts go to Gen.book; isbn = false drops the ISBN.
function Fixtures.book(n, opts)
  opts = opts or {}
  local book = Gen.book({
    md5 = string.format("md5-%04d", n), title = opts.title or ("Synthetic Book " .. n), authors = "Author " .. n,
    span = opts.span or 60, end_days_ago = opts.end_days_ago or 2, pages = opts.pages or 300,
    final_pct = opts.final_pct, seed = opts.seed or n, gap = opts.gap, fb2_change_at = opts.fb2_change_at,
    back_and_forth = opts.back_and_forth, rows_per_day = opts.rows_per_day,
  })
  if opts.isbn ~= false then
    book.isbn = string.format("978%010d", n)
  end
  book.status = opts.status
  book.hc = { id = 100 + n, title = opts.hc_title or book.title, authors = book.authors,
    editions = { { id = 500 + n, pages = opts.edition_pages or 400, isbn_13 = book.isbn, edition_format = "E-Book" } } }
  return book
end

function Fixtures.catalog(books)
  local catalog = {}
  for _, book in ipairs(books) do
    table.insert(catalog, book.hc)
  end
  return catalog
end

-- action_at as the engine sends it for a local timestamp (UTC "YYYY-MM-DDTHH:MM:SSZ").
function Fixtures.isoTime(ts)
  return os.date("!%Y-%m-%dT%H:%M:%SZ", ts)
end

-- The card walk of a user who presses "This is it" and picks the first edition: confirms title matches.
function Fixtures.confirmAll(_, draft)
  local link = draft.link
  if link then
    link.confirmed = true
    if not link.edition_pages then
      link.hc_edition_id, link.edition_pages = 500 + link.hc_book_id - 100, 400
    end
  end
end

-- Four books over 60 days: finished with fb2 page growth, reading back and forth, finished with gaps, title-only.
function Fixtures.library()
  return {
    Fixtures.book(1, { fb2_change_at = 20, gap = 60 }),
    Fixtures.book(2, { final_pct = 0.6, back_and_forth = true, gap = 3 }),
    Fixtures.book(3, { gap = 2 }),
    Fixtures.book(4, { isbn = false, final_pct = 0.5 }),
  }
end

-- Statistics days of the books, summed.
function Fixtures.totalDays(books)
  local n = 0
  for _, book in ipairs(books) do
    n = n + #book.expected.days
  end
  return n
end

-- Scenario 1 checks for one book on the fake server: one event per reading day, dates, pages, one read.
function Fixtures.assertBookOnServer(api, book, edition_pages, finished)
  local events = api:progressEvents(book.hc.id)
  local days = book.expected.days
  expect.eq(#events, #days, book.title .. ": progress events = reading days")
  local last_pages = -1
  for i, day in ipairs(days) do
    local event = events[i]
    expect.eq(event.action_at, Fixtures.isoTime(day.last_at), book.title .. " day " .. i .. " action_at")
    expect.eq(event.pages, PageMapper.mapPct(day.pct, edition_pages), book.title .. " day " .. i .. " pages")
    expect.ok(event.pages >= last_pages, book.title .. ": pages never go back")
    last_pages = event.pages
    if i > 1 then
      expect.ok(event.action_at > events[i - 1].action_at, book.title .. ": dates ascend")
    end
  end
  local reads = api:readsOf(book.hc.id)
  expect.eq(#reads, 1, book.title .. ": one read")
  expect.eq(reads[1].started_at, days[1].date, book.title .. ": started_at is the first reading day")
  expect.eq(reads[1].finished_at, finished and days[#days].date or nil, book.title .. ": finished_at")
end

return Fixtures
