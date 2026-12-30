local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local T = require("ffi/util").template

local _ = require("hardcoveroffline/lib/l10n")
local _t = require("hardcoveroffline/lib/table_util")
local Log = require("hardcoveroffline/lib/debug_log")
local CardDraft = require("hardcoveroffline/lib/ui/card_draft")
local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")
local Page = require("hardcoveroffline/lib/ui/page")
local Plate = require("hardcoveroffline/lib/ui/plate")

local STATUS = HARDCOVER.STATUS
local FEW = 7 -- books the numbered list still takes; more get the counts of «huge»
local LATELY = 3 -- finished books «huge» names
local DAY = 24 * 3600

-- The sync result in four looks (design/mockups/sync-result.html): one book takes the stage, a few get a numbered
-- list, a long journal gets counts, an interrupted run says what still waits and why.
local SyncResult = {}

-- An interruption, an error or a conflict left for the user wins over how much went out.
function SyncResult.case(result, books, conflicts)
  if result.interrupted or result.failed > 0 or #result.errors > 0 or conflicts > 0 then
    return "interrupted"
  elseif #books == 1 then
    return "single"
  end
  return #books > FEW and "huge" or "few"
end

-- Only the lines that say something: a count of 0 is left out, and so is Wi-Fi after a dropped connection.
function SyncResult.footerLines(result, wifi, new_books)
  local lines = {}
  if new_books > 0 then
    table.insert(lines, _.plural(new_books, "%1 new book is waiting in the wizard.",
      "%1 new books are waiting in the wizard."))
  end
  if result.skipped > 0 then
    table.insert(lines, _("Some of it was already on Hardcover and was left as is."))
  end
  if wifi == "off" then
    table.insert(lines, _("Wi-Fi was on for the sync and is off again."))
  elseif wifi == "on" then
    table.insert(lines, _("Wi-Fi was on before the sync and stays on."))
  end
  return lines
end

-- Books that sent something, finished first (newest finish on top), then by the last day sent.
function SyncResult.sentBooks(outcome)
  local books = {}
  for _i, book in ipairs(outcome) do
    if book.sent > 0 then
      table.insert(books, book)
    end
  end
  table.sort(books, function(a, b)
    local a_read, b_read = a.status_id == STATUS.FINISHED, b.status_id == STATUS.FINISHED
    if a_read ~= b_read then
      return a_read
    end
    return (a_read and a.status_at or a.last_at or 0) > (b_read and b.status_at or b.last_at or 0)
  end)
  return books
end

local function sentValue(book)
  if book.status_id then
    return CardDraft.STATUS_NAME[book.status_id]
  end
  return book.days > 0 and _.plural(book.days, "%1 day", "%1 days") or _("sent")
end

-- «finished 05.12, rated 4,5» or «28.11 – 09.12, to page 187 of 497».
local function sentDetail(book)
  local parts = {}
  if book.status_id == STATUS.FINISHED and book.status_at then
    table.insert(parts, T(_("finished %1"), _.date(book.status_at)))
  end
  if book.rating then
    table.insert(parts, T(_("rated %1"), _.number(book.rating)))
  end
  if book.days > 0 then
    table.insert(parts, Plate.dayRange(book.first_day, book.last_day))
    if book.pages and book.edition_pages then
      table.insert(parts, T(_("to page %1 of %2"), book.pages, book.edition_pages))
    end
  end
  return parts[1] and table.concat(parts, ", ")
end

