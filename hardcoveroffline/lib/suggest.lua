local T = require("ffi/util").template
local _ = require("hardcoveroffline/lib/l10n")

local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")

local STATUS = HARDCOVER.STATUS
local DAY = 86400
local FINISHED_PCT = 0.95
local STARTED_PCT = 0.05

local Suggest = {}

local function percent(pct)
  return math.floor(pct * 100 + 0.5) .. "%"
end

local function days(n)
  return _.plural(n, "%1 day", "%1 days")
end

-- plan_item keeps a reason key and its params; the text is made when shown, in the language of that moment.
local REASONS = {
  complete = function() return _("Marked as read in KOReader") end,
  abandoned = function() return _("Marked as abandoned in KOReader") end,
  read = function(p) return T(_("Read %1"), percent(p.pct)) end,
  reading = function(p) return T(_("Read %1, opened %2 ago"), percent(p.pct), days(p.idle)) end,
  stale = function(p) return T(_("Read %1, not opened for %2"), percent(p.pct), days(p.idle)) end,
  barely = function() return T(_("Read less than %1"), percent(STARTED_PCT)) end,
  duplicate = function() return _("Two books are linked to the same Hardcover book") end,
  removed_from_shelf = function() return _("Removed from your Hardcover shelf: choose a status to put it back") end,
}

-- The translated reason of a plan item (suggest_reason + suggest_params), "" when it has none.
function Suggest.reasonText(item)
  local reason = item and REASONS[item.suggest_reason]
  return reason and reason(item.suggest_params or {}) or ""
end

local function daysSince(ts, now)
  return math.floor((now - ts) / DAY)
end

-- book: { status = sidecar summary.status, last_open }
-- stats: { pct = highest share read, first_at, last_at } from the reading days
-- Returns { status = Hardcover status id or nil for skip, reason = key, params, started_at, finished_at }.
-- opts: { now = os.time(), stale_days = 30 }
function Suggest:status(book, stats, opts)
  opts = opts or {}
  stats = stats or {}
  local now = opts.now or os.time()
  local pct = stats.pct or 0
  local idle = daysSince(math.max(book.last_open or 0, stats.last_at or 0), now)
  local params = { pct = pct, idle = idle }
  if book.status == "complete" or pct >= FINISHED_PCT then
    return { status = STATUS.FINISHED, reason = book.status == "complete" and "complete" or "read", params = params,
      started_at = stats.first_at, finished_at = stats.last_at }
  end
  local suggestion = { started_at = stats.first_at, params = params }
  if book.status == "abandoned" then
    suggestion.status, suggestion.reason = STATUS.DNF, "abandoned"
  elseif idle <= (opts.stale_days or 30) then
    suggestion.status, suggestion.reason = STATUS.READING, "reading"
  elseif pct >= STARTED_PCT then
    suggestion.status, suggestion.reason = STATUS.DNF, "stale"
  else
    return { reason = "barely", params = params }
  end
  return suggestion
end

return Suggest
