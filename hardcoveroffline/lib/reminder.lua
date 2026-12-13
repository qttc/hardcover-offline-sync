local T = require("ffi/util").template

local _ = require("hardcoveroffline/lib/l10n")

-- On book close, offline too: a nudge to sync when the journal has waited long, a finished book has not gone out
-- or the sign-in is about to die. Checked and shown at most once a day.
local Reminder = { DEFAULT_DAYS = 30, SNOOZE_DAYS = 7 }

local DAY = 24 * 3600

-- «In a week» on the offer to send: the offer and the nudge below keep quiet until then.
function Reminder.snooze(store, now)
  store:meta("sync_snoozed_until", (now or os.time()) + Reminder.SNOOZE_DAYS * DAY)
end

-- A snooze further than a week ahead was set by a wrong clock: it would keep quiet until the clock gets there again.
function Reminder.snoozed(store, now)
  local left = (tonumber(store:meta("sync_snoozed_until")) or 0) - (now or os.time())
  return left > 0 and left <= Reminder.SNOOZE_DAYS * DAY
end

-- «9 reading days» or, with only a status, a rating or a quote waiting, «changes».
function Reminder.what(days)
  return days > 0 and _.plural(days, "%1 reading day", "%1 reading days") or _("changes")
end

-- The text to show, or nil.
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
  local overdue = pending.records > 0 and (pending.finished or now - pending.oldest >= days * DAY)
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
  return lines[1] and table.concat(lines, "\n")
end

return Reminder
