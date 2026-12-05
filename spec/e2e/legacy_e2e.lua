-- Scenarios 10-13: a user who already synced with the old plugin. Links come from hardcoversync_settings.lua
-- (books[path]), the shelf already holds the books. Synthetic data shaped like the real case.
local Env = require("spec/e2e/support/env")
local App = require("spec/e2e/support/app")
local Fake = require("spec/e2e/support/fake_hardcover")
local Fixtures = require("spec/e2e/support/fixtures")

local STATUS = require("hardcoveroffline/lib/constants/hardcover").STATUS
local PageMapper = require("hardcoveroffline/lib/page_mapper")
local Store = require("hardcoveroffline/lib/store")

local function legacyEntry(hc_book_id, title)
  return { book_id = hc_book_id, edition_id = hc_book_id + 400, pages = 400, title = title,
    edition_format = "E-Book" }
end

local function bookId(book)
  return Store:bookByMd5(book.md5).id
end

local function shownIds(wizard)
  local ids = {}
  for _, book in ipairs(wizard.shown) do
    ids[book.id] = true
  end
  return ids
end

-- The old autolink put vol. 2 on vol. 1's Hardcover book; the standalone book is linked correctly.
-- vol1_remote: the old plugin's state of vol. 1 on the shelf, "finished" (default) or "started" (50 pages).
local function sagaDevice(vol1_remote)
  local books = {
    Fixtures.book(1, { span = 30, title = "Saga Vol 1" }),
    Fixtures.book(2, { span = 30, title = "Saga Vol 2", final_pct = 0.4 }),
    Fixtures.book(3, { span = 30, title = "Standalone" }),
  }
  App.device(books)
  local legacy = {
    [App.bookPath(books[1])] = legacyEntry(101, "Saga Vol 1"),
    [App.bookPath(books[2])] = legacyEntry(101, "Saga Vol 1"),
    [App.bookPath(books[3])] = legacyEntry(103, "Standalone"),
  }
  local api = Fake:new(Fixtures.catalog(books))
  local days = books[1].expected.days
  if vol1_remote == "started" then
    api:seedShelf(101, STATUS.READING, 501, { started_at = days[1].date, progress_pages = 50, edition_id = 501 })
  else
    api:seedShelf(101, STATUS.FINISHED, 501, { started_at = days[1].date, finished_at = days[#days].date,
      progress_pages = 400, edition_id = 501 })
  end
  return books, api, legacy
end

describe("10. Legacy migration with two files on one Hardcover book", function()
  before_each(function()
    Env.reset()
  end)

  it("migrates the links once; a second start does not duplicate them", function()
    local _, _, legacy = sagaDevice()
    App.legacyStart(legacy)
    local links = App.query([[SELECT link.hc_book_id, link.method, link.confirmed FROM link
      JOIN book ON book.id = link.book_id ORDER BY book.md5]])
    expect.eq(#links, 3, "three links")
    for _, link in ipairs(links) do
      expect.eq(link.method, "legacy", "method legacy")
    end
    expect.eq(links[2].hc_book_id, 101, "vol. 2 carries vol. 1's book as the old plugin had it")

    App.legacyStart()
    expect.eq(#App.query("SELECT id FROM link"), 3, "second start: still three links")
  end)

  it("the duplicate pair ends up needs_confirm after planning and matching (ARCHITECTURE §7)", function()
    local books, api, legacy = sagaDevice()
    App.legacyStart(legacy)
    App.wizard(api, function() return false end)
    expect.eq(Store:planItem(bookId(books[1])).state, "needs_confirm", "vol. 1 needs confirmation")
    expect.eq(Store:planItem(bookId(books[2])).state, "needs_confirm", "vol. 2 needs confirmation")
    expect.eq(Store:planItem(bookId(books[3])).state ~= "needs_confirm", true, "standalone untouched")
  end)

  it("nothing is sent for the pair by a sync offered on Wi-Fi before the wizard", function()
    local books, api, legacy = sagaDevice("started")
    App.legacyStart(legacy)
    -- offerSync: Wi-Fi comes up, pendingCount() > 0, the confirm box, "Send"
    App.sync(api)
    local sent = App.query("SELECT count(*) AS n FROM action WHERE state = 'sent' AND book_id = " .. bookId(books[2]))
    expect.eq(sent[1].n, 0, "vol. 2 actions sent to vol. 1's Hardcover book")
  end)

  -- Before the fix a sync before the wizard sent it without a status action, and sendShelf fell back to Reading.
  it("a finished legacy book waits for its card, then lands on the shelf as Read", function()
    local _, api, legacy = sagaDevice("started")
    App.legacyStart(legacy)
    App.sync(api)
    expect.eq(api:userBookByBook(103), nil, "nothing sent before the user decided")
    App.wizard(api, Fixtures.confirmAll)
    App.sync(api)
    local user_book = api:userBookByBook(103)
    expect.ok(user_book, "standalone sent")
    expect.ok(api:readsOf(103)[1].finished_at ~= nil, "its read is finished")
    expect.eq(user_book.status_id, STATUS.FINISHED, "status of a book read to 100%")
  end)

  it("pressing Next on vol. 2's card without «This is it» does not touch vol. 1 on the shelf", function()
    local _, api, legacy = sagaDevice("finished")
    App.legacyStart(legacy)
    App.wizard(api, function() end)
    App.sync(api)
    expect.eq(api:userBookByBook(101).status_id, STATUS.FINISHED, "vol. 1 status on Hardcover")
    expect.eq(#App.writesFor(api, 101), 0, "writes to vol. 1's Hardcover book")
  end)
end)

describe("11. On the shelf as Read, progress equal to local", function()
  before_each(function()
    Env.reset()
  end)

  -- A legacy link always gets its card once: the old plugin's link may point at the wrong book.
  it("shows the legacy card once; accepting it sends nothing, zero write calls", function()
    local book = Fixtures.book(3, { span = 30 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    local days = book.expected.days
    api:seedShelf(103, STATUS.FINISHED, 503, { started_at = days[1].date, finished_at = days[#days].date,
      progress_pages = 400, edition_id = 503 })
    App.legacyStart({ [App.bookPath(book)] = legacyEntry(103, book.title) })

    local wizard = App.wizard(api, Fixtures.confirmAll)
    expect.ok(shownIds(wizard)[bookId(book)], "legacy card shown")
    expect.eq(#App.wizard(api, Fixtures.confirmAll).shown, 0, "not shown again")
    local _, plan = App.sync(api)
    expect.eq(plan.actions, 0, "nothing planned")
    expect.eq(#App.writes(api), 0, "zero write calls")
  end)
end)

describe("12. On the shelf as Reading, remote progress ahead", function()
  before_each(function()
    Env.reset()
  end)

  local function setup()
    local book = Fixtures.book(2, { span = 30, final_pct = 0.6 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    -- started before KOReader statistics existed; the website shows 150 of 400 pages
    local remote_started = os.date("%Y-%m-%d", book.expected.first_at - 20 * 86400)
    local user_book = api:seedShelf(102, STATUS.READING, 502,
      { started_at = remote_started, progress_pages = 150, edition_id = 502 })
    App.legacyStart({ [App.bookPath(book)] = legacyEntry(102, book.title) })
    return book, api, user_book, remote_started
  end

  it("skips local days behind the server, sends the rest on the existing read, never a second read", function()
    local book, api, user_book = setup()
    local wizard = App.wizard(api, Fixtures.confirmAll)
    expect.ok(shownIds(wizard)[bookId(book)], "legacy card shown although the status matches")
    App.sync(api)

    local reads = api:readsOf(102)
    expect.eq(#reads, 1, "one read")
    expect.eq(#api:callsOf("insertRead"), 0, "no read inserted")
    expect.eq(#api:callsOf("insertUserBook"), 0, "no shelf insert")
    for _, call in ipairs(api:callsOf("updateRead")) do
      expect.eq(call.args[1], reads[1].id, "updates go to the existing read")
      expect.ok((call.args[2].progress_pages or 151) > 150, "no update behind the server")
    end
    expect.eq(reads[1].progress_pages, PageMapper.mapPct(book.expected.max_pct, 400), "server at local max")
    expect.ok(#App.actions("skipped", "day") > 0, "stale days skipped")
    expect.eq(api.user_books[user_book.id].status_id, STATUS.READING, "status kept")
  end)

  it("keeps the earlier started_at of the remote read (statistics began later)", function()
    local _, api, _, remote_started = setup()
    App.wizard(api, Fixtures.confirmAll)
    App.sync(api)
    expect.eq(api:readsOf(102)[1].started_at, remote_started, "started_at moved to the first statistics day")
  end)
end)

describe("13. On the shelf as Want to read, local 98%", function()
  before_each(function()
    Env.reset()
  end)

  it("suggests Read; after confirmation updates the existing user_book and dates the read", function()
    local book = Fixtures.book(5, { span = 30, final_pct = 0.98 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    local user_book = api:seedShelf(105, STATUS.TO_READ, 505)
    App.legacyStart({ [App.bookPath(book)] = legacyEntry(105, book.title) })

    local wizard = App.wizard(api, Fixtures.confirmAll)
    expect.ok(shownIds(wizard)[bookId(book)], "shown in the wizard")
    expect.eq(tonumber(Store:planItem(bookId(book)).suggest_status), STATUS.FINISHED, "suggestion Read")
    App.sync(api)

    expect.eq(#api:callsOf("insertUserBook"), 0, "no shelf insert")
    local updates = api:callsOf("updateUserBook")
    expect.eq(#updates, 1, "one user_book update")
    expect.eq(updates[1].args[1], user_book.id, "the existing user_book")
    expect.eq(api.user_books[user_book.id].status_id, STATUS.FINISHED, "now Read")
    local reads = api:readsOf(105)
    local days = book.expected.days
    expect.eq(#reads, 1, "one read")
    expect.eq(reads[1].started_at, days[1].date, "real started_at")
    expect.eq(reads[1].finished_at, days[#days].date, "real finished_at")
    expect.eq(#api:progressEvents(105), #days, "one event per reading day")
  end)
end)
