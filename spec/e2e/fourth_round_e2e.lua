-- Fourth-round review: a volume group has its lead's status, a held volume holds the group's days, no_pages ends
-- once pages are known, a finish date set by hand dates the Read event, «No» in the volumes dialog leaves the group,
-- the debug journal toggle writes the setting the journal reads.
local Env = require("spec/e2e/support/env")
local App = require("spec/e2e/support/app")
local Fake = require("spec/e2e/support/fake_hardcover")
local Fixtures = require("spec/e2e/support/fixtures")
local Ui = require("spec/e2e/support/ui")

local STATUS = require("hardcoveroffline/lib/constants/hardcover").STATUS
local Log = require("hardcoveroffline/lib/debug_log")
local Store = require("hardcoveroffline/lib/store")

local DAY = 24 * 3600

local function volumes()
  local vol1 = Fixtures.book(1, { span = 6, end_days_ago = 6, pages = 1710, gap = 1000, edition_pages = 1216 })
  local vol2 = Fixtures.book(2, { span = 6, end_days_ago = 1, pages = 1622, gap = 1000 })
  return vol1, vol2
end

-- Both volumes Reading and grouped; volume 2 is the lead (the last by reading order).
local function readingGroup(api, vol1, vol2)
  local services = App.services(api)
  services.planner:build()
  local id1, id2 = Store:bookByMd5(vol1.md5).id, Store:bookByMd5(vol2.md5).id
  for i, vol in ipairs({ vol1, vol2 }) do
    services.planner:decide(i == 1 and id1 or id2, { status = STATUS.READING, started_at = vol.expected.first_at,
      link = { hc_book_id = 101, hc_edition_id = i == 1 and 501 or nil, edition_pages = i == 1 and 1216 or nil,
        method = "manual", confirmed = true, volume_of = i == 2 and id1 or nil } })
  end
  return id1, id2
end

describe("A volume group's status", function()
  before_each(function()
    Env.reset()
  end)

  it("stays the lead's when an earlier volume is marked Read later", function()
    local vol1, vol2 = volumes()
    App.device({ vol1, vol2 })
    local api = Fake:new(Fixtures.catalog({ vol1 }))
    local id1 = readingGroup(api, vol1, vol2)
    App.sync(api)
    App.services(api).planner:decide(id1, { status = STATUS.FINISHED, started_at = vol1.expected.first_at,
      finished_at = vol1.expected.last_at })
    App.sync(api)
    expect.eq(api:userBookByBook(101).status_id, STATUS.READING, "volume 2 is still being read")
    expect.eq(api:readsOf(101)[1].finished_at, nil, "the read is not finished")
  end)

  it("is not finished by the sidecar of an earlier volume", function()
    local vol1, vol2 = volumes()
    vol1.status, vol2.status = "reading", "reading"
    App.device({ vol1, vol2 })
    local api = Fake:new(Fixtures.catalog({ vol1 }))
    readingGroup(api, vol1, vol2)
    App.sync(api)
    Env.sidecars[App.bookPath(vol1)].summary.status = "complete"
    App.sync(api)
    expect.eq(api:userBookByBook(101).status_id, STATUS.READING, "volume 2 is still being read")
    expect.eq(api:readsOf(101)[1].finished_at, nil, "the read is not finished")
  end)

  it("waits with every volume after one Recovery holds", function()
    local vol1, vol2 = volumes()
    App.device({ vol1, vol2 })
    local api = Fake:new(Fixtures.catalog({ vol1 }))
    local id1 = readingGroup(api, vol1, vol2)
    local status = App.actions("pending", "status")[1]
    expect.eq(status.book_id, id1, "volume 1's status")
    Store:markSending(status.id, 0)
    Store:upsertAction({ book_id = id1, link_id = status.link_id, type = "status", key = "status:1",
      payload = { status_id = STATUS.DNF }, occurred_at = os.time(), source = "user" })
    App.sync(api)
    expect.eq(#api:progressEvents(101), 0, "no day of volume 2 runs ahead of volume 1")
    expect.eq(#App.writes(api), 0, "the group waits for the next run")
  end)
end)

describe("Fourth-round planner fixes", function()
  before_each(function()
    Env.reset()
  end)

  -- Device state: three decided books stuck in no_pages although their links got edition pages.
  it("no_pages ends once the link has pages", function()
    local books = { Fixtures.book(1, { span = 5 }), Fixtures.book(2, { span = 5 }), Fixtures.book(3, { span = 5 }) }
    App.device(books)
    local api = Fake:new(Fixtures.catalog(books))
    local services = App.services(api)
    services.planner:build()
    for i, book in ipairs(books) do
      local id = Store:bookByMd5(book.md5).id
      services.planner:decide(id, { status = STATUS.READING, started_at = book.expected.first_at,
        link = { hc_book_id = 100 + i, hc_edition_id = 500 + i, edition_pages = 400, method = "isbn",
          confirmed = true } })
      local item = Store:planItem(id)
      item.state = "no_pages"
      Store:savePlanItem(item)
    end
    services.planner:build()
    expect.eq(#Store:attention(), 0, "none in Needs attention")
  end)

  it("a finish date set by hand dates the Read event", function()
    local book = Fixtures.book(4, { span = 20 })
    App.device({ book })
    local api = Fake:new(Fixtures.catalog({ book }))
    local services = App.services(api)
    services.planner:build()
    local finished_at = book.expected.first_at + 3 * DAY
    services.planner:decide(Store:bookByMd5(book.md5).id, { status = STATUS.FINISHED,
      started_at = book.expected.first_at, finished_at = finished_at,
      link = { hc_book_id = 104, hc_edition_id = 504, edition_pages = 400, method = "isbn", confirmed = true } })
    App.sync(api)
    expect.eq(api:callsOf("insertUserBook")[1].args[1].action_at, Fixtures.isoTime(finished_at), "the user's date")
  end)

  it("«No» in the volumes dialog leaves the group", function()
    local vol1, vol2 = volumes()
    App.device({ vol1, vol2 })
    local api = Fake:new(Fixtures.catalog({ vol1 }))
    local id1, id2 = readingGroup(api, vol1, vol2)
    expect.eq(#Store:volumeGroup(id1), 2, "grouped")
    App.services(api).planner:decide(id2, { status = STATUS.READING, started_at = vol2.expected.first_at,
      link = { hc_book_id = 101, method = "manual", confirmed = true, volume_of = false } })
    expect.eq(Store:volumeGroup(id1), nil, "volume 1 is alone again")
    expect.eq(Store:volumeGroup(id2), nil, "volume 2 left the group")
  end)
end)

describe("Debug journal toggle", function()
  it("writes the setting Log.enabled reads", function()
    Ui.load()
    local values = {}
    local settings = {
      readSetting = function(_, key) return values[key] end,
      updateSetting = function(_, key, value) values[key] = value end,
      store = function() return Store end,
    }
    local Token = require("hardcoveroffline/lib/token")
    local saved, saved_token = Log.settings, Token.settings
    Log.settings, Token.settings = settings, settings
    local Menu = require("hardcoveroffline/lib/ui/hardcover_menu")
    local toggle
    for _, item in ipairs(Menu:new({ settings = settings }):settingsItems()) do
      toggle = item.text == "Debug journal" and item or toggle
    end
    toggle.callback()
    local off, shown_off = Log.enabled(), toggle.checked_func()
    toggle.callback()
    local on = Log.enabled()
    Log.settings, Token.settings = saved, saved_token
    expect.eq(off, false, "switched off")
    expect.eq(shown_off, false, "shown off")
    expect.eq(on, true, "switched on again")
  end)
end)
