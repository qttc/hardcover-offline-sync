local T = require("ffi/util").template

local _ = require("hardcoveroffline/lib/l10n")

-- On book close, offline too: a nudge to sync when the journal has waited long or the sign-in is about to die.
-- Checked and shown at most once a day. A finished book gets the offer to send instead (main.lua offerSync).
local Reminder = { DEFAULT_DAYS = 30 }

local DAY = 24 * 3600

-- «Not now» on the offer to send: the offer and the nudge below keep quiet until tomorrow.
function Reminder.snooze(store, now)
  local day = os.date("*t", now or os.time())
  store:meta("sync_snoozed_until", os.time { year = day.year, month = day.month, day = day.day + 1, hour = 0 })
end

-- Further than a day ahead is the week of 0.4.0 or a wrong clock: neither holds. 25 hours: the day clocks go back.
function Reminder.snoozed(store, now)
  local left = (tonumber(store:meta("sync_snoozed_until")) or 0) - (now or os.time())
  return left > 0 and left <= DAY + 3600
end

-- «9 reading days» or, with only a status, a rating or a quote waiting, «changes».
function Reminder.what(days)
  return days > 0 and _.plural(days, "%1 reading day", "%1 reading days") or _("changes")
end

-- The text to show or nil, then true when a finished book waits.
function Reminder.due(store, token, now)
  now = now or os.time()
  local today = os.date("%Y-%m-%d", now)
  if not token:saved() or store:meta("reminder_checked_on") == today then
    return nil
  end
  store:meta("reminder_checked_on", today)
  local lines = {}
  local pending = store:pendingSince()
  local days = tonumber(store:meta("reminder_days")) or Reminder.DEFAULT_DAYS
  local overdue = pending.records > 0 and not pending.finished and now - pending.oldest >= days * DAY
  if overdue and not Reminder.snoozed(store, now) then
    table.insert(lines, T(_(
      "Hardcover: %1 waiting to send. Turn on Wi-Fi and tap «Sync now» in the Hardcover menu."),
      Reminder.what(pending.days or 0)))
  end
  local expiry = token:signInExpiry(now)
  if expiry then
    table.insert(lines, T(_(
      "Hardcover sign-in ends %1. Sync before then, or you will have to sign in again. Your reading will not be lost."),
      _.date(expiry)))
  end
  return lines[1] and table.concat(lines, "\n"), pending.finished
end

return Reminder
