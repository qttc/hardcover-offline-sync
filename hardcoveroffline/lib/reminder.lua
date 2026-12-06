local T = require("ffi/util").template

local _ = require("hardcoveroffline/lib/l10n")

-- On book close, offline too: a nudge to sync when the journal has waited long, a finished book has not gone out
-- or the sign-in is about to die. Checked at most once a day: the pending query costs about 100 ms on the device
-- with a two-month backlog, too much for every close.
local Reminder = { DEFAULT_DAYS = 30 }

local DAY = 24 * 3600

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
  if pending.records > 0 and (pending.finished or now - pending.oldest >= days * DAY) then
    table.insert(lines, T(_("Hardcover: %1 waiting since %2. Turn on Wi-Fi and sync."),
      _.plural(pending.records, "%1 record", "%1 records"), _.date(pending.oldest)))
  end
  local expiry = token:signInExpiry(now)
  if expiry then
    table.insert(lines, T(_("Hardcover sign-in expires %1: sync before then, or sign in again."), _.date(expiry)))
  end
  return lines[1] and table.concat(lines, "\n")
end

return Reminder
