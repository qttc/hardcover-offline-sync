-- Volumes: two local files of one Hardcover book («Страхи мудреца», том 1 и том 2) go out as one read.
-- Shapes of the first live sync: volume 1 1710 KOReader pages read over 6 days, volume 2 1622 pages over the next
-- 6 days, one calendar day shared, 11 reading days in all. Plus the device state before groups existed (two decided
-- links, per-volume days pending, the read already fixed by hand on the account) and a title link without edition.
local Env = require("spec/e2e/support/env")
local App = require("spec/e2e/support/app")
local Fake = require("spec/e2e/support/fake_hardcover")
local Fixtures = require("spec/e2e/support/fixtures")
local Gen = require("spec/e2e/support/stats_gen")

local STATUS = require("hardcoveroffline/lib/constants/hardcover").STATUS
local PageMapper = require("hardcoveroffline/lib/page_mapper")
local Store = require("hardcoveroffline/lib/store")

local EDITION_PAGES = 1216

local function volumes()
  local vol1 = Fixtures.book(1, { span = 6, end_days_ago = 6, pages = 1710, gap = 1000,
    edition_pages = EDITION_PAGES })
  local vol2 = Fixtures.book(2, { span = 6, end_days_ago = 1, pages = 1622, gap = 1000 })
  return vol1, vol2
end

-- The cumulative progress the group must send per calendar day, a shared day keeping volume 2's value.
local function expectedDays(vol1, vol2)
  local share1 = 1710 / (1710 + 1622)
  local by_date, dates = {}, {}
  for i, vol in ipairs({ vol1, vol2 }) do
    for _, day in ipairs(vol.expected.days) do
      if not by_date[day.date] then
        table.insert(dates, day.date)
      end
      by_date[day.date] = { pct = i == 1 and share1 * day.pct or share1 + (1 - share1) * day.pct,
        last_at = day.last_at }
    end
  end
  table.sort(dates)
  return dates, by_date
end

-- Decisions as two cards would give them; volume_of on the second joins the group (nil: the old behaviour).
local function decideBoth(api, vol1, vol2, opts)
  local services = App.services(api)
  services.planner:build()
  local id1, id2 = Store:bookByMd5(vol1.md5).id, Store:bookByMd5(vol2.md5).id
  local edition = opts.edition ~= false
  for i, vol in ipairs({ vol1, vol2 }) do
    local id = i == 1 and id1 or id2
    services.planner:decide(id, { status = i == 1 and STATUS.FINISHED or opts.status2,
      started_at = vol.expected.first_at, finished_at = opts.status2 == STATUS.FINISHED and vol.expected.last_at or nil,
      link = { hc_book_id = 101, hc_edition_id = edition and i == 1 and 501 or nil,
        edition_pages = edition and i == 1 and EDITION_PAGES or nil, method = "manual", confirmed = true,
        volume_of = i == 2 and opts.join and id1 or nil } })
  end
  return id1, id2
end