local function totals(books)
  return _.plural(#books, "%1 book sent", "%1 books sent")
end

function SyncResult:kicker()
  local stamp = _.date(os.time()) .. ", " .. os.date("%H:%M")
  return "Hardcover · " .. (self.info.started_at and not self.info.previous and _("first sync") .. " · " or "") .. stamp
end

function SyncResult:few()
  local info, books = self.info, self.books
  local offline = info.previous and math.floor((info.started_at - info.previous) / DAY) or 0
  local body = { Plate.head({ kicker = self:kicker(), headline = #books == 0 and _("Nothing new went out")
    or totals(books), sub = offline > 0 and _.plural(offline, "after %1 day offline", "after %1 days offline") or nil },
    self.width) }
  if #books > 0 then
    local rows = {}
    for _i, book in ipairs(books) do
      table.insert(rows, { title = book.title or _("Untitled"), value = sentValue(book), sub = sentDetail(book) })
    end
    table.insert(body, Plate.rule(self.width))
    table.insert(body, Plate.rows(rows, self.width, { numbered = true }))
  end
  return body
end

-- «page 187 of 497 on Hardcover · +14 in 3 days»: the tick on the bar is the page the last sync sent.
local function stage(book, width)
  local column = VerticalGroup:new { Plate.space(24),
    Plate.text(book.title or _("Untitled"), 25, width, "bold", "center") }
  if book.authors then
    table.insert(column, Plate.text(book.authors, 17, width, "italic", "center"))
  end
  if book.pages and book.edition_pages then
    local before = book.pages_before or 0
    local caption = T(_("page %1 of %2 on Hardcover"), book.pages, book.edition_pages)
    if book.pages > before and book.days > 0 then
      caption = caption .. " · " .. T(_("+%1 in %2"), book.pages - before, _.plural(book.days, "%1 day", "%1 days"))
    end
    table.insert(column, Plate.space(16))
    table.insert(column, Plate.bar(book.pages / book.edition_pages,
      book.pages_before and before / book.edition_pages, math.floor(width * 0.6)))
    table.insert(column, Plate.text(caption, 16, width, nil, "center"))
  end
  return column
end

function SyncResult:single()
  local book = self.books[1]
  local headline = book.days > 0 and _.plural(book.days, "%1 reading day sent", "%1 reading days sent")
    or _("Sent to Hardcover")
  return { Plate.head({ kicker = self:kicker(), headline = headline }, self.width), Plate.rule(self.width),
    stage(book, self.width) }
end

local function finishedRows(finished)
  local rows = {}
  for i = 1, math.min(#finished, LATELY) do
    table.insert(rows, { title = finished[i].title or _("Untitled"), value = _.date(finished[i].status_at) })
  end
  if #finished > LATELY then
    table.insert(rows, { title = _.plural(#finished - LATELY, "and %1 more in All books", "and %1 more in All books"),
      more = true })
  end
  return rows
end

-- «Gardens of the Moon 38% · Babel 6%»: the books in progress on one line.
local function readingLine(reading)
  local parts = {}
  for _i, book in ipairs(reading) do
    local share = book.pages and book.edition_pages and math.floor(book.pages / book.edition_pages * 100 + 0.5)
    table.insert(parts, (book.title or _("Untitled")) .. (share and " " .. share .. "%" or ""))
  end
  return table.concat(parts, " · ")
end

function SyncResult:huge()
  local width = self.width
  local groups = { [STATUS.FINISHED] = {}, [STATUS.DNF] = {}, reading = {} }
  local first, last
  for _i, book in ipairs(self.books) do
    table.insert(groups[book.status_id] or groups.reading, book)
    first, last = _t.least(first, book.first_day), _t.greatest(last, book.last_day)
  end
  local minutes = math.max(1, math.floor(((self.info.finished_at or 0) - (self.info.started_at or 0)) / 60 + 0.5))
  local sent = T(_("the sending took %1 min"), minutes)
  local finished, reading = groups[STATUS.FINISHED], groups.reading
  local body = { Plate.head({ kicker = self:kicker(), headline = totals(self.books),
    sub = first and T(_("reading %1, %2"), Plate.dayRange(first, last), sent) or sent }, width),
    Plate.rule(width),
    Plate.tally({ { #finished, _("read") }, { #reading, _("reading") }, { #groups[STATUS.DNF], _("abandoned") } },
      width) }
  if #finished > 0 then
    table.insert(body, Plate.group(_("Read lately"), #finished, width))
    table.insert(body, Plate.rows(finishedRows(finished), width, { numbered = true, tight = true }))
  end
  if #reading > 0 then
    table.insert(body, Plate.group(_("Reading now"), #reading, width))
    table.insert(body, Plate.text(readingLine(reading), 16, width))
  end
  return body
end

-- «on Hardcover: Read», the status the shelf has instead of the one the user chose.
local function remoteStatus(remote)
  local name = remote and CardDraft.STATUS_NAME[remote.status_id]
  return name and T(_("on Hardcover: %1"), name) or _("another status on Hardcover")
end

-- What waits after the run and why; also the set of partly sent books, which the sent list leaves out.
function SyncResult:waitingRows(waiting)
  local sent, rows, partly = {}, {}, {}
  for _i, book in ipairs(self.outcome) do
    sent[book.book_id] = book
    if book.failed > 0 then
      table.insert(rows, { title = book.title or _("Untitled"), value = _("error"), sub = book.error })
    end
  end
  for _i, book in ipairs(waiting.books) do
    local done = sent[book.book_id] and sent[book.book_id].sent or 0
    partly[book.book_id] = done > 0
    table.insert(rows, { title = book.title or _("Untitled"), value = done > 0 and _("partly sent") or _("next time"),
      sub = book.days > 0 and _.plural(book.days, "%1 day waits", "%1 days wait") or nil })
  end
  for _i, book in ipairs(self.attention) do
    if book.plan_state == "conflict" then
      table.insert(rows, { title = book.title or _("Untitled"), value = remoteStatus(book.remote),
        sub = _("Hardcover has another status: choose in Needs attention") })
    end
  end
  return rows, partly
end

function SyncResult:reason()
  local first_error = self.result.errors[1]
  if self.stopped then
    return _("You stopped the sync, the rest goes next time")
  elseif first_error and first_error.message then
    return first_error.message
  elseif self.result.interrupted then
    return _("The connection dropped, the rest goes next time")
  end
end

-- «Sent 2 of 5 books»: a book counts as sent when nothing of it waits or failed.
function SyncResult:sentOfAll()
  local left = {}
  for _i, book in ipairs(self.waiting.books) do
    left[book.book_id] = true
  end
  for _i, book in ipairs(self.outcome) do
    left[book.book_id] = left[book.book_id] or book.failed > 0
  end
  local all, sent = 0, 0
  for _id, waits in pairs(left) do
    all, sent = all + 1, sent + (waits and 0 or 1)
  end
  return _.plural(all, "Sent %2 of %1 book", "Sent %2 of %1 books", sent)
end

function SyncResult:interrupted()
  local waiting, width = self.waiting, self.width
  local rows = {}
  local waits, partly = self:waitingRows(waiting)
  for _i, book in ipairs(self.books) do
    if not partly[book.book_id] then
      table.insert(rows, { title = book.title or _("Untitled"), value = _("sent"),
        sub = sentDetail(book) or CardDraft.STATUS_NAME[book.status_id] })
    end
  end
  for _i, row in ipairs(waits) do
    table.insert(rows, row)
  end
  -- A refused record is neither sent nor in the queue until the next run retries it.
  local body = { Plate.head({ kicker = self:kicker(), sub = self:reason(), headline = self:sentOfAll() }, width) }
  if #rows > 0 then
    table.insert(body, Plate.rule(width))
    table.insert(body, Plate.rows(rows, width, { numbered = true }))
  end
  if #waiting.books > 0 then
    table.insert(body, Plate.notice(_.plural(#waiting.books,
      "%1 book did not go out in full. Its reading is on the reader and goes next time, without repeats.",
      "%1 books did not go out in full. Their reading is on the reader and goes next time, without repeats."),
      width))
  end
  return body
end

function SyncResult:showAll()
  local items = {}
  for _i, book in ipairs(self.books) do
    table.insert(items, { text = book.title or _("Untitled"), mandatory = sentValue(book) })
  end
  UIManager:show(Page.list { title = _("All books"), subtitle = _.plural(#items, "%1 book", "%1 books"),
    items = items })
end

function SyncResult:buttons(case)
  local row = { { text = _("Close"), callback = self.on_close } }
  if case == "huge" then
    table.insert(row, { text = _("All books"), callback = function() self:showAll() end })
  end
  if #self.attention > 0 then
    table.insert(row, { text = T(_("Needs attention (%1)"), #self.attention), primary = true,
      callback = self.on_attention })
  end
  return { row }
end

-- o: store, result (the engine's, with run_id), wifi ("off" by the plugin, "on" as before), stopped, on_close,
-- on_attention.
function SyncResult.page(o)
  local started = Log.now()
  local self = setmetatable(o, { __index = SyncResult })
  local run_id = o.result.run_id
  self.outcome = run_id and o.store:runOutcome(run_id) or {}
  self.info = run_id and o.store:runInfo(run_id) or {}
  self.attention = o.store:attention()
  self.books, self.width = SyncResult.sentBooks(self.outcome), Plate.width()
  local conflicts = 0
  for _i, book in ipairs(self.attention) do
    conflicts = conflicts + (book.plan_state == "conflict" and 1 or 0)
  end
  local case = SyncResult.case(o.result, self.books, conflicts)
  self.waiting = case == "interrupted" and o.store:pendingSummary() or nil
  local data_ms = Log.since(started)
  local page = Plate.page { title = _("Sync"), body = self[case](self), buttons = self:buttons(case),
    footer = Plate.footer(SyncResult.footerLines(o.result, o.wifi, o.store:newBookCount()), self.width),
    close_callback = o.on_close }
  local ms = Log.since(started)
  Log.event("sync_result", { run_id = run_id, case = case, books = #self.books, data_ms = data_ms,
    build_ms = ms - data_ms, ms = ms })
  return page
end

return SyncResult
