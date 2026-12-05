local shown = {}
package.loaded["ui/uimanager"] = { show = function(_, widget) table.insert(shown, widget) end, close = function() end }
package.loaded["ui/widget/datetimewidget"] = { new = function(_, o) o.kind = "date" return o end }
package.loaded["ui/widget/infomessage"] = { new = function(_, o) o.kind = "info" return o end }
package.loaded["hardcoveroffline/lib/ui/page"] = { list = function(o) return o end }

local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")
local CardChoosers = require("hardcoveroffline/lib/ui/card_choosers")

local START = os.time { year = 2005, month = 3, day = 10, hour = 12 }
local FINISH = os.time { year = 2005, month = 3, day = 20, hour = 12 }

local function openDate(card, row)
  CardChoosers.dates(card)
  shown[#shown].items[row].callback({ switchItemTable = function() end })
  return shown[#shown]
end

describe("CardChoosers dates", function()
  local card
  before_each(function()
    shown = {}
    card = { book = { title = "x" }, changed = function() end,
      draft = { status = HARDCOVER.STATUS.FINISHED, started_at = START, finished_at = FINISH, item = {} } }
  end)

  it("offers years from 1990 to the current one", function()
    local picker = openDate(card, 1)
    assert.are.equal("date", picker.kind)
    assert.are.equal(2005, picker.year)
    assert.are.equal(1990, picker.year_min)
    assert.are.equal(os.date("*t").year, picker.year_max)
  end)

  it("refuses a finish before the start with a message", function()
    openDate(card, 2).callback({ year = 2005, month = 3, day = 1 })
    assert.are.equal("info", shown[#shown].kind)
    assert.are.equal(FINISH, card.draft.finished_at)
  end)
end)
