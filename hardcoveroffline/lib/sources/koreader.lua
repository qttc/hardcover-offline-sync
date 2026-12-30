local DataStorage = require("datastorage")
local DocSettings = require("docsettings")
local ReadHistory = require("readhistory")

local Book = require("hardcoveroffline/lib/book")
local FlatDays = require("hardcoveroffline/lib/sync/flat_days")
local StatisticsDb = require("hardcoveroffline/lib/sources/statistics_db")
local Store = require("hardcoveroffline/lib/store")

local KoreaderSource = {}

-- Statistics know books only by md5, sidecars only by file path: the history links the two.
local function sidecarsByMd5()
  local sidecars = {}
  for _, item in ipairs(ReadHistory.hist) do
    if DocSettings:hasSidecarFile(item.file) then
      local doc_settings = DocSettings:open(item.file)
      local md5 = doc_settings:readSetting("partial_md5_checksum")
      if md5 then
        local summary = doc_settings:readSetting("summary") or {}
        local doc_props = doc_settings:readSetting("doc_props") or {}
        sidecars[md5] = { file = item.file, status = summary.status, identifiers = doc_props.identifiers }
      end
    end
  end
  return sidecars
end

-- KOReader opens its own quickstart guide on first start; it is not the user's reading.
local function isKoreaderDoc(title, file)
  local help_dir = DataStorage:getDataDir() .. "/help/"
  return (title or ""):find("^KOReader Quickstart Guide") ~= nil
    or file ~= nil and file:sub(1, #help_dir) == help_dir
end

local function storeBook(row, sidecar)
  local identifiers = Book:parseIdentifiers(sidecar.identifiers)
  local book = {
    md5 = row.md5,
    source = "ko",
    title = row.title,
    authors = row.authors,
    isbn = identifiers.isbn_13 or identifiers.isbn_10,
    file_path = sidecar.file,
    last_open = row.last_open,
    pages = row.pages,
    status = sidecar.status,
  }
  book.id = Store:upsertBook(book)
  return book
end

-- Books read in KOReader that the wizard has not seen yet, counted offline for the menu: their days reach the
-- journal only after the wizard links them, so the record count alone would say nothing waits.
function KoreaderSource:newBookCount()
  local settled, count = Store:settledMd5s(), 0
  for _, row in ipairs(StatisticsDb:books()) do
    if not settled[row.md5] and not isKoreaderDoc(row.title) then
      count = count + 1
    end
  end
  return count
end

function KoreaderSource:scanBooks()
  local sidecars = sidecarsByMd5()
  local books = {}
  Store:transaction(function()
    for _, row in ipairs(StatisticsDb:books()) do
      local sidecar = sidecars[row.md5] or {}
      if not isKoreaderDoc(row.title, sidecar.file) then
        table.insert(books, storeBook(row, sidecar))
      end
    end
  end)
  return books
end

-- Rows are ordered by start_time. The share is taken per row: total_pages of fb2 changes with the font.
-- A day keeps the highest share reached so far, so paging back does not lower progress; previous is the last
-- day already known, the progress starts from it.
function KoreaderSource.aggregateDays(rows, previous)
  local days = {}
  local day = previous
  for _, row in ipairs(rows) do
    if not day or day.date ~= row.day then
      day = { date = row.day, seconds = 0, pct = day and day.pct or 0, page = day and day.page,
              total_pages = day and day.total_pages, first_at = row.first_time or row.start_time }
      table.insert(days, day)
    end
    local pct = row.total_pages > 0 and math.min(1, row.page / row.total_pages) or 0
    if pct > day.pct then
      day.pct, day.page, day.total_pages = pct, row.page, row.total_pages
    end
    day.seconds = day.seconds + row.duration
    day.last_at = row.start_time
  end
  return days
end

local function midnight(date)
  local year, month, day = date:match("^(%d+)-(%d+)-(%d+)$")
  return os.time({ year = tonumber(year), month = tonumber(month), day = tonumber(day), hour = 0 })
end

-- Days recorded before the derived day; the derived day's own record comes second, statistics may have grown it.
local function recordedDays(link)
  local days = {}
  for _, action in ipairs(link and link.derived_day and Store:recordedDays(link.id, link.derived_day) or {}) do
    local payload = action.payload
    table.insert(days, { date = action.key:sub(#"day:1:" + 1), pct = payload.pct, page = payload.page,
      total_pages = payload.total_pages, seconds = payload.seconds, last_at = action.occurred_at })
  end
  if days[1] and days[#days].date == link.derived_day then
    return days, table.remove(days)
  end
  return days
end

-- Statistics hold nothing new since the last record: the derived day read again is the day recorded.
local function unchanged(new_days, derived)
  local day = new_days[1]
  return #new_days == 1 and derived ~= nil and day.date == derived.date and day.last_at == derived.last_at
    and day.seconds == derived.seconds and day.page == derived.page and day.total_pages == derived.total_pages
end

local function recordDays(book_id, link_id, days)
  Store:transaction(function()
    for _, day in ipairs(days) do
      Store:upsertAction({
        book_id = book_id,
        link_id = link_id,
        type = "day",
        key = "day:1:" .. day.date,
        payload = { pct = day.pct, page = day.page, total_pages = day.total_pages, seconds = day.seconds },
        occurred_at = day.last_at,
        source = "ko",
      })
    end
    Store:setDerivedDay(link_id, days[#days].date)
  end)
end

-- Page times with a duration not in the database yet; a duration of 0 is the page open now, insertDB skips it too.
-- A page_stat of another shape counts as unsaved.
local function hasUnsaved(statistics)
  if type(statistics.page_stat) ~= "table" then
    return true
  end
  for _, times in pairs(statistics.page_stat) do
    for _, entry in ipairs(times) do
      if type(entry) ~= "table" or tonumber(entry[2]) ~= 0 then
        return true
      end
    end
  end
  return false
end

-- The open book's current session stays in memory until insertDB flushes it. insertDB writes the book row
-- (commits on the reader's flash) even with nothing to insert, so a session already saved is not flushed again.
function KoreaderSource.flushStatistics(ui)
  local statistics = ui and ui.statistics
  if statistics and hasUnsaved(statistics) then
    statistics:insertDB()
  end
end

-- Days of the book from the journal and statistics, nothing written: a linked book reads statistics only from its
-- last recorded day on, earlier days are already day actions. Also the book, its link and the derived day's record.
local function readDays(md5)
  local book = Store:bookByMd5(md5)
  local link = book and Store:activeLink(book.id)
  local days, derived = recordedDays(link)
  local since = link and link.derived_day and midnight(link.derived_day)
  local new_days = KoreaderSource.aggregateDays(StatisticsDb:pageRows(md5, since), days[#days])
  return days, new_days, book, link, derived
end

local function append(days, more)
  for _, day in ipairs(more) do
    table.insert(days, day)
  end
  return days
end

-- What the book's days hold: share read, reading days, the first and last of them, seconds read; false without
-- any reading. Days before the last recorded one have no first_at: the first day is told by its date.
function KoreaderSource.readingStats(md5)
  if not md5 then
    return false
  end
  local recorded, new_days = readDays(md5)
  local days = append(recorded, new_days)
  if #days == 0 then
    return false
  end
  local seconds = 0
  for _, day in ipairs(days) do
    seconds = seconds + day.seconds
  end
  return { pct = days[#days].pct, days = #days, first = days[1], last = days[#days], seconds = seconds }
end

-- Every reading day of the book, recorded as day actions for a linked book; nothing is written when statistics
-- hold nothing new. Pass ui only for the open book, its session is flushed first.
-- Second result: the days settled flat, nil when nothing was recorded.
function KoreaderSource:deriveDays(md5, ui)
  self.flushStatistics(ui)
  local days, new_days, book, link, derived = readDays(md5)
  local flat
  if link and #new_days > 0 and not unchanged(new_days, derived) then
    recordDays(book.id, link.id, new_days)
    flat = FlatDays.settle(Store, book.id)
  end
  return append(days, new_days), flat
end

return KoreaderSource
