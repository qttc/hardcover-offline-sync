local T = require("ffi/util").template

local _ = require("hardcoveroffline/lib/l10n")

-- On book close, offline too: a nudge to sync when the journal has waited long or the sign-in is about to die.
-- Checked at most once a day, the nudge to sync comes once in snoozeDays. A finished book gets the
-- offer to send instead (main.lua offerSync).
local Reminder = { DEFAULT_DAYS = 30, DEFAULT_SNOOZE_DAYS = 7 }

local DAY = 24 * 3600

function Reminder.snoozeDays(store)
  return tonumber(store:meta("snooze_days")) or Reminder.DEFAULT_SNOOZE_DAYS
end

-- Until the midnight `days` days ahead.
local function keepQuiet(store, key, days, now)
  local day = os.date("*t", now or os.time())
  store:meta(key, os.time { year = day.year, month = day.month, day = day.day + days, hour = 0 })
end

-- Further ahead than the setting is a wrong clock or a setting made shorter since: neither holds. The extra hour
-- is for the day clocks go back.
local function isQuiet(store, key, now)
  local left = (tonumber(store:meta(key)) or 0) - (now or os.time())
  return left > 0 and left <= Reminder.snoozeDays(store) * DAY + 3600
end

-- The offer to send and the nudge below keep quiet for `days`: the setting after «Not now», 1 after Send.
function Reminder.snooze(store, days, now)
  keepQuiet(store, "sync_snoozed_until", days, now)
end

function Reminder.snoozed(store, now)
  return isQuiet(store, "sync_snoozed_until", now)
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
  if overdue and not Reminder.snoozed(store, now) and not isQuiet(store, "reminder_quiet_until", now) then
    -- Its own key: the nudge asks to turn Wi-Fi on, and the offer must come when that happens.
    keepQuiet(store, "reminder_quiet_until", Reminder.snoozeDays(store), now)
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
