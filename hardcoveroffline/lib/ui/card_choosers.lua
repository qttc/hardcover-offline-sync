local DateTimeWidget = require("ui/widget/datetimewidget")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")

local _ = require("hardcoveroffline/lib/l10n")
local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")
local CardDraft = require("hardcoveroffline/lib/ui/card_draft")
local CardValues = require("hardcoveroffline/lib/ui/card_values")
local Page = require("hardcoveroffline/lib/ui/page")

local STATUS = HARDCOVER.STATUS
-- KOReader's date picker starts at 2021 by default; books read long ago need earlier years.
local YEAR_MIN = 1990

-- Full-screen choosers behind the status, dates and rating rows of a book card; each change goes to card:changed().
local CardChoosers = {}

local function inert() end

-- A radio list: a pick closes it and goes to on_pick. info is a first row that explains, not a choice.
local function radioList(card, title, items, on_pick, info)
  for _i, item in ipairs(items) do
    item.callback = function(menu)
      UIManager:close(menu, "full")
      on_pick(item)
    end
  end
  if info and info ~= "" then
    table.insert(items, 1, { text = info, dim = true, callback = inert })
  end
  UIManager:show(Page.list { title = title, subtitle = card.book.title, items = items })
end

function CardChoosers.status(card)
  local reason = require("hardcoveroffline/lib/suggest").reasonText(card.draft.item)
  radioList(card, _("Status"), CardValues.statusItems(card.draft), function(item)
    card.draft.status = item.id
    card:changed()
  end, reason)
end

function CardChoosers.rating(card)
  radioList(card, _("Rating"), CardValues.ratingItems(card.draft), function(item)
    CardDraft.setRating(card.draft, item.rating)
    card:changed()
  end)
end

local dateItems

local function refreshDates(card, menu)
  card:changed()
  menu:switchItemTable(nil, dateItems(card))
end

local function pickDate(card, menu, field, title)
  local date = os.date("*t", card.draft[field] or os.time())
  UIManager:show(DateTimeWidget:new { year = date.year, month = date.month, day = date.day, title_text = title,
    year_min = YEAR_MIN, year_max = os.date("*t").year, ok_text = _("Done"), callback = function(picked)
      local ts = os.time { year = picked.year, month = picked.month, day = picked.day, hour = 12 }
      if not CardDraft.setDate(card.draft, field, ts) then
        return UIManager:show(InfoMessage:new { text = _("The finish date can't be before the start date.") })
      end
      refreshDates(card, menu)
    end })
end

-- Start always, finish for Read only; a book Read on Hardcover without dates may opt out of getting them.
dateItems = function(card)
  local draft = card.draft
  local finished = draft.status == STATUS.FINISHED
  local items = {
    { text = _("Start date"), mandatory = _.date(draft.started_at),
      callback = function(menu) pickDate(card, menu, "started_at", _("Start date")) end },
    { text = _("Finish date"), mandatory = finished and _.date(draft.finished_at) or "–", dim = not finished,
      callback = finished and function(menu) pickDate(card, menu, "finished_at", _("Finish date")) end or inert },
  }
  if CardDraft.offersDates(draft) then
    table.insert(items, { text = _("Add reading dates"), mandatory = draft.add_dates and "✓" or "–",
      callback = function(menu)
        draft.add_dates = not draft.add_dates
        refreshDates(card, menu)
      end })
  end
  return items
end

function CardChoosers.dates(card)
  UIManager:show(Page.list { title = _("Dates"), subtitle = card.book.title, items = dateItems(card) })
end

return CardChoosers
