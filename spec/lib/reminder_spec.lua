local Reminder = require("hardcoveroffline/lib/reminder")

local DAY = 24 * 3600
local NOW = os.time { year = os.date("*t").year, month = 12, day = 6, hour = 20 }

local function fakeStore(pending, meta)
  local store = { values = meta or {}, writes = 0 }
  function store:meta(key, value)
    if value == nil then
      return self.values[key]
    end
    self.values[key], self.writes = tostring(value), self.writes + 1
  end
  function store:pendingSince()
    self.queries = (self.queries or 0) + 1
    return pending
  end
  return store
end

local function fakeToken(saved, expiry)
  return { saved = function() return saved end, signInExpiry = function() return expiry end }
end

describe("Reminder.due", function()
  before_each(function()
    _G.G_reader_settings = { readSetting = function() return "en" end }
    package.loaded["hardcoveroffline/lib/l10n"] = nil
  end)

  after_each(function()
    _G.G_reader_settings = nil
  end)

  it("reminds when the oldest record is older than the threshold, once in the days set", function()
    local store = fakeStore({ records = 12, oldest = NOW - 31 * DAY, finished = false })
    local text = Reminder.due(store, fakeToken(true), NOW)
    assert.are.equal("Hardcover: changes waiting to send. Turn on Wi-Fi and tap «Sync now» in the Hardcover menu.", text)
    assert.is_nil(Reminder.due(store, fakeToken(true), NOW + 3600), "the same day stays quiet")
    assert.is_nil(Reminder.due(store, fakeToken(true), NOW + DAY), "not every day")
    assert.is_false(Reminder.snoozed(store, NOW), "the offer still comes when Wi-Fi is turned on")
    assert.truthy(Reminder.due(store, fakeToken(true), NOW + 7 * DAY), "a week later reminds again")
  end)

  it("stays quiet below the threshold, signed out or with nothing pending", function()
    local young = { records = 3, oldest = NOW - 29 * DAY, finished = false }
    assert.is_nil(Reminder.due(fakeStore(young), fakeToken(true), NOW))
    assert.is_nil(Reminder.due(fakeStore({ records = 3, oldest = NOW - 90 * DAY, finished = true }),
      fakeToken(false), NOW))
    assert.is_nil(Reminder.due(fakeStore({ records = 0, finished = false }), fakeToken(true), NOW))
  end)

  it("checks once a day: later closes that day skip the query", function()
    local store = fakeStore({ records = 3, oldest = NOW - 29 * DAY, finished = false })
    Reminder.due(store, fakeToken(true), NOW)
    Reminder.due(store, fakeToken(true), NOW + 3600)
    assert.are.equal(1, store.queries)
    assert.are.equal(1, store.writes, "nothing shown: only the day of the check")
  end)

  it("follows the threshold setting", function()
    local pending = { records = 3, oldest = NOW - 8 * DAY, finished = false }
    assert.truthy(Reminder.due(fakeStore(pending, { reminder_days = "7" }), fakeToken(true), NOW))
  end)

  it("leaves a finished book to the offer: no text, only the sign that it waits", function()
    local pending = { records = 1, oldest = NOW - 40 * DAY, finished = true }
    local text, finished = Reminder.due(fakeStore(pending), fakeToken(true), NOW)
    assert.is_nil(text)
    assert.is_true(finished)
  end)

  it("warns about the sign-in expiry even with nothing pending", function()
    local text = Reminder.due(fakeStore({ records = 0, finished = false }), fakeToken(true, NOW + 20 * DAY), NOW)
    assert.are.equal("Hardcover sign-in ends Dec 26. Sync before then, or you will have to sign in again. "
      .. "Your reading will not be lost.", text)
  end)

  it("stays quiet for a day after a Send that failed, the sign-in expiry still warns", function()
    local store = fakeStore({ records = 12, oldest = NOW - 31 * DAY, finished = false })
    local day = os.date("*t", NOW)
    local midnight = os.time { year = day.year, month = day.month, day = day.day + 1, hour = 0 }
    Reminder.snooze(store, 1, NOW)
    assert.is_true(Reminder.snoozed(store, NOW))
    assert.is_true(Reminder.snoozed(store, midnight - 1))
    local text = Reminder.due(store, fakeToken(true, NOW + 30 * DAY), NOW)
    assert.truthy(text and text:find("^Hardcover sign%-in ends"), text)
    assert.is_false(Reminder.snoozed(store, midnight))
    assert.truthy(Reminder.due(store, fakeToken(true), midnight), "the reminder is back the next day")
  end)

  it("«Not now» holds for the days in Settings, a week without the setting", function()
    local store = fakeStore({ records = 12, oldest = NOW - 31 * DAY, finished = false })
    Reminder.snooze(store, Reminder.snoozeDays(store), NOW)
    assert.is_true(Reminder.snoozed(store, NOW + 6 * DAY))
    assert.is_false(Reminder.snoozed(store, NOW + 7 * DAY))
    store:meta("snooze_days", 2)
    assert.is_false(Reminder.snoozed(store, NOW), "a shorter setting ends a longer snooze")
    Reminder.snooze(store, Reminder.snoozeDays(store), NOW)
    assert.is_true(Reminder.snoozed(store, NOW + DAY))
    assert.is_false(Reminder.snoozed(store, NOW + 2 * DAY))
  end)

  it("names the reading days that wait; a snooze set by a clock far ahead does not hold", function()
    local store = fakeStore({ records = 12, oldest = NOW - 31 * DAY, finished = false, days = 9 })
    assert.are.equal("Hardcover: 9 reading days waiting to send. Turn on Wi-Fi and tap «Sync now» in the Hardcover "
      .. "menu.", Reminder.due(store, fakeToken(true), NOW))
    Reminder.snooze(store, 1, NOW + 365 * DAY)
    assert.is_false(Reminder.snoozed(store, NOW), "a year ahead: the clock was wrong")
  end)
end)
