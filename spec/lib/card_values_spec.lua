local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")
local CardValues = require("hardcoveroffline/lib/ui/card_values")

local STATUS = HARDCOVER.STATUS
local NOV_12, NOV_24 = os.time { year = os.date("*t").year, month = 11, day = 12, hour = 12 },
  os.time { year = os.date("*t").year, month = 11, day = 24, hour = 12 }

local function draft(fields, item)
  fields.item = item or { book_id = 1 }
  return fields
end

describe("CardValues", function()
  before_each(function()
    _G.G_reader_settings = { readSetting = function() return "en" end }
    package.loaded["hardcoveroffline/lib/l10n"] = nil
  end)

  after_each(function()
    _G.G_reader_settings = nil
  end)

  it("says check before an unconfirmed match and Not found without one", function()
    assert.are.equal("check · Имя ветра", CardValues.book(draft { link = { hc_book_id = 7, title = "Имя ветра" } }))
    assert.are.equal("Имя ветра", CardValues.book(draft { link = { hc_book_id = 7, title = "Имя ветра", confirmed = true } }))
    assert.are.equal("Not found", CardValues.book(draft {}))
  end)

  it("marks the suggested status in the row and in the chooser", function()
    local d = draft({ status = STATUS.FINISHED }, { suggest_status = STATUS.FINISHED })

    assert.are.equal("Read · suggested", CardValues.status(d))
    local items = CardValues.statusItems(d)
    assert.are.equal("suggested · ✓", items[3].mandatory)
    assert.is_nil(items[1].mandatory)
    assert.are.equal("–", CardValues.status(draft {}))
  end)

  it("shows a date range for Read and the start otherwise", function()
    assert.are.equal("Nov 12 – Nov 24",
      CardValues.dates(draft { status = STATUS.FINISHED, started_at = NOV_12, finished_at = NOV_24 }))
    assert.are.equal("from Nov 12", CardValues.dates(draft { status = STATUS.READING, started_at = NOV_12 }))
  end)

  it("shows a rating only where it can be sent", function()
    assert.are.equal("4.5", CardValues.rating(draft { status = STATUS.DNF, rating = 4.5 }))
    assert.are.equal("–", CardValues.rating(draft { status = STATUS.READING, rating = 4.5 }))
  end)

  it("lists ratings from 5 down with No rating last and checks the current one", function()
    local items = CardValues.ratingItems(draft { rating = 4 })

    assert.are.equal(11, #items)
    assert.are.equal(5, items[1].rating)
    assert.are.equal("✓", items[3].mandatory)
    assert.are.equal("No rating", items[11].text)
    assert.is_nil(items[11].mandatory)
  end)

  it("names the volume only when the book has company", function()
    local group = { { book_id = 3 }, { book_id = 4 } }

    assert.are.equal("Volume 2 of 2 · The Wise Man's Fear", CardValues.volumeLine(group, 4, "The Wise Man's Fear"))
    assert.is_nil(CardValues.volumeLine({ { book_id = 4 } }, 4, "x"))
    assert.is_nil(CardValues.volumeLine(nil, 4, "x"))
  end)

  it("describes the edition with its page count", function()
    assert.are.equal("Ebook, 662 pages", CardValues.edition({ edition = "Ebook", edition_pages = 662 }))
    assert.are.equal("Not selected", CardValues.edition({ hc_book_id = 7 }))
  end)

  it("sums up a book for the summary", function()
    local decided = draft({ status = STATUS.FINISHED, started_at = NOV_12, finished_at = NOV_24, daily = true },
      { state = "decided" })

    assert.are.same({ "Read", "Nov 12 – Nov 24 · 13 reading days" }, { CardValues.summaryLine(decided, 13) })
    assert.are.same({ "Read", "Nov 12 – Nov 24" }, { CardValues.summaryLine(decided, nil) })
    decided.rating = 4.5
    assert.are.same({ "Read", "Nov 12 – Nov 24 · ★ 4.5" }, { CardValues.summaryLine(decided, nil) })
    assert.are.equal("skipped", CardValues.summaryLine(draft({}, { state = "skipped" })))
  end)

  it("shows the reading days and those still waiting to send in the daily row", function()
    local stats = { days = 12 }
    assert.are.equal("12 days, 3 waiting", CardValues.daily(stats, 3))
    assert.are.equal("12 days", CardValues.daily(stats, 0))
    assert.are.equal("no daily data", CardValues.daily(nil, 0))
  end)

  it("puts reading statistics in one line", function()
    assert.are.equal("Read 98% · 13 days · Nov 12 – Nov 24",
      CardValues.statsLine({ pct = 0.98, days = 13, first = { last_at = NOV_12 }, last = { last_at = NOV_24 } }))
  end)
end)
