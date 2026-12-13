local T = require("ffi/util").template

local _ = require("hardcoveroffline/lib/l10n")
local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")
local CardDraft = require("hardcoveroffline/lib/ui/card_draft")

local STATUS = HARDCOVER.STATUS

-- The texts of the card header, its value rows, the choosers and the summary lines, from a draft.
local CardValues = {
  RATINGS = { 5, 4.5, 4, 3.5, 3, 2.5, 2, 1.5, 1, 0.5 },
}

local function dateRange(from, to)
  return _.date(from) .. " – " .. _.date(to)
end

-- «Read 98% · 13 days · 12.11 – 24.11»: what KOReader's statistics hold for the book.
function CardValues.statsLine(stats)
  return T(_("Read %1% · %2 · %3"), math.floor(stats.pct * 100 + 0.5),
    _.plural(stats.days, "%1 day", "%1 days"), dateRange(stats.first.last_at, stats.last.last_at))
end

-- «Volume 2 of 2 · The Wise Man's Fear» when the book is one of several local volumes of a Hardcover book.
function CardValues.volumeLine(group, book_id, title)
  if not (group and #group > 1) then
    return nil
  end
  for i, volume in ipairs(group) do
    if volume.book_id == book_id then
      return T(_("Volume %1 of %2"), i, #group) .. (title and " · " .. title or "")
    end
  end
end

function CardValues.book(draft)
  local link = draft.link
  if not link then
    return _("Not found")
  end
  local title = link.title or "Hardcover #" .. link.hc_book_id
  return link.confirmed and title or T(_("check · %1"), title)
end

function CardValues.edition(link)
  if not (link and (link.edition or link.hc_edition_id or link.edition_pages)) then
    return _("Not selected")
  end
  local label = link.edition or _("Edition selected")
  return link.edition_pages and label .. ", " .. CardDraft.formatPages(link.edition_pages) or label
end

function CardValues.status(draft)
  local name = CardDraft.STATUS_NAME[draft.status]
  if not name then
    return "–"
  end
  return draft.status == draft.item.suggest_status and T(_("%1 · suggested"), name) or name
end

function CardValues.dates(draft)
  if draft.status == STATUS.FINISHED then
    return dateRange(draft.started_at, draft.finished_at)
  end
  return draft.started_at and T(_("from %1"), _.date(draft.started_at)) or "–"
end

function CardValues.rating(draft)
  return CardDraft.rateable(draft.status) and draft.rating and _.number(draft.rating) or "–"
end

-- «12 days, 3 waiting»: the reading days KOReader holds and how many of them the next sync sends.
function CardValues.daily(stats, waiting)
  if not stats then
    return _("no daily data")
  end
  local days = _.plural(stats.days, "%1 day", "%1 days")
  return waiting > 0 and T(_("%1, %2 waiting"), days, waiting) or days
end

-- Rows of the status chooser: the suggestion says so, the current choice has a check.
function CardValues.statusItems(draft)
  local items = {}
  for _i, s in ipairs(CardDraft.STATUSES) do
    local marks = {}
    if s[1] == draft.item.suggest_status then
      table.insert(marks, _("suggested"))
    end
    if s[1] == draft.status then
      table.insert(marks, "✓")
    end
    table.insert(items, { id = s[1], text = s[2], mandatory = marks[1] and table.concat(marks, " · ") })
  end
  return items
end

function CardValues.ratingItems(draft)
  local items = {}
  for _i, rating in ipairs(CardValues.RATINGS) do
    table.insert(items, { rating = rating, text = _.number(rating), mandatory = draft.rating == rating and "✓" or nil })
  end
  table.insert(items, { text = _("No rating"), mandatory = draft.rating == nil and "✓" or nil })
  return items
end

-- A summary row: the status on the right, «12.11 – 24.11 · 7 reading days · ★ 4,5» under the title; the days are
-- what the next sync sends.
function CardValues.summaryLine(draft, days)
  local state = draft.item.state
  if state == "skipped" then
    return _("skipped")
  elseif state == "in_sync" then
    return _("same on Hardcover")
  elseif state ~= "decided" then
    return _("undecided")
  end
  local parts, dates, rating = {}, CardValues.dates(draft), CardValues.rating(draft)
  if dates ~= "–" then
    table.insert(parts, dates)
  end
  if days and days > 0 then
    table.insert(parts, _.plural(days, "%1 reading day", "%1 reading days"))
  end
  if rating ~= "–" then
    table.insert(parts, "★ " .. rating)
  end
  return CardDraft.STATUS_NAME[draft.status] or "–", table.concat(parts, " · ")
end

return CardValues
