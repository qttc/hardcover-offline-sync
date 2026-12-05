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

local function daysSince(ts, now)
  return math.floor((now - ts) / DAY)
end

-- book: { status = sidecar summary.status, last_open }
-- stats: { pct = highest share read, first_at, last_at } from the reading days
local function koreaderStatus(book, stats, now, stale_days)
  local pct = stats.pct or 0
  local last_seen = math.max(book.last_open or 0, stats.last_at or 0)
  local idle = daysSince(last_seen, now)
  if book.status == "complete" or pct >= FINISHED_PCT then
    local reason = book.status == "complete" and _("Marked as read in KOReader") or T(_("Read %1"), percent(pct))
    return { status = STATUS.FINISHED, reason = reason, started_at = stats.first_at, finished_at = stats.last_at }
  end
  if book.status == "abandoned" then
    return { status = STATUS.DNF, reason = _("Marked as abandoned in KOReader"), started_at = stats.first_at }
  end
  if idle <= stale_days then
    return { status = STATUS.READING, reason = T(_("Read %1, opened %2 ago"), percent(pct), days(idle)),
      started_at = stats.first_at }
  end
  if pct >= STARTED_PCT then
    return { status = STATUS.DNF, reason = T(_("Read %1, not opened for %2"), percent(pct), days(idle)),
      started_at = stats.first_at }
  end
  return { reason = T(_("Read less than %1"), percent(STARTED_PCT)) }
end

-- book.pb: row of explorer-3.db { completed, completed_ts, cpage, npage, opentime }
local function pocketbookStatus(pb, now, stale_days)
  if pb.completed == 1 then
    return { status = STATUS.FINISHED, reason = _("Marked as read in PocketBook"), finished_at = pb.completed_ts }
  end
  if not pb.opentime then
    return { status = STATUS.TO_READ, reason = _("Never opened in PocketBook") }
  end
  local pct = (pb.npage or 0) > 0 and pb.cpage / pb.npage or 0
  if pct >= FINISHED_PCT then
    return { status = STATUS.FINISHED, reason = T(_("Read %1 in PocketBook"), percent(pct)),
      finished_at = pb.opentime }
  end
  local idle = daysSince(pb.opentime, now)
  if idle > stale_days then
    return { status = STATUS.DNF, reason = T(_("Read %1, not opened for %2"), percent(pct), days(idle)) }
  end
  return { status = STATUS.READING, reason = T(_("Read %1 in PocketBook"), percent(pct)) }
end

-- Returns { status = Hardcover status id or nil for skip, reason, started_at, finished_at }.
-- opts: { now = os.time(), stale_days = 30 }
function Suggest:status(book, stats, opts)
  opts = opts or {}
  local now = opts.now or os.time()
  local stale_days = opts.stale_days or 30
  if book.pb and not stats then
    return pocketbookStatus(book.pb, now, stale_days)
  end
  return koreaderStatus(book, stats or {}, now, stale_days)
end

-- PocketBook keeps no start date. Its trigger sets completed_ts on first open, so an unfinished book starts there.
-- A finished one is assumed to start after the previous finished book (prev_finished_at), not before it was added.
-- nil means unknown; the card marks any value as approximate.
function Suggest:startDate(book, prev_finished_at)
  local pb = book.pb
  if not book.finished_at then
    return pb.completed_ts
  end
  if not prev_finished_at then
    return nil
  end
  local started_at = math.max(prev_finished_at, pb.ts_added or 0)
  if started_at > book.finished_at then
    return nil
  end
  return started_at
end

return Suggest
