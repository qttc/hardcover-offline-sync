local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")
local Suggest = require("hardcoveroffline/lib/suggest")

local STATUS = HARDCOVER.STATUS
local DAY = 86400
local NOW = 2000000000

local function ago(days)
  return NOW - days * DAY
end

local function reasonOf(result)
  return Suggest.reasonText({ suggest_reason = result.reason, suggest_params = result.params })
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
      assert.are.equal("Marked as read in KOReader", reasonOf(result))
    end)

    it("suggests Read at 95% even without a status", function()
      local result = suggest({ status = "reading" }, { pct = 0.95, last_at = ago(1) })

      assert.are.equal(STATUS.FINISHED, result.status)
      assert.are.equal("Read 95%", reasonOf(result))
    end)

    it("suggests DNF for a book marked abandoned", function()
      local result = suggest({ status = "abandoned" }, { pct = 0.3, last_at = ago(1) })

      assert.are.equal(STATUS.DNF, result.status)
    end)

    it("suggests DNF when started and not opened for more than 30 days", function()
      local result = suggest({}, { pct = 0.4, last_at = ago(45) })

      assert.are.equal(STATUS.DNF, result.status)
      assert.are.equal("Read 40%, not opened for 45 days", reasonOf(result))
    end)

    it("suggests Reading when opened within 30 days", function()
      local result = suggest({ last_open = ago(3) }, { pct = 0.4, last_at = ago(30) })

      assert.are.equal(STATUS.READING, result.status)
      assert.are.equal("Read 40%, opened 3 days ago", reasonOf(result))
    end)

    it("skips a barely started book not opened for long", function()
      local result = suggest({}, { pct = 0.04, last_at = ago(31) })

      assert.is_nil(result.status)
      assert.are.equal("Read less than 5%", reasonOf(result))
    end)

    it("uses the given stale threshold", function()
      local result = Suggest:status({}, { pct = 0.4, last_at = ago(10) }, { now = NOW, stale_days = 7 })

      assert.are.equal(STATUS.DNF, result.status)
    end)
  end)

  describe("reasonText", function()
    it("keeps a key and params and makes the text when shown", function()
      local result = suggest({ last_open = ago(3) }, { pct = 0.4, last_at = ago(30) })

      assert.are.equal("reading", result.reason)
      assert.are.equal("Read 40%, opened 3 days ago", reasonOf(result))
    end)

    it("gives an empty text without a known reason", function()
      assert.are.equal("", Suggest.reasonText({}))
      assert.are.equal("", Suggest.reasonText(nil))
    end)
  end)
end)
