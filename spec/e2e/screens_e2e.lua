-- The screens over the pending view: the menu, the book page, the wizard summary and the reminder on book close.
-- Widgets are inert (support/ui.lua): what a screen was given is checked, not its drawing.
local Env = require("spec/e2e/support/env")
local App = require("spec/e2e/support/app")
local Fake = require("spec/e2e/support/fake_hardcover")
local Fixtures = require("spec/e2e/support/fixtures")
local Gen = require("spec/e2e/support/stats_gen")
local Ui = require("spec/e2e/support/ui")

local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")
local Reminder = require("hardcoveroffline/lib/reminder")
local Store = require("hardcoveroffline/lib/store")
local Token = require("hardcoveroffline/lib/token")
local UIManager = require("ui/uimanager")

local DAY = 24 * 3600

-- HardcoverSettings as the menu and the book page use it; Token reads the same values.
local function settingsWith(values)
  local settings = {
    readSetting = function(_, key) return values[key] end,
    updateSetting = function(_, key, value) values[key] = value end,
    store = function() return Store end,
    ensureBook = function(_, file) return Store:bookByMd5(file:match("([^/]+)%.epub$")).id end,
    menuConfirm = function() return false end,
  }
  Token.settings = settings
  return settings
end

local function texts(items)
  local result = {}
  for _, item in ipairs(items) do
    table.insert(result, item.text)
  end
  return result
end

-- One book decided in the wizard (Read, daily progress), nothing sent yet.
local function decidedBook()
  local book = Fixtures.book(1)
  App.device({ book })
  App.wizard(Fake:new(Fixtures.catalog({ book })), Fixtures.confirmAll)
  return book, Store:bookByMd5(book.md5).id
end

local function readerUi(book)
  return { document = { file = App.bookPath(book), getPageCount = function() return 100 end },
    doc_props = { display_title = book.title }, getCurrentPage = function() return 41 end,
    doc_settings = { readSetting = function() return book.md5 end } }
end