describe("Volumes of one Hardcover book", function()
  before_each(function()
    Env.reset()
  end)

  it("go out as one read: first day to last day, one record per calendar day, cumulative pages", function()
    local vol1, vol2 = volumes()
    App.device({ vol1, vol2 })
    local api = Fake:new(Fixtures.catalog({ vol1 }))
    local id1, id2 = decideBoth(api, vol1, vol2, { status2 = STATUS.FINISHED, join = true })

    expect.eq(#Store:booksLinkedTo(101), 2, "both files linked to the book")
    local group = Store:volumeGroup(id2)
    expect.eq(#group, 2, "one group")
    expect.eq(group[1].book_id, id1, "volume 1 first")
    expect.eq(group[1].pages, 1710, "KOReader pages of volume 1")
    expect.eq(group[2].first_day, vol2.expected.days[1].date, "first day of volume 2")
    expect.eq(Store:activeLink(id2).hc_edition_id, 501, "volume 2 takes the edition of volume 1")
    -- The shared calendar day goes out once, so every screen counts it once: 11, not 12.
    expect.eq(Store:bookPending(id2).days, 11, "the book page")
    expect.eq(Store:pendingSummary().books[1].days, 11, "waiting to send")
    expect.eq(Store:pendingDays(), 11, "the menu")

    local result = App.sync(api)
    expect.eq(result.failed, 0, "no failures")
    local dates, by_date = expectedDays(vol1, vol2)
    expect.eq(#dates, 11, "11 calendar days")
    local events = api:progressEvents(101)
    expect.eq(#events, 11, "one progress event per calendar day")
    for i, date in ipairs(dates) do
      expect.eq(events[i].action_at, Fixtures.isoTime(by_date[date].last_at), date .. " action_at")
      expect.eq(events[i].pages, PageMapper.mapPct(by_date[date].pct, EDITION_PAGES), date .. " pages")
    end
    local reads = api:readsOf(101)
    expect.eq(#reads, 1, "one read")
    expect.eq(reads[1].started_at, vol1.expected.days[1].date, "started on the first day of volume 1")
    local last_date = vol2.expected.days[#vol2.expected.days].date
    expect.eq(reads[1].finished_at, last_date, "finished on the last day of volume 2")
    expect.eq(reads[1].progress_pages, EDITION_PAGES, "the whole book read")
    local insert = api:callsOf("insertUserBook")
    expect.eq(#insert, 1, "one shelf entry")
    expect.eq(insert[1].args[1].action_at, Fixtures.isoTime(vol2.expected.last_at), "Read dated the last day")
    expect.eq(App.sync(api).nothing, true, "a second sync sends nothing")
    expect.ok(Store:planItem(id1).state ~= "needs_confirm", "volumes are not flagged as duplicates")
  end)

  it("an unfinished last volume leaves the read open, never finished today", function()
    local vol1, vol2 = volumes()
    App.device({ vol1, vol2 })
    local api = Fake:new(Fixtures.catalog({ vol1 }))
    decideBoth(api, vol1, vol2, { status2 = STATUS.READING, join = true })
    App.sync(api)
    local reads = api:readsOf(101)
    expect.eq(#reads, 1, "one read")
    expect.eq(reads[1].finished_at, nil, "no finish date")
    expect.eq(api:userBookByBook(101).status_id, STATUS.READING, "the last volume's status")
    expect.eq(#api:progressEvents(101), 11, "days of both volumes")
  end)

  -- Device state from before groups: links 4 and 5 decided on one book, days pending without an edition, the read
  -- already fixed by hand on the account. The migration groups them; the shelf edition arrives; nothing is sent.
  it("existing decided links become a group by migration and send nothing over a fixed read", function()
    local vol1, vol2 = volumes()
    App.device({ vol1, vol2 })
    local api = Fake:new(Fixtures.catalog({ vol1 }))
    local id1, id2 = decideBoth(api, vol1, vol2, { status2 = STATUS.FINISHED, join = false, edition = false })
    expect.eq(Store:volumeGroup(id1), nil, "no group before the migration")
    expect.ok(#App.actions("pending", "day") >= 12, "per-volume days pending")
    Store.run("ALTER TABLE plan_item DROP COLUMN volume_of") -- the device was on schema 6, before this column
    Store:meta("schema_version", 6)
    Store:close()
    Store:open()
    expect.eq(#Store:volumeGroup(id1), 2, "the migration made a group")
    api:seedShelf(101, STATUS.FINISHED, 501, { started_at = vol1.expected.days[1].date,
      finished_at = vol2.expected.days[#vol2.expected.days].date, progress_pages = EDITION_PAGES, edition_id = 501 })

    local result = App.sync(api)
    expect.eq(#App.writes(api), 0, "zero writes")
    expect.eq(result.nothing, true, "nothing left to send")
    expect.eq(Store:activeLink(id2).edition_pages, EDITION_PAGES, "the shelf edition adopted")
    expect.eq(#App.actions("pending"), 0, "every pending action settled as already there")
  end)

  it("a title link without edition takes the edition Hardcover put on the shelf and sends its days", function()
    local book = Fixtures.book(3, { span = 10, final_pct = 0.5, isbn = false })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    local services = App.services(api)
    services.planner:build()
    local id = Store:bookByMd5(book.md5).id
    services.planner:decide(id, { status = STATUS.READING, started_at = book.expected.first_at,
      link = { hc_book_id = 103, method = "title", confirmed = true } })
    api:seedShelf(103, STATUS.READING, 503, { started_at = book.expected.days[1].date, edition_id = 503 })

    App.sync(api)
    expect.eq(Store:activeLink(id).edition_pages, 400, "edition pages from the shelf")
    expect.eq(#api:progressEvents(103), #book.expected.days, "days sent once the edition is known")
  end)
end)

describe("Status event dates", function()
  before_each(function()
    Env.reset()
  end)

  it("a DNF is dated with the last reading day, not the first", function()
    local book = Fixtures.book(4, { span = 20, final_pct = 0.4 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    local services = App.services(api)
    services.planner:build()
    local id = Store:bookByMd5(book.md5).id
    services.planner:decide(id, { status = STATUS.DNF, started_at = book.expected.first_at,
      link = { hc_book_id = 104, hc_edition_id = 504, edition_pages = 400, method = "isbn", confirmed = true } })
    App.sync(api)
    local insert = api:callsOf("insertUserBook")[1].args[1]
    expect.eq(insert.action_at, Fixtures.isoTime(book.expected.last_at), "DNF on the last reading day")
    expect.ok(Gen.localDate(book.expected.last_at) ~= Gen.localDate(book.expected.first_at), "days differ")
  end)
end)
