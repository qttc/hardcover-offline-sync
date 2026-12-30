-- Store part: the pending view, what the next sync sends (design/CONTRACTS.md). Mixed into store.lua, which owns
-- the connection and helpers. substr(action.key, 7) is the date of a day action: its key is "day:1:2025-11-03".
local _t = require("hardcoveroffline/lib/table_util")
local FINISHED = require("hardcoveroffline/lib/constants/hardcover").STATUS.FINISHED

local Pending = {}

-- A status that used up its attempts holds its whole book: what follows it would land without the user's status.
local STATUS_GAVE_UP = [[
  EXISTS(SELECT 1 FROM action gave_up WHERE gave_up.link_id = %s AND gave_up.type = 'status'
    AND gave_up.state = 'failed' AND gave_up.attempts >= %d)
]]

-- What the engine may send now: a book the user decided (a status action on its link) or one the shelf already
-- agrees with. A conflict or a shared Hardcover book waits for the user's choice.
local function linkSendable(max_attempts)
  return [[
    link.confirmed = 1 AND coalesce(plan_item.state, 'new') NOT IN ('conflict', 'needs_confirm')
      AND (plan_item.state = 'in_sync'
        OR EXISTS(SELECT 1 FROM action decided WHERE decided.link_id = link.id AND decided.type = 'status'))
      AND NOT ]] .. STATUS_GAVE_UP:format("link.id", max_attempts)
end

-- The link is the outer loop (CROSS JOIN keeps SQLite from reordering): its checks run once per link, not once
-- per action, 10 times cheaper on a two-month backlog. action.book_id puts the lookup on action_book_state.
local function sendable(max_attempts)
  return [[
    FROM link LEFT JOIN plan_item ON plan_item.book_id = link.book_id
      CROSS JOIN action ON action.book_id = link.book_id AND action.link_id = link.id
      JOIN book ON book.id = link.book_id
    WHERE link.active = 1 AND action.state = 'pending' AND ]] .. linkSendable(max_attempts)
end

function Pending:pendingBooks()
  return self.queryRows("SELECT DISTINCT book.id, book.title " .. sendable(self.MAX_ATTEMPTS) .. " ORDER BY book.title")
end

-- Calendar days with reading that wait: a day read in two books counts once.
function Pending:pendingDays()
  return self.queryRow("SELECT count(DISTINCT substr(action.key, 7)) AS days " .. sendable(self.MAX_ATTEMPTS)
    .. " AND action.type = 'day'").days
end

-- An action stuck in 'sending' counts too: only a run settles it (Recovery), so the run must not be skipped.
-- One on a replaced link does not: the run settles it as superseded, nothing goes out for it.
function Pending:pendingCount()
  return self.queryRow("SELECT (SELECT count(*) " .. sendable(self.MAX_ATTEMPTS) .. [[)
    + (SELECT count(*) FROM action JOIN link ON link.id = action.link_id
      WHERE action.state = 'sending' AND link.active = 1) AS count]]).count
end

-- Per book with an active link: records as pendingCount counts them, and what kind they are. Flat days are settled
-- as skipped and are not here: the user hears of them only in the book's history. group (a volume group key or a
-- lone book's id) narrows it to that book.
-- link_state is grouped, so SQLite computes it once per link before the actions are read.
local function pendingRows(self, group)
  local only = group and "AND coalesce(link.volume_group, link.book_id) = ?" or ""
  local sql = ([[
    WITH link_state AS (
      SELECT link.id, link.book_id, link.volume_group, coalesce((%s), 0) AS sendable
      FROM link LEFT JOIN plan_item ON plan_item.book_id = link.book_id
      WHERE link.active = 1 %s GROUP BY link.id),
    entry AS (
      SELECT link.book_id, link.volume_group, action.type, action.key, action.state, action.sent_at,
        link.sendable AND action.state = 'pending' AS sendable
      FROM link_state link CROSS JOIN action ON action.link_id = link.id)
    SELECT book_id, book.title, volume_group, sum(sendable) + sum(state = 'sending') AS records,
      group_concat(DISTINCT CASE WHEN sendable AND type = 'day' THEN substr(key, 7) END) AS dates,
      sum(sendable AND type = 'status') AS statuses,
      sum(sendable AND type = 'rating') AS ratings, sum(sendable AND type = 'quote') AS quotes,
      max(sent_at) AS last_sent,
      substr(min(CASE WHEN sendable AND type = 'day' THEN key END), 7) AS first_day,
      substr(max(CASE WHEN sendable AND type = 'day' THEN key END), 7) AS last_day
    FROM entry JOIN book ON book.id = entry.book_id GROUP BY book_id
  ]]):format(linkSendable(self.MAX_ATTEMPTS), only)
  if group then
    return self.queryRows(sql, group)
  end
  return self.queryRows(sql)
end

local COUNTS = { "records", "statuses", "ratings", "quotes" }

-- Keyed by the book_id of the book or of its group's lead. days counts dates: a date read in two volumes goes out
-- once (Volumes.mergeDays), so it counts once.
local function pendingByBook(self, group)
  local books, leads, dates = {}, {}, {}
  for _, row in ipairs(pendingRows(self, group)) do
    local lead = self:leadOf(row, leads)
    local book = books[lead.book_id] or { book_id = lead.book_id, title = lead.title, days = 0 }
    books[lead.book_id], dates[lead.book_id] = book, dates[lead.book_id] or {}
    for date in (row.dates or ""):gmatch("[^,]+") do
      book.days = book.days + (dates[lead.book_id][date] and 0 or 1)
      dates[lead.book_id][date] = true
    end
    for _, field in ipairs(COUNTS) do
      book[field] = (book[field] or 0) + row[field]
    end
    book.first_day, book.last_day = _t.least(row.first_day, book.first_day), _t.greatest(row.last_day, book.last_day)
    book.last_sent = _t.greatest(row.last_sent, book.last_sent)
  end
  return books
end

-- The pending view every screen shows: books with something to send, and the totals.
function Pending:pendingSummary()
  local summary = { books = {}, records = 0, days = self:pendingDays(), last_sync = self:lastSync() }
  for _, book in pairs(pendingByBook(self)) do
    if book.records > 0 then
      table.insert(summary.books, book)
      summary.records = summary.records + book.records
    end
  end
  table.sort(summary.books, function(a, b) return (a.title or "") < (b.title or "") end)
  return summary
end

-- Only the book's own rows: the whole view reads every action of every linked book.
function Pending:bookPending(book_id)
  local members, link = self:volumeGroup(book_id), self:activeLink(book_id)
  local lead = members and members[#members].book_id or book_id
  return pendingByBook(self, link and link.volume_group or book_id)[lead]
    or { records = 0, days = 0, statuses = 0, ratings = 0, quotes = 0 }
end

-- For the reminder on book close, cheaper than pendingSummary: the count, the oldest record and whether a finished
-- book waits among them.
function Pending:pendingSince()
  local since = self.queryRow("SELECT count(*) AS records, min(action.occurred_at) AS oldest, "
    .. "count(DISTINCT CASE WHEN action.type = 'day' THEN substr(action.key, 7) END) AS days "
    .. sendable(self.MAX_ATTEMPTS))
  since.finished = false
  for _, status in ipairs(self.queryRows("SELECT action.payload " .. sendable(self.MAX_ATTEMPTS)
    .. " AND action.type = 'status'")) do
    since.finished = since.finished or status.payload.status_id == FINISHED
  end
  return since
end

return Pending
