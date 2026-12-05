package.loaded["datastorage"] = {}
package.loaded["docsettings"] = {}
package.loaded["readhistory"] = { hist = {} }
package.loaded["hardcoveroffline/lib/store"] = {}
package.loaded["hardcoveroffline/lib/sources/statistics_db"] = {}

local KoreaderSource = require("hardcoveroffline/lib/sources/koreader")

local function row(day, page, total_pages, duration, start_time, first_time)
  return { day = day, page = page, total_pages = total_pages, duration = duration, start_time = start_time,
    first_time = first_time }
end

describe("KoreaderSource.aggregateDays", function()
  it("returns no days without rows", function()
    assert.are.same({}, KoreaderSource.aggregateDays({}))
  end)

  it("groups rows by day, sums seconds and keeps the first and last page time", function()
    local days = KoreaderSource.aggregateDays({
      row("2026-11-12", 10, 100, 60, 1000, 950),
      row("2026-11-12", 11, 100, 30, 1060, 1040),
      row("2026-11-13", 20, 100, 45, 90000),
    })

    assert.are.equal(2, #days)
    assert.are.same({ date = "2026-11-12", pct = 0.11, page = 11, total_pages = 100, seconds = 90, first_at = 950,
      last_at = 1060 }, days[1])
    assert.are.same({ date = "2026-11-13", pct = 0.2, page = 20, total_pages = 100, seconds = 45, first_at = 90000,
      last_at = 90000 }, days[2])
  end)

  it("takes the share per row because total pages change with the font", function()
    local days = KoreaderSource.aggregateDays({
      row("2026-11-12", 50, 100, 10, 1),
      row("2026-11-12", 80, 200, 10, 2),
    })

    assert.are.equal(0.5, days[1].pct)
    assert.are.equal(50, days[1].page)
    assert.are.equal(100, days[1].total_pages)
  end)

  it("never lowers progress when paging back on a later day", function()
    local days = KoreaderSource.aggregateDays({
      row("2026-11-12", 60, 100, 10, 1),
      row("2026-11-13", 5, 100, 10, 2),
    })

    assert.are.equal(0.6, days[2].pct)
    assert.are.equal(60, days[2].page)
    assert.are.equal(10, days[2].seconds)
  end)

  it("counts time of rows without total pages but ignores their progress", function()
    local days = KoreaderSource.aggregateDays({
      row("2026-11-12", 7, 0, 25, 1),
    })

    assert.are.equal(0, days[1].pct)
    assert.are.equal(25, days[1].seconds)
  end)

  it("caps progress at the whole book", function()
    local days = KoreaderSource.aggregateDays({
      row("2026-11-12", 105, 100, 5, 1),
    })

    assert.are.equal(1, days[1].pct)
  end)
end)
