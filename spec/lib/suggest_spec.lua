local HARDCOVER = require("hardcover/lib/constants/hardcover")
local Suggest = require("hardcover/lib/suggest")

local STATUS = HARDCOVER.STATUS
local DAY = 86400
local NOW = 2000000000

local function ago(days)
  return NOW - days * DAY
end

local function suggest(book, stats)
  return Suggest:status(book, stats, { now = NOW })
end

describe("Suggest", function()
  describe("status from KOReader", function()
    it("suggests Read for a book marked complete, finished on the last reading day", function()
      local result = suggest({ status = "complete" }, { pct = 0.5, first_at = ago(20), last_at = ago(10) })

      assert.are.equal(STATUS.FINISHED, result.status)
      assert.are.equal(ago(20), result.started_at)
      assert.are.equal(ago(10), result.finished_at)
      assert.are.equal("Отмечена прочитанной в KOReader", result.reason)
    end)

    it("suggests Read at 95% even without a status", function()
      local result = suggest({ status = "reading" }, { pct = 0.95, last_at = ago(1) })

      assert.are.equal(STATUS.FINISHED, result.status)
      assert.are.equal("Прочитано 95%", result.reason)
    end)

    it("suggests DNF for a book marked abandoned", function()
      local result = suggest({ status = "abandoned" }, { pct = 0.3, last_at = ago(1) })

      assert.are.equal(STATUS.DNF, result.status)
    end)

    it("suggests DNF when started and not opened for more than 30 days", function()
      local result = suggest({}, { pct = 0.4, last_at = ago(45) })

      assert.are.equal(STATUS.DNF, result.status)
      assert.are.equal("Прочитано 40%, не открывалась 45 дн.", result.reason)
    end)

    it("suggests Reading when opened within 30 days", function()
      local result = suggest({ last_open = ago(3) }, { pct = 0.4, last_at = ago(30) })

      assert.are.equal(STATUS.READING, result.status)
      assert.are.equal("Прочитано 40%, открывалась 3 дн. назад", result.reason)
    end)

    it("skips a barely started book not opened for long", function()
      local result = suggest({}, { pct = 0.04, last_at = ago(31) })

      assert.is_nil(result.status)
      assert.are.equal("Прочитано меньше 5%", result.reason)
    end)

    it("uses the given stale threshold", function()
      local result = Suggest:status({}, { pct = 0.4, last_at = ago(10) }, { now = NOW, stale_days = 7 })

      assert.are.equal(STATUS.DNF, result.status)
    end)
  end)

  describe("status from PocketBook", function()
    it("suggests Read for a completed book, finished at completed_ts", function()
      local result = suggest({ pb = { completed = 1, completed_ts = ago(100), opentime = ago(90) } })

      assert.are.equal(STATUS.FINISHED, result.status)
      assert.are.equal(ago(100), result.finished_at)
    end)

    it("suggests Read at 95% of pages, finished at the last open", function()
      local result = suggest({ pb = { completed = 0, cpage = 96, npage = 100, opentime = ago(5) } })

      assert.are.equal(STATUS.FINISHED, result.status)
      assert.are.equal(ago(5), result.finished_at)
    end)

    it("suggests DNF for an unfinished book opened more than 30 days ago", function()
      local result = suggest({ pb = { completed = 0, cpage = 30, npage = 100, opentime = ago(40) } })

      assert.are.equal(STATUS.DNF, result.status)
    end)

    it("suggests Reading for an unfinished book opened recently", function()
      local result = suggest({ pb = { completed = 0, cpage = 30, npage = 100, opentime = ago(2) } })

      assert.are.equal(STATUS.READING, result.status)
    end)

    it("suggests Want for a book never opened", function()
      local result = suggest({ pb = { completed = 0 } })

      assert.are.equal(STATUS.TO_READ, result.status)
    end)
  end)

  describe("startDate for PocketBook", function()
    it("uses completed_ts of an unfinished book: it is set on first open", function()
      assert.are.equal(ago(50), Suggest:startDate({ pb = { completed_ts = ago(50) } }, ago(60)))
    end)

    it("starts a finished book at the previous finish", function()
      local book = { finished_at = ago(10), pb = { ts_added = ago(100) } }

      assert.are.equal(ago(30), Suggest:startDate(book, ago(30)))
    end)

    it("does not start before the book was added", function()
      local book = { finished_at = ago(10), pb = { ts_added = ago(20) } }

      assert.are.equal(ago(20), Suggest:startDate(book, ago(30)))
    end)

    it("leaves the start empty without a previous book", function()
      assert.is_nil(Suggest:startDate({ finished_at = ago(10), pb = {} }, nil))
    end)

    it("leaves the start empty when it would fall after the finish", function()
      local book = { finished_at = ago(10), pb = { ts_added = ago(5) } }

      assert.is_nil(Suggest:startDate(book, ago(30)))
    end)
  end)
end)
