-- Days without a new page: the device case of 1746 KOReader pages over a 497-page edition. A day that grew less
-- than one edition page is settled offline, so the menu count, the pending view and the sync agree.
local Env = require("spec/e2e/support/env")
local App = require("spec/e2e/support/app")
local Fake = require("spec/e2e/support/fake_hardcover")
local Fixtures = require("spec/e2e/support/fixtures")
local Gen = require("spec/e2e/support/stats_gen")

local KoreaderSource = require("hardcoveroffline/lib/sources/koreader")
local PageMapper = require("hardcoveroffline/lib/page_mapper")
local Store = require("hardcoveroffline/lib/store")

local PAGES, EDITION_PAGES = 1746, 497

local function editionPage(page)
  return PageMapper.mapPct(page / PAGES, EDITION_PAGES)
end

-- The KOReader page after `page` that still maps to the same edition page.
local function samePageAfter(page)
  local next_page = page + 1
  while editionPage(next_page + 1) == editionPage(page) do
    next_page = next_page + 1
  end
  expect.eq(editionPage(next_page), editionPage(page), "the fixture needs room inside one edition page")
  return next_page
end

local function readOn(book, days_ago, page)
  Gen.append(Env.dir, book.md5, { { page = page, start_time = Gen.midnight(days_ago) + 36000, duration = 600,
    total_pages = PAGES } })
end

-- A book read to 40% and synced: everything it had went out.
local function syncedBook()
  local book = Fixtures.book(1, { span = 10, end_days_ago = 3, pages = PAGES, final_pct = 0.4,
    edition_pages = EDITION_PAGES })
  App.device({ book })
  local api = Fake:new(Fixtures.catalog({ book }))
  App.wizard(api, Fixtures.confirmAll)
  App.sync(api)
  expect.eq(Store:pendingCount(), 0, "the first sync sent everything")
  local last = math.floor(book.expected.max_pct * PAGES + 1e-9)
  return book, api, Store:bookByMd5(book.md5).id, last
end

describe("Days without a new page", function()
  before_each(function()
    Env.reset()
  end)

  it("are settled offline on book close, left out of every count, and go back to the queue once they grow",
    function()
      local book, api, book_id, last = syncedBook()
      readOn(book, 2, samePageAfter(last))

      KoreaderSource:deriveDays(book.md5)

      local flat = App.actions("skipped", "day")
      expect.eq(#flat, 1, "the day is settled flat without the network")
      expect.eq(flat[1].last_error, "flat", "marked flat")
      expect.eq(Store:pendingCount(), 0, "the menu count leaves it out")
      local summary = Store:pendingSummary()
      expect.eq(summary.records, 0, "the pending view agrees with the count")
      expect.eq(summary.flat_days, 1, "and shows the flat day")
      expect.eq(summary.books[1].book_id, book_id, "under its book")
      expect.ok(summary.last_sync, "the last successful run")
      local pending = Store:bookPending(book_id)
      expect.eq(pending.flat_days, 1, "the book page shows it too")
      expect.ok(pending.sent_days > 0, "next to the days that went out")
      expect.ok(App.sync(api).nothing, "the sync agrees: nothing to send")

      readOn(book, 2, last + 40)
      KoreaderSource:deriveDays(book.md5)

      expect.eq(#App.actions("skipped", "day"), 0, "the grown day is no longer flat")
      expect.eq(App.actions("pending", "day")[1].last_error, nil, "and loses the mark")
      expect.eq(Store:pendingCount(), 1, "it waits to be sent")
      expect.eq(Store:pendingSummary().records, Store:pendingCount(), "both counts agree")
      local result = App.sync(api)
      expect.eq(result.sent, 1, "and goes out")
      expect.eq(result.flat, 0, "nothing flat in this run")
    end)

  it("are settled again before a run and reported with its result", function()
    local book, api, _, last = syncedBook()
    local same = samePageAfter(last)
    readOn(book, 2, same)
    readOn(book, 1, same + 40)

    local result = App.sync(api)

    expect.eq(result.flat, 1, "the flat day is reported")
    expect.eq(result.sent, 1, "the day with a new page goes out")
    expect.eq(result.skipped, 0, "nothing skipped online")
    expect.eq(#App.actions("skipped", "day"), 1, "the flat day stays settled")
  end)

  it("left pending by an older version are settled by the next plan", function()
    local book, api, _, last = syncedBook()
    readOn(book, 2, samePageAfter(last))
    KoreaderSource:deriveDays(book.md5)
    Store:setFlat(App.actions("skipped", "day")[1].id, false)
    expect.eq(Store:pendingCount(), 1, "an old flat day counts")

    expect.ok(App.sync(api).nothing, "the plan settles it: nothing to send")
    expect.eq(#App.actions("skipped", "day"), 1, "flat again")
  end)

  it("with daily = 0 are judged against the last sent day: the last day goes out with the page before it", function()
    local book, api, book_id, last = syncedBook()
    local item = Store:planItem(book_id)
    item.daily = false
    Store:savePlanItem(item)
    readOn(book, 2, last + 40)
    readOn(book, 1, samePageAfter(last + 40))

    local result = App.sync(api)

    expect.eq(result.flat, 0, "the last day is not flat: the day before it never goes out")
    expect.eq(result.sent, 1, "the last day goes out")
    local reads = api:readsOf(101)
    expect.eq(reads[#reads].progress_pages, editionPage(last + 40), "with its page")
  end)

  it("are none on a link without edition pages", function()
    local book = Fixtures.book(1, { span = 10, end_days_ago = 3, pages = PAGES, final_pct = 0.4 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    App.wizard(api, function(_, draft)
      draft.link.confirmed, draft.link.hc_edition_id, draft.link.edition_pages = true, nil, nil
    end)
    readOn(book, 2, samePageAfter(math.floor(book.expected.max_pct * PAGES + 1e-9)))

    KoreaderSource:deriveDays(book.md5)

    expect.eq(Store:activeLink(Store:bookByMd5(book.md5).id).edition_pages, nil, "linked without an edition")
    expect.eq(#App.actions("pending", "day"), #book.expected.days + 1, "every day waits for pages")
    expect.eq(#App.actions("skipped", "day"), 0, "none of them flat")
  end)
end)

-- Device find 06.12: a finished book's last day came back as «waiting» on every close. Its values were the same,
-- only the JSON key order differed, and the upsert compares payloads as text.
describe("A re-derived day with the same values", function()
  before_each(function()
    Env.reset()
  end)

  it("stays settled when the stored payload has its keys in another order", function()
    local book, _, _, last = syncedBook()
    local day = App.actions("sent", "day")
    day = day[#day]
    local reordered = string.format('{"total_pages":%d,"seconds":%d,"pct":%s,"page":%d}', day.payload.total_pages,
      day.payload.seconds, Store.encode(day.payload.pct), day.payload.page)
    Store.run("UPDATE action SET payload = ? WHERE id = ?", reordered, day.id)
    Store.run("UPDATE meta SET value = value - 1 WHERE key = 'schema_version'")
    Env.restart()

    KoreaderSource:deriveDays(book.md5)

    expect.eq(Store:pendingCount(), 0, "nothing waits: the day did not change")
    expect.eq(App.actions("sent", "day")[#App.actions("sent", "day")].id, day.id, "the last day is still sent")
    expect.ok(last > 0, "the book was read")
  end)
end)