describe("Menu", function()
  before_each(function()
    Env.reset()
  end)

  it("orders sync, needs attention, current book, wizard, settings; «More» and «Waiting to send» are gone", function()
    local book, other = Fixtures.book(1), Fixtures.book(2)
    App.device({ book, other })
    App.wizard(Fake:new(Fixtures.catalog({ book })), Fixtures.confirmAll)
    Store:savePlanItem({ book_id = Store:bookByMd5(other.md5).id, state = "unlinked" })
    local menu = Ui.load().menu:new { settings = settingsWith({ token = "t" }), plugin = {}, ui = readerUi(book) }
    local items = menu:items()
    -- The value sits in the label: KOReader's TouchMenu draws no right-hand column.
    expect.same(texts(items), { "First sync · 2 books", "Needs attention (1)", "Current book: Synthetic Book 1", "Wizard", "Settings" })
  end)

  it("signed out offers signing in and hides waiting to send; outside a book there is no current book", function()
    App.device({ Fixtures.book(1) })
    local items = Ui.load().menu:new { settings = settingsWith({}), plugin = {}, ui = {} }:items()
    expect.same(texts(items), { "Sign in to Hardcover", "Wizard", "Settings" })
  end)

  -- Device find 09.12: «Sync now» turned Wi-Fi on to say nothing waits, and «Waiting to send» opened an empty screen.
  it("with everything sent says so and answers without Wi-Fi; a new book read since counts", function()
    local book = Fixtures.book(1)
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    App.wizard(api, Fixtures.confirmAll)
    App.sync(api)
    local started, sync_opts = false, nil
    local menu = Ui.load().menu:new { settings = settingsWith({ token = "t" }),
      plugin = { startSync = function(_, opts) started, sync_opts = true, opts end }, ui = {} }
    local items = menu:items()
    expect.eq(#items, 3, "no waiting row at 0")
    expect.ok(items[1].text:find("^Sync now · all sent "), items[1].text)
    items[1].callback()
    expect.eq(started, false, "no sync, no Wi-Fi")

    -- The wizard has not seen the book yet: no plan item, as for a book first opened after the sync.
    Store.run("DELETE FROM plan_item WHERE book_id = ?", Store:bookByMd5(book.md5).id)
    items = menu:items()
    expect.eq(items[1].text, "Sync now · 1 new book", "read in KOReader, not yet in the wizard")
    local book_id = Store:bookByMd5(book.md5).id
    Store:upsertAction({ book_id = book_id, link_id = Store:activeLink(book_id).id, type = "rating", key = "rating",
      payload = { rating = 4 }, occurred_at = os.time(), source = "user" })
    items = menu:items()
    expect.eq(items[1].text, "Sync now · 1 book · 1 new book", "a rating has no reading day: the book counts")
    expect.eq(#items, 3, "one sync row, no waiting row")
    items[1].callback()
    expect.eq(started, false, "something waits: the tap shows it first")
    local pending = Ui.shown[#Ui.shown]
    expect.eq(pending.title, "Waiting to send")
    pending.buttons[1][2].callback()
    expect.same(sync_opts, { agreed = true }, "its Sync now is the agreement: no second confirm box")
    started = false
    Store.run("DELETE FROM action WHERE type = 'rating'")
    menu:items()[1].callback()
    expect.eq(started, true, "only a new book: the sync opens the wizard for it")
  end)
end)

describe("Wizard summary", function()
  before_each(function()
    Env.reset()
  end)

  it("counts the reading days the store says the next sync sends, not only cards opened in this session", function()
    local _, book_id = decidedBook()
    local wizard = Ui.load().wizard:new { store = Store }
    wizard.books = { Store:book(book_id) }
    local days = Store:bookPending(book_id).days
    expect.ok(days > 1, "days wait")
    local rows = wizard:summaryRows()
    expect.eq(rows[1].sub:match("(%d+) reading days"), tostring(days))
    expect.eq(Store:pendingDays(), days, "one book: the headline counts the same")
  end)
end)

describe("Book history", function()
  it("names a read by its dates and says what each state means", function()
    local BookPage = Ui.load().book_page
    local year = os.date("%Y")
    local list
    package.loaded["hardcoveroffline/lib/ui/page"].list = function(o) list = o end
    BookPage.showHistory({ actions = {
      { type = "read", state = "pending", payload = { started_at = year .. "-01-10" } },
      { type = "read", state = "sent", payload = { started_at = year .. "-01-10", finished_at = year .. "-02-03" } },
      { type = "day", state = "skipped", last_error = "flat", payload = { pct = 0.4 }, occurred_at = os.time() },
      { type = "status", state = "skipped", payload = { status_id = HARDCOVER.STATUS.READING } },
      { type = "rating", state = "superseded", payload = { rating = 4 } },
      { type = "rating", state = "failed", payload = { rating = 5 } },
    } })
    local texts, states = {}, {}
    for i, item in ipairs(list.items) do
      texts[i], states[i] = item.text, item.mandatory
    end
    expect.eq(texts[1], "Started reading · Jan 10", "a start date only")
    expect.eq(texts[2], "Finished · Feb 3", "the finish wins over the start")
    expect.same(states, { "waiting to send", "sent", "goes with a new page", "synced", "moved to another book",
      "error, will retry on sync" })
  end)
end)

describe("Book page", function()
  before_each(function()
    Env.reset()
  end)

  it("shows the journal's status, edition pages and what waits; builds the page; a status saves via the journal",
    function()
      local book, book_id = decidedBook()
      local ui = readerUi(book)
      local settings = settingsWith({ token = "t" })
      local BookPage = Ui.load().book_page -- loads hardcover.lua with the widget stubs
      local page = setmetatable({ store = Store, book_id = book_id, ui = ui, settings = settings, timing = {},
        hardcover = require("hardcoveroffline/lib/hardcover"):new { settings = settings, ui = ui } },
        { __index = BookPage })
      local ms = Env.timed(function() page:load() end)
      expect.eq(page.status, HARDCOVER.STATUS.FINISHED, "the wizard's decision")
      local pct, sent_pct, caption = page:progress()
      expect.eq(pct, 0.41)
      expect.eq(caption, "page 164 of 400", "the open page mapped onto the edition")
      expect.eq(sent_pct, nil, "no tick: nothing sent yet")
      expect.same(page:footerLines(), { Store:bookPending(book_id).days .. " reading days of this book are not sent yet." },
        "no last sent line before a sync")
      note(string.format("book page data (store, statistics, pending view): %.1f ms here", ms))
      page.title = nil
      page:init()
      expect.eq(page.title, "Current book", "the page builds")
      local logged = App.journal("book_page")
      for _, field in ipairs({ "book_id", "ms", "data_ms", "stats_ms", "pending_ms", "build_ms", "cover_ms" }) do
        expect.ok(tonumber(logged[field]), "book_page logs " .. field)
      end
      expect.eq(page.buttons[1][2].primary, true, "Sync now is the main button")

      page.hardcover:recordStatus(ui.document.file, HARDCOVER.STATUS.DNF, "user")
      page:load()
      expect.eq(page.status, HARDCOVER.STATUS.DNF, "the newest status action wins over the plan item")
    end)
  it("reads the status of the active link, not a newer one left on a replaced link", function()
    local book, book_id = decidedBook()
    local ui, settings = readerUi(book), settingsWith({ token = "t" })
    local BookPage = Ui.load().book_page
    local hardcover = require("hardcoveroffline/lib/hardcover"):new { settings = settings, ui = ui }
    local page = setmetatable({ store = Store, book_id = book_id, ui = ui, settings = settings, timing = {},
      hardcover = hardcover }, { __index = BookPage })
    hardcover:recordStatus(ui.document.file, HARDCOVER.STATUS.DNF, "user")
    local link_id = Store:setLink(book_id, { hc_book_id = 101, hc_edition_id = 501, edition_pages = 400,
      method = "manual", confirmed = true })
    -- The wizard dates a Read status with the finish date, earlier than the tap that left DNF on the old link.
    Store:upsertAction({ book_id = book_id, link_id = link_id, type = "status", key = "status:1",
      payload = { status_id = HARDCOVER.STATUS.FINISHED }, occurred_at = os.time() - 10 * DAY, source = "user" })
    page:load()
    expect.eq(page.status, HARDCOVER.STATUS.FINISHED, "the status the next sync sends")
  end)
end)

describe("Opening the book page or waiting to send", function()
  before_each(function()
    Env.reset()
  end)

  it("writes nothing for a book the store already has as it is", function()
    local book, book_id = decidedBook()
    local props = { title = book.title, authors = book.authors, identifiers = "isbn:" .. book.isbn }
    local ui = { document = { file = App.bookPath(book) }, doc_settings = { readSetting = function(_, key)
      return ({ partial_md5_checksum = book.md5, doc_props = props })[key]
    end } }
    local settings = require("hardcoveroffline/lib/hardcover_settings"):new(Env.dir .. "/settings.lua", ui)
    expect.eq(settings:ensureBook(ui.document.file), book_id, "first open")
    local changes = App.changes()
    local cost = Env.timed(function() expect.eq(settings:ensureBook(ui.document.file), book_id) end)
    expect.eq(App.changes() - changes, 0, "no write on the next open")
    props.title = "Renamed"
    settings:ensureBook(ui.document.file)
    expect.eq(Store:book(book_id).title, "Renamed", "a changed title is written")
    note(string.format("the open book's id on the book page and waiting to send: %.2f ms here, no commit", cost))
  end)
end)

-- A fake cover cache: counts lookups, hands out buffers that count their own frees.
local function coverCache(has_cover)
  local cache = { lookups = 0, buffers = {} }
  local function buffer(w, h)
    local bb = { frees = 0, getWidth = function() return w end, getHeight = function() return h end }
    bb.free = function() bb.frees = bb.frees + 1 end
    table.insert(cache.buffers, bb)
    return bb
  end
  cache.getBookInfo = function()
    cache.lookups = cache.lookups + 1
    return has_cover and { cover_bb = buffer(500, 900) } or {}
  end
  package.loaded["ui/renderimage"].scaleBlitBuffer = function(_, bb, w, h, free_orig)
    if free_orig then
      bb:free()
    end
    return buffer(w, h)
  end
  return cache
end

describe("Book page cover", function()
  before_each(function()
    Env.reset()
  end)

  local function openTwice(has_cover)
    local book, book_id = decidedBook()
    local ui, settings = readerUi(book), settingsWith({ token = "t" })
    local BookPage = Ui.load().book_page
    BookPage.freeCover() -- another test's book left its cover behind
    local cache = coverCache(has_cover)
    package.loaded["bookinfomanager"] = cache
    local pages = {}
    for i = 1, 2 do
      pages[i] = setmetatable({ store = Store, book_id = book_id, ui = ui, settings = settings, plugin = {},
        hardcover = {} }, { __index = BookPage })
      pages[i]:init()
    end
    package.loaded["bookinfomanager"] = nil
    local app = Ui.app(App.services())
    app.settings, app.ui = settings, ui
    return pages, cache, app
  end

  it("is looked up, decoded and scaled once per open book; the cache frees it once, on close", function()
    local pages, cache, app = openTwice(true)
    expect.eq(cache.lookups, 1, "one lookup for two opens")
    local original, scaled = cache.buffers[1], cache.buffers[2]
    expect.eq(#cache.buffers, 2, "one decode, one scale")
    expect.eq(original.frees, 1, "the decoded cover is freed after scaling")
    local image = pages[2].body[1][1]
    expect.eq(image.image, scaled, "the second open shows the kept cover")
    expect.eq(image.image_disposable, false, "the widget does not free what the cache owns")
    expect.same({ scaled:getWidth(), scaled:getHeight() }, { 166, 300 }, "fit into the cover box, ratio kept")
    expect.eq(App.journal("book_page").cover, "true")
    app:onCloseDocument()
    require("hardcoveroffline/lib/ui/book_page").freeCover() -- onCloseWidget of the plugin, after the close
    expect.eq(scaled.frees, 1, "freed exactly once")
    expect.eq(original.frees, 1)
  end)

  it("remembers that the book has no cover", function()
    local pages, cache = openTwice(false)
    expect.eq(cache.lookups, 1, "no second lookup")
    expect.eq(rawget(pages[2], "has_cover"), nil, "the title frame")
    require("hardcoveroffline/lib/ui/book_page").freeCover()
  end)
end)

-- The book page reads past days from the journal and only the rest from statistics: the figures must not move.
describe("Book page figures", function()
  local KoreaderSource = require("hardcoveroffline/lib/sources/koreader")
  local StatisticsDb = require("hardcoveroffline/lib/sources/statistics_db")

  before_each(function()
    Env.reset()
  end)

  -- What the page showed before: every page row of the book folded into days.
  local function fullRead(md5)
    local days = KoreaderSource.aggregateDays(StatisticsDb:pageRows(md5))
    local seconds = 0
    for _, day in ipairs(days) do
      seconds = seconds + day.seconds
    end
    return { days = #days, seconds = seconds, pct = days[#days].pct, first = days[1].date, last = days[#days].date,
      first_last_at = days[1].last_at, last_at = days[#days].last_at }
  end

  local function figures(md5)
    local stats = KoreaderSource.readingStats(md5)
    return { days = stats.days, seconds = stats.seconds, pct = stats.pct, first = stats.first.date,
      last = stats.last.date, first_last_at = stats.first.last_at, last_at = stats.last.last_at }
  end

  local function expectSame(books, when)
    for _, book in ipairs(books) do
      expect.same(figures(book.md5), fullRead(book.md5), when .. ", " .. book.title)
    end
  end

  it("equal a full read of statistics: unlinked, linked, read further today, an fb2 book, a volume group",
    function()
      local fb2 = Fixtures.book(3, { span = 40, fb2_change_at = 12, back_and_forth = true })
      local vol1 = Fixtures.book(4, { span = 6, end_days_ago = 6, pages = 1710, gap = 1000 })
      local vol2 = Fixtures.book(5, { span = 6, end_days_ago = 1, pages = 1622, gap = 1000 })
      local books = { Fixtures.book(1), Fixtures.book(2, { gap = 2, final_pct = 0.6 }), fb2, vol1, vol2 }
      App.device(books)
      KoreaderSource:scanBooks()
      expectSame(books, "unlinked")
      App.wizard(Fake:new(Fixtures.catalog(books)), Fixtures.confirmAll)
      local id4, id5 = Store:bookByMd5(vol1.md5).id, Store:bookByMd5(vol2.md5).id
      Store:joinVolumeGroup(id5, id4)
      expect.ok(Store:volumeGroup(id5), "a volume group")
      expect.ok(Store:activeLink(id5).derived_day, "days recorded")
      expectSame(books, "linked")
      local now = os.time()
      for _, book in ipairs(books) do
        local last = book.rows[#book.rows]
        Gen.append(Env.dir, book.md5, { { page = last.page + 3, start_time = now - 600, duration = 70,
          total_pages = last.total_pages + 15 } })
      end
      expectSame(books, "read further today")
      KoreaderSource:deriveDays(fb2.md5)
      expectSame(books, "after one more close")
    end)
end)

describe("Reminder on book close", function()
  before_each(function()
    Env.reset()
  end)

  it("warns once a day about the sign-in expiry; the finished book is left to the offer", function()
    local book, book_id = decidedBook()
    local values = { oauth = { access = "a", refresh = "r", refresh_issued_at = os.time() - 151 * DAY } }
    local since = Store:pendingSince()
    expect.eq(since.records, Store:pendingCount())
    expect.eq(since.finished, true, "the decided Read status waits")
    local app = Ui.app(App.services())
    app.settings, app.ui = settingsWith(values), readerUi(book)
    local shown
    UIManager.nextTick = function(_, fn) shown = fn end
    app:onCloseDocument()
    UIManager.nextTick = function() end
    expect.ok(shown, "a reminder is due")
    shown()
    local text = Ui.lastWith("text").text
    expect.ok(text:find("^Hardcover sign%-in ends"), text)
    expect.eq(values.finish_waiting, true, "the next screen offers to send the finished book")
    expect.eq(Reminder.due(Store, Token), nil, "once a day")
    expect.ok(Store:bookPending(book_id).records > 0)
  end)

  it("costs little on 46 books waiting: the check and the pending view stay below their budgets", function()
    local books = {}
    for n = 1, 46 do
      books[n] = Fixtures.book(n, { span = 60, final_pct = n % 3 == 0 and 0.5 or 1 })
    end
    App.device(books)
    App.wizard(Fake:new(Fixtures.catalog(books), { record_args = false }), Fixtures.confirmAll)
    settingsWith({ token = "t" })
    local cold = Env.timed(function() Store:pendingSince() end)
    local check = Env.timed(function() Reminder.due(Store, Token) end)
    local summary = Env.timed(function() Store:pendingSummary() end)
    local book = Env.timed(function() Store:bookPending(Store:bookByMd5(books[1].md5).id) end)
    note(string.format("reminder check on 46 books, %d records: first %.1f ms, then %.1f ms here "
      .. "(pendingSummary %.1f ms, bookPending of one book %.1f ms)", Store:pendingCount(), cold, check, summary, book))
    expect.le(check, 20, "reminder check ms")
    expect.le(summary, 30, "pendingSummary ms: 300 ms on the device, the screen budget")
  end)
end)

-- Device find 08.12: the reader sleeps with the book open and the book is rarely closed. Days read since the last
-- close reached the journal only at the next sync, and the reminder, tied to the close, never came.
describe("Sleep with the book open", function()
  before_each(function()
    Env.reset()
  end)

  it("records the days on sleep and offers the finished book on wake", function()
    local book = decidedBook()
    local function dayCount()
      return Store.queryRow("SELECT count(*) AS n FROM action WHERE type = 'day'").n
    end
    local before = dayCount()
    Gen.append(Env.dir, book.md5, { { page = 99, start_time = Gen.midnight(0) + 3600, duration = 600,
      total_pages = 100 } })
    local app = Ui.app(App.services())
    app.settings, app.ui = settingsWith({ oauth = { access = "a", refresh = "r" } }), readerUi(book)
    app.engine, app.sync_offered = false, false -- no sync ran in this session

    app:onSuspend()

    expect.eq(dayCount(), before + 1, "today's reading is in the journal without closing the book")
    Env.connected = false
    app:onResume()
    local box = Ui.lastWith("ok_callback")
    expect.eq(box and box.text, "You finished a book. Send it to Hardcover?\n\nWi-Fi turns on only for the sync.")
  end)
end)

describe("Wi-Fi turned on for a sync", function()
  before_each(function()
    Env.reset()
  end)

  it("is turned off when the sync is over and the result says so; Wi-Fi the user turned on stays", function()
    local AutoWifi = require("hardcoveroffline/lib/auto_wifi")
    local SyncProgress = require("hardcoveroffline/lib/ui/sync_progress")
    _G.G_reader_settings = { isTrue = function() return false end }
    Env.connected = false
    AutoWifi.whenConnected(function() end)
    expect.eq(Env.connected, true, "connected for the sync")
    SyncProgress.onDone({ store = Store, switchTo = function(_, page) Ui.page = page end },
      { sent = 1, skipped = 0, failed = 0, flat = 0, errors = {} })
    expect.eq(Env.connected, false, "turned off after it")
    expect.eq(AutoWifi.release(), false, "only once")

    AutoWifi.whenConnected(function() end)
    Env.connected = true
    AutoWifi.turned_on = false
    AutoWifi.whenConnected(function() end)
    expect.eq(AutoWifi.release(), false, "Wi-Fi that was on stays on")
    expect.eq(Env.connected, true)
    _G.G_reader_settings = nil
  end)
end)

describe("Wi-Fi goes off with the screen it was turned on for", function()
  local AutoWifi

  before_each(function()
    Env.reset()
    Ui.load()
    AutoWifi = require("hardcoveroffline/lib/auto_wifi")
    _G.G_reader_settings = { isTrue = function() return false end }
    Env.connected = false
    AutoWifi.turned_on = false
  end)

  it("Needs attention closed", function()
    decidedBook()
    Env.connected = false
    local pages = package.loaded["hardcoveroffline/lib/ui/page"]
    local list
    local saved = rawget(pages, "list")
    pages.list = function(o) list = o return o end
    Ui.app(App.services()):openAttention()
    pages.list = saved
    expect.eq(Env.connected, true)
    list.close_callback()
    expect.eq(Env.connected, false)
    _G.G_reader_settings = nil
  end)

  it("the Wi-Fi test, which sends nothing", function()
    local Api = require("hardcoveroffline/lib/hardcover_api")
    local saved, asked = rawget(Api, "me"), 0
    Api.me = function() asked = asked + 1 return { id = 1 } end
    local plugin = {}
    local menu = require("hardcoveroffline/lib/ui/hardcover_menu"):new({ plugin = plugin })
    menu:testWifi()
    Api.me = saved
    expect.eq(asked, 1)
    expect.eq(plugin.sync_offered, true)
    expect.eq(Env.connected, false)
    _G.G_reader_settings = nil
  end)

  it("the wizard with no new books", function()
    local book = decidedBook()
    App.sync(Fake:new(Fixtures.catalog({ book })))
    local services = App.services(Fake:new(Fixtures.catalog({ book })))
    services.store = setmetatable({ reviewItems = function() return {} end }, { __index = Store })
    Env.connected = false
    Ui.app(services):openWizard()
    expect.eq(Env.connected, false)
    _G.G_reader_settings = nil
  end)

  it("the open book's card", function()
    local book = decidedBook()
    local BookCard = package.loaded["hardcoveroffline/lib/ui/book_card"]
    local saved, on_closed = rawget(BookCard, "open"), nil
    BookCard.open = function(_, _, _, closed) on_closed = closed end
    local app = Ui.app(App.services())
    app.ui, app.settings = readerUi(book), settingsWith({})
    app.settings.ensureBook = function() return Store:bookByMd5(book.md5).id end
    Env.connected = false
    app:openBookCard()
    BookCard.open = saved
    expect.eq(Env.connected, true)
    on_closed()
    expect.eq(Env.connected, false)
    _G.G_reader_settings = nil
  end)

  it("signing in: cancelled, asleep, failed, the token dialog cancelled", function()
    local OAuth = require("hardcoveroffline/lib/oauth")
    local start_device, poll = OAuth.startDevice, OAuth.poll
    local SignIn = Ui.load().sign_in
    OAuth.startDevice = function() return { interval = 5, user_code = "A", verification_uri_complete = "u" } end
    local function signIn()
      Env.connected, Ui.shown = false, {}
      SignIn.show()
      expect.eq(Env.connected, true, "connected to sign in")
      return Ui.lastWith("buttons")
    end
    local function expectOff(how)
      expect.eq(Env.connected, false, how)
      Env.clock.queue = {}
    end
    signIn().buttons[1][1].callback()
    expectOff("Cancel")
    signIn().onSuspend()
    expectOff("sleep")
    signIn().buttons[1][2].callback()
    expect.eq(Env.connected, true, "the token is still to be checked")
    Ui.lastWith("description").buttons[1][1].callback()
    expectOff("the token dialog")
    OAuth.poll = function() return nil, "denied" end
    signIn()
    Env.drain()
    expectOff("declined")
    OAuth.startDevice, Env.connected = function() end, false
    SignIn.show()
    expectOff("no answer")
    OAuth.startDevice, OAuth.poll = start_device, poll
    _G.G_reader_settings = nil
  end)

  it("a send after the connection was lost over the cards connects again", function()
    local book = decidedBook()
    Env.connected = false
    require("hardcoveroffline/lib/ui/sync_progress"):new(App.services(Fake:new(Fixtures.catalog({ book })))):confirmAndRun()
    expect.eq(Env.connected, true)
    expect.ok(Ui.lastWith("ok_callback"), "the confirm box, not an error")
    expect.eq(Ui.shown[1].text, "Preparing to send…", "a message while the plan is built")
    AutoWifi.release()
    _G.G_reader_settings = nil
  end)
end)

describe("«Yes, this book» on a match by title", function()
  before_each(function()
    Env.reset()
  end)

  local function cardOf(book, on_next)
    local CardDraft = require("hardcoveroffline/lib/ui/card_draft")
    local local_book = Store:bookByMd5(book.md5)
    return { store = Store, book = local_book, draft = CardDraft.load(Store, local_book),
      rebuild = function() end, next = on_next }
  end

  it("goes straight on, and a wizard closed after it opens with the book confirmed", function()
    local book = Fixtures.book(1)
    App.device({ book })
    require("hardcoveroffline/lib/sources/koreader"):scanBooks()
    local id = Store:bookByMd5(book.md5).id
    Store:savePlanItem({ book_id = id, state = "unlinked", suggest_status = HARDCOVER.STATUS.READING, candidates = {
      { hc_book_id = 100, title = "Another", method = "title" },
      { hc_book_id = 101, title = book.title, method = "title" } } })
    local moved = 0
    local card = cardOf(book, function() moved = moved + 1 end)
    expect.eq(card.draft.link.confirmed, false, "a title match asks")
    local shown_id = card.draft.link.hc_book_id

    Ui.load().match_pickers.confirm(card)

    expect.eq(moved, 1, "one tap, the next card")
    local reopened = cardOf(book).draft
    expect.eq(reopened.link.hc_book_id, shown_id)
    expect.eq(reopened.link.confirmed, true)
    expect.eq(#reopened.item.candidates, 2, "the other candidate stays in the chooser")
  end)

  it("another book on the same Hardcover book: «No» stays on the card, «Yes» joins the volumes", function()
    local vol1, vol2 = Fixtures.book(1), Fixtures.book(2)
    App.device({ vol1, vol2 })
    App.wizard(Fake:new(Fixtures.catalog({ vol1 })), Fixtures.confirmAll)
    local id1, id2 = Store:bookByMd5(vol1.md5).id, Store:bookByMd5(vol2.md5).id
    Store:savePlanItem({ book_id = id2, state = "matched", suggest_status = HARDCOVER.STATUS.READING, candidates = {
      { hc_book_id = Store:activeLink(id1).hc_book_id, title = vol1.title, method = "title" } } })
    local moved = 0
    local card = cardOf(vol2, function() moved = moved + 1 end)
    Ui.load().match_pickers.confirm(card)
    expect.eq(cardOf(vol2).draft.link.confirmed, false, "nothing is saved before the answer")
    local box = Ui.lastWith("ok_callback")
    box.cancel_callback()
    expect.eq(moved, 0, "a wrong match can still be changed")
    box.ok_callback()
    expect.eq(moved, 1)
    expect.eq(card.draft.volume_of, id1)
  end)
end)

describe("Reading days in the counts", function()
  before_each(function()
    Env.reset()
  end)

  it("a day read in two books counts once", function()
    local books = { Fixtures.book(1), Fixtures.book(2) }
    App.device(books)
    App.wizard(Fake:new(Fixtures.catalog(books)), Fixtures.confirmAll)
    local by_book = 0
    for _, book in ipairs(Store:pendingSummary().books) do
      by_book = by_book + book.days
    end
    local dates = App.query("SELECT count(DISTINCT substr(key, 7)) AS n FROM action WHERE type = 'day' "
      .. "AND state = 'pending'")[1].n
    expect.ok(by_book > dates, "the synthetic books share dates: " .. by_book .. " by book, " .. dates .. " dates")
    expect.eq(Store:pendingDays(), dates)
    expect.eq(Store:pendingSummary().days, dates, "the pending view counts the same")
  end)
end)

describe("Offer to send when Wi-Fi is on", function()
  before_each(function()
    Env.reset()
  end)

  -- The stub widget base answers any field with a function: a fresh instance has no offer yet.
  local function start(values, ui)
    local app = Ui.app(App.services())
    app.settings, app.ui, app.sync_offered = settingsWith(values), ui or {}, false
    Ui.shown = {}
    return app
  end

  local function offered(values)
    start(values):offerSync()
    return Ui.lastWith("ok_callback")
  end

  it("«Not now» keeps the offer and the close reminder quiet for a week, on every book opened", function()
    decidedBook()
    Env.connected = true
    local box = offered({ token = "t" })
    expect.ok(box, "something waits: the offer comes")
    expect.eq(box.cancel_text, "Not now")
    expect.eq(box.text, "You finished a book. Send it to Hardcover?")
    box.cancel_callback()
    expect.eq(offered({ token = "t" }), nil, "the next book opened asks nothing")
    Store:meta("reminder_checked_on", "")
    expect.eq(Reminder.due(Store, Token), nil, "the reminder on close is quiet too")
    Env.clock.now = Env.clock.now + DAY
    expect.eq(offered({ token = "t" }), nil, "nor the next day")
    Env.clock.now = Env.clock.now + 6 * DAY
    expect.ok(offered({ token = "t" }), "a week later the offer is back")
  end)

  it("a book finished offline is queued on close and offered by the file manager; the yes turns Wi-Fi on", function()
    local book = Fixtures.book(1, { final_pct = 0.6, status = "reading" })
    App.device({ book })
    App.wizard(Fake:new(Fixtures.catalog({ book })), Fixtures.confirmAll)
    App.sync(Fake:new(Fixtures.catalog({ book })))
    expect.ok(not Store:pendingSince().finished, "reading so far")
    local ui, values = readerUi(book), { token = "t" }
    ui.doc_settings = { readSetting = function(_, key)
      return key == "summary" and { status = "complete" } or key == "partial_md5_checksum" and book.md5 or nil
    end }
    Env.connected = false
    Reminder.snooze(Store, 1)

    start(values, ui):onCloseDocument()

    expect.eq(Reminder.snoozed(Store), false, "«Not now» said earlier that day does not hide the finish")
    expect.eq(Store:pendingSince().finished, true, "Read waits")
    expect.eq(values.finish_waiting, true)
    local records = Store:pendingCount()
    start(values, ui):onCloseDocument()
    expect.eq(Store:pendingCount(), records, "queued once")

    _G.G_reader_settings = { isTrue = function() return false end }
    local app = start(values)
    local agreed
    app.runSync = function(_, _, opts) agreed = opts.agreed end
    app:offerSync()
    Ui.lastWith("ok_callback").ok_callback()
    expect.eq(agreed, true, "sends without asking again")
    expect.eq(Env.connected, true, "Wi-Fi was turned on")
    require("hardcoveroffline/lib/auto_wifi").turned_on = false
    _G.G_reader_settings = nil
  end)

  it("a record left in sending by a crash is offered: only a run settles it", function()
    decidedBook()
    Env.connected = true
    Store.queryRow("UPDATE action SET state = 'sending' RETURNING id")
    expect.eq(Store:pendingSince().records, 0)
    expect.ok(offered({ token = "t" }))
  end)

  it("offline without a finished book asks nothing and forgets a finish already sent", function()
    local book = decidedBook()
    App.sync(Fake:new(Fixtures.catalog({ book })))
    Env.connected = false
    local values = { token = "t", finish_waiting = true }
    expect.eq(offered(values), nil)
    expect.eq(values.finish_waiting, false)
  end)

  it("a book marked Read on its page ends the snooze", function()
    local book = decidedBook()
    Reminder.snooze(Store, 7)
    local settings = settingsWith({})
    settings.ensureBook = function() return Store:bookByMd5(book.md5).id end
    local hardcover = require("hardcoveroffline/lib/hardcover"):new { settings = settings }
    hardcover:recordStatus("file", 2, "user")
    expect.eq(Reminder.snoozed(Store), true, "Reading does not")
    expect.eq(hardcover:recordStatus("file", 3, "user"), true)
    expect.eq(Reminder.snoozed(Store), false)
  end)

  it("a sync that went through ends the snooze: what is read after it is offered again", function()
    local book = decidedBook()
    Reminder.snooze(Store, 1)
    expect.ok(Reminder.snoozed(Store))
    App.sync(Fake:new(Fixtures.catalog({ book })))
    expect.eq(Reminder.snoozed(Store), false)
  end)
end)

describe("Sending screen", function()
  before_each(function()
    Env.reset()
  end)

  it("counts books, not records: «Book 2 of 2» with the book going now", function()
    local books = { Fixtures.book(1), Fixtures.book(2) }
    App.device(books)
    App.wizard(Fake:new(Fixtures.catalog(books)), Fixtures.confirmAll)
    local ids = { Store:bookByMd5(books[1].md5).id, Store:bookByMd5(books[2].md5).id }
    local steps = {}
    local engine = { run = function(_, on_progress)
      on_progress({ done = 1, total = 10, title = "Synthetic Book 1", book_id = ids[1] })
      table.insert(steps, table.concat(Ui.texts(steps.progress.live), " | "))
      on_progress({ done = 2, total = 10, title = "Synthetic Book 1", book_id = ids[1] })
      on_progress({ done = 6, total = 10, title = "Synthetic Book 2", book_id = ids[2] })
      table.insert(steps, table.concat(Ui.texts(steps.progress.live), " | "))
    end }
    Ui.load()
    steps.progress = require("hardcoveroffline/lib/ui/sync_progress"):new { store = Store, engine = engine }
    steps.progress:run()
    expect.eq(steps[1], "Book 1 of 2 | Synthetic Book 1")
    expect.eq(steps[2], "Book 2 of 2 | Synthetic Book 2")
    local page = Ui.shown[#Ui.shown]
    local all = table.concat(Ui.texts(page), "\n")
    expect.ok(all:gsub("\xE2\x80\x89", ""):find("HARDCOVER · SENDING", 1, true), "the kicker: " .. all)
    expect.ok(not all:find("record", 1, true), "no records on the screen: " .. all)
  end)
end)
