local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local T = require("ffi/util").template

local _ = require("hardcoveroffline/lib/l10n")
local CardDraft = require("hardcoveroffline/lib/ui/card_draft")
local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")
local Page = require("hardcoveroffline/lib/ui/page")
local Plate = require("hardcoveroffline/lib/ui/plate")

local STATUS = HARDCOVER.STATUS
local FEW, LATELY, DAY = 7, 3, 24 * 3600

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

-- Only the lines that say something: a count of 0 is left out.
function SyncResult.footerLines(result, wifi_off)
  local lines = {}
  if result.flat > 0 then
    table.insert(lines, _.plural(result.flat, "%1 day without a new page was left out.",
      "%1 days without a new page were left out."))
  end
  if result.skipped > 0 then
    table.insert(lines, _.plural(result.skipped, "%1 record was already on Hardcover.",
      "%1 records were already on Hardcover."))
  end
  if wifi_off then
    table.insert(lines, _("Wi-Fi was turned on for the sync and is off again."))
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
  return book.days > 0 and _.plural(book.days, "%1 day", "%1 days") or _.plural(book.sent, "%1 record", "%1 records")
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
  local records = 0
  for _i, book in ipairs(books) do
    records = records + book.sent
  end
  return _.plural(#books, "%1 book", "%1 books") .. ", " .. _.plural(records, "%1 record", "%1 records")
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

-- «page 187 of 497 · +14 pages»: the tick on the bar is the page the last sync sent.
local function stage(book, width)
  local column = VerticalGroup:new { Plate.space(24),
    Plate.text(book.title or _("Untitled"), 25, width, "bold", "center") }
  if book.authors then
    table.insert(column, Plate.text(book.authors, 17, width, "italic", "center"))
  end
  if book.pages and book.edition_pages then
    local before = book.pages_before or 0
    local caption = T(_("page %1 of %2"), book.pages, book.edition_pages)
    if book.pages > before then
      caption = caption .. " · " .. _.plural(book.pages - before, "+%1 page", "+%1 pages")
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
  local headline = book.days > 0 and book.days == book.sent
    and _.plural(book.days, "%1 day delivered", "%1 days delivered")
    or _.plural(book.sent, "%1 record delivered", "%1 records delivered")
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
  local width, groups, first, last = self.width, { [STATUS.FINISHED] = {}, [STATUS.DNF] = {}, reading = {} }
  for _i, book in ipairs(self.books) do
    table.insert(groups[book.status_id] or groups.reading, book)
    first = book.first_day and (not first or book.first_day < first) and book.first_day or first
    last = book.last_day and (not last or book.last_day > last) and book.last_day or last
  end
  local minutes = math.max(1, math.floor(((self.info.finished_at or 0) - (self.info.started_at or 0)) / 60 + 0.5))
  local sent = T(_("sent in %1 min"), minutes)
  local finished, reading = groups[STATUS.FINISHED], groups.reading
  local body = { Plate.head({ kicker = self:kicker(), headline = totals(self.books),
    sub = first and T(_("reading %1, %2"), Plate.dayRange(first, last), sent) or sent }, width),
    Plate.rule(width),
    Plate.tally({ { #finished, _("read") }, { #reading, _("reading") }, { #groups[STATUS.DNF], _("abandoned") } }, width) }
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
    if book.records > 0 then
      local done = sent[book.book_id] and sent[book.book_id].sent or 0
      partly[book.book_id] = done > 0
      table.insert(rows, { title = book.title or _("Untitled"),
        value = done > 0 and T(_("%1 of %2"), done, done + book.records) or _("waits"),
        sub = book.days > 0 and _.plural(book.days, "%1 day waits", "%1 days wait")
          or _.plural(book.records, "%1 record waits", "%1 records wait") })
    end
  end
  for _i, book in ipairs(self.attention) do
    if book.plan_state == "conflict" then
      table.insert(rows, { title = book.title or _("Untitled"), value = _("differs"),
        sub = _("Hardcover has another status: choose in Needs attention") })
    end
  end
  return rows, partly
end

function SyncResult:reason()
  local result = self.result
  if self.stopped then
    return _("stopped, the rest waits on the reader")
  elseif result.errors[1] then
    return result.errors[1].message
  end
  return result.interrupted and _("the connection dropped, the rest waits on the reader") or nil
end

function SyncResult:interrupted()
  local waiting, width = self.store:pendingSummary(), self.width
  local sent, rows = self.result.sent, {}
  local waits, partly = self:waitingRows(waiting)
  for _i, book in ipairs(self.books) do
    if not partly[book.book_id] then
      table.insert(rows, { title = book.title or _("Untitled"), value = _("sent"),
        sub = sentDetail(book) or sentValue(book) })
    end
  end
  for _i, row in ipairs(waits) do
    table.insert(rows, row)
  end
  -- A refused record is neither sent nor in the queue until the next run retries it.
  local body = { Plate.head({ kicker = self:kicker(), sub = self:reason(),
    headline = T(_("%1 of %2 records"), sent, sent + waiting.records + self.result.failed) }, width) }
  if #rows > 0 then
    table.insert(body, Plate.rule(width))
    table.insert(body, Plate.rows(rows, width, { numbered = true }))
  end
  if waiting.records > 0 then
    table.insert(body, Plate.notice(_.plural(waiting.records,
      "The %1 record that did not go out stays in the journal and goes with the next sync. Nothing is sent twice.",
      "The %1 records that did not go out stay in the journal and go with the next sync. Nothing is sent twice."),
      width))
  end
  return body
end

function SyncResult:showAll()
  local items = {}
  for _i, book in ipairs(self.books) do
    table.insert(items, { text = book.title or _("Untitled"), mandatory = sentValue(book), callback = function() end })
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

-- o: store, result (the engine's, with run_id), wifi_off, stopped, on_close, on_attention.
function SyncResult.page(o)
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
  return Plate.page { title = _("Sync"), body = self[case](self), buttons = self:buttons(case),
    footer = Plate.footer(SyncResult.footerLines(o.result, o.wifi_off), self.width), close_callback = o.on_close }
end

return SyncResult
