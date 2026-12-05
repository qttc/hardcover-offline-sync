-- Scenarios 4-7: unconfirmed matches, server ahead and conflicts, re-derived days, edition change before send.
local Env = require("spec/e2e/support/env")
local App = require("spec/e2e/support/app")
local Fake = require("spec/e2e/support/fake_hardcover")
local Fixtures = require("spec/e2e/support/fixtures")
local Gen = require("spec/e2e/support/stats_gen")

local STATUS = require("hardcoveroffline/lib/constants/hardcover").STATUS
local PageMapper = require("hardcoveroffline/lib/page_mapper")
local Store = require("hardcoveroffline/lib/store")

local function leaveCard()
  return false
end

describe("4. Unconfirmed title match", function()
  before_each(function()
    Env.reset()
  end)

  for _, auto in ipairs({ "0", "1" }) do
    it("is never sent, isbn_auto_accept = " .. auto, function()
      -- book 1 has an ISBN and reads to the end, book 2 has only a title and also reads to the end
      local books = { Fixtures.book(1, { span = 20 }), Fixtures.book(2, { span = 20, isbn = false }) }
      App.device(books)
      Store:meta("isbn_auto_accept", auto)
      local api = Fake:new(Fixtures.catalog(books))

      App.wizard(api, leaveCard)
      expect.eq(Store:planItem(Store:bookByMd5(books[2].md5).id).state, "matched", "title book waits on its card")
      expect.eq(Store:activeLink(Store:bookByMd5(books[2].md5).id), nil, "no link without confirmation")
      App.sync(api)
      expect.eq(#App.writesFor(api, books[2].hc.id), 0, "nothing sent for the title match")
      expect.eq(api:userBookByBook(books[2].hc.id), nil, "title book not on the shelf")
    end)
  end

  -- plan_item.suggest_status was a TEXT column read back as "3.0", so auto-accept never fired.
  it("isbn_auto_accept accepts an ISBN book suggested as Read and sends it with status Read", function()
    local books = { Fixtures.book(1, { span = 20 }), Fixtures.book(2, { span = 20, isbn = false }) }
    App.device(books)
    Store:meta("isbn_auto_accept", "1")
    local api = Fake:new(Fixtures.catalog(books))
    local wizard = App.wizard(api, leaveCard)
    expect.eq(wizard.accepted, 1, "ISBN Read book auto-accepted")
    App.sync(api)
    local user_book = api:userBookByBook(books[1].hc.id)
    expect.ok(user_book, "ISBN book on the shelf")
    expect.eq(user_book.status_id, STATUS.FINISHED, "sent as Read (a number, not \"3.0\")")
    expect.eq(#App.writesFor(api, books[2].hc.id), 0, "title book still not sent")
  end)

  it("a link saved unconfirmed keeps its days out of the queue and off the server", function()
    local books = { Fixtures.book(2, { span = 20, isbn = false }) }
    App.device(books)
    local api = Fake:new(Fixtures.catalog(books))
    App.wizard(api, leaveCard)
    local book_id = Store:bookByMd5(books[1].md5).id
    -- bypass the card: a decision that carries an unconfirmed title link
    App.services(api).planner:decide(book_id, { status = STATUS.FINISHED, link = { hc_book_id = 102,
      hc_edition_id = 502, edition_pages = 400, method = "title", confirmed = false } })
    expect.ok(#Store:bookActions(book_id) > 0, "actions are journaled locally")
    local _, plan = App.sync(api)
    expect.eq(plan.actions, 0, "nothing counted as sendable")
    expect.eq(#App.writes(api), 0, "no write requests")
  end)
end)

describe("5. Book already on the shelf", function()
  before_each(function()
    Env.reset()
  end)

  it("remote progress ahead: stale local days skipped, only further days sent, no second read", function()
    local book = Fixtures.book(2, { span = 30, final_pct = 0.6 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    local remote_pages = 150
    local remote = api:seedShelf(102, STATUS.READING, 502,
      { started_at = book.expected.days[1].date, progress_pages = remote_pages, edition_id = 502 })

    App.wizard(api, Fixtures.confirmAll)
    App.sync(api)

    local events = api:progressEvents(102)
    local further = 0
    for _, day in ipairs(book.expected.days) do
      if PageMapper.mapPct(day.pct, 400) > remote_pages then
        further = further + 1
      end
    end
    expect.ok(further > 0 and further < #book.expected.days, "fixture has days on both sides")
    expect.eq(#events, further, "only days past the server progress are sent")
    for _, event in ipairs(events) do
      expect.ok(event.pages > remote_pages, "no event behind the server")
    end
    expect.eq(#api:callsOf("insertUserBook"), 0, "no shelf insert")
    expect.eq(#api:callsOf("insertRead"), 0, "no second read")
    expect.eq(#api:readsOf(102), 1, "one read")
    expect.eq(#App.actions("skipped", "day"), #book.expected.days - further, "stale days skipped")
    expect.eq(api.user_books[remote.id].status_id, STATUS.READING, "status kept")
  end)

  it("status changed on the server since the last sync: conflict, not overwritten", function()
    local book = Fixtures.book(2, { span = 30, final_pct = 0.6 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    App.wizard(api, Fixtures.confirmAll)
    App.sync(api)
    local user_book = api:userBookByBook(102)
    expect.eq(user_book.status_id, STATUS.READING, "first sync: Reading")

    user_book.status_id = STATUS.FINISHED -- the user marks it Read on the website
    local book_id = Store:bookByMd5(book.md5).id
    local services = App.services(api)
    services.planner:decide(book_id, { status = STATUS.DNF, started_at = book.expected.first_at })
    local writes = #App.writes(api)
    local _, plan = App.sync(api)

    expect.eq(Store:planItem(book_id).state, "conflict", "plan item in conflict")
    expect.eq(#App.writes(api) - writes, 0, "nothing sent for the book")
    expect.eq(user_book.status_id, STATUS.FINISHED, "server status kept")
    expect.ok(plan.attention >= 1, "book listed in attention")
    App.sync(api)
    expect.eq(Store:planItem(book_id).state, "conflict", "a later plan does not clear the conflict")
  end)
end)

describe("6. Re-derive after more reading", function()
  before_each(function()
    Env.reset()
  end)

  it("a sent day that grows is the only one resent", function()
    local book = Fixtures.book(2, { span = 20, final_pct = 0.5 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    App.wizard(api, Fixtures.confirmAll)
    App.sync(api)
    local writes = #App.writes(api)
    local last = book.expected.days[#book.expected.days]

    -- the same evening, 20 more pages after the sync
    local rows = {}
    local page = math.floor(last.pct * 300)
    for i = 1, 20 do
      table.insert(rows, { page = page + i, start_time = last.last_at + 3600 + i * 40, duration = 40, total_pages = 300 })
    end
    Gen.append(Env.dir, book.md5, rows)
    App.sync(api)

    local resent = App.writes(api)
    expect.eq(#resent - writes, 1, "one request")
    local call = resent[#resent]
    expect.eq(call.method, "updateRead", "a progress update")
    expect.eq(call.args[2].progress_pages, PageMapper.mapPct((page + 20) / 300, 400), "new pages of that day")
    expect.eq(call.args[2].action_at, Fixtures.isoTime(rows[#rows].start_time), "dated by the day's last page")
    expect.eq(#App.actions("pending"), 0, "nothing else pending")
  end)

  it("a new reading day after the sync is the only one sent", function()
    local book = Fixtures.book(2, { span = 20, final_pct = 0.5, end_days_ago = 3 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    App.wizard(api, Fixtures.confirmAll)
    App.sync(api)
    local writes = #App.writes(api)
    local start = Gen.midnight(1) + 10 * 3600
    Gen.append(Env.dir, book.md5, { { page = 200, start_time = start, duration = 60, total_pages = 300 } })
    App.sync(api)
    expect.eq(#App.writes(api) - writes, 1, "one request")
    expect.eq(#api:progressEvents(102), #book.expected.days + 1, "one event more")
  end)
end)

describe("7. Edition change before send", function()
  before_each(function()
    Env.reset()
  end)

  it("maps pages with the new edition and keeps one link", function()
    local book = Fixtures.book(1, { span = 20 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    App.wizard(api, Fixtures.confirmAll)
    local book_id = Store:bookByMd5(book.md5).id
    local first_link = Store:activeLink(book_id)
    expect.eq(first_link.edition_pages, 400, "ISBN edition first")

    local services = App.services(api)
    local item = Store:planItem(book_id)
    services.planner:decide(book_id, { status = STATUS.FINISHED, started_at = item.started_at,
      finished_at = item.finished_at, daily = true,
      link = { hc_book_id = 101, hc_edition_id = 9001, edition_pages = 250, method = "manual", confirmed = true } })
    expect.eq(Store:activeLink(book_id).id, first_link.id, "same link")
    App.sync(api)

    local events = api:progressEvents(101)
    expect.eq(#events, #book.expected.days, "every day sent")
    for i, day in ipairs(book.expected.days) do
      expect.eq(events[i].pages, PageMapper.mapPct(day.pct, 250), "day " .. i .. " in pages of the new edition")
      expect.eq(events[i].edition_id, 9001, "day " .. i .. " carries the new edition")
    end
    expect.eq(api:callsOf("insertUserBook")[1].args[1].edition_id, 9001, "shelf insert with the new edition")
    expect.eq(#App.query("SELECT id FROM link"), 1, "no second link")
  end)
end)
