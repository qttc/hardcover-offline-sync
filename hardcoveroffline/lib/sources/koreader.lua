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

-- Days recorded before the derived day: statistics may have grown the derived day itself.
local function recordedDays(link)
  local days = {}
  for _, action in ipairs(link and link.derived_day and Store:recordedDays(link.id, link.derived_day) or {}) do
    local payload = action.payload
    table.insert(days, { date = action.key:sub(#"day:1:" + 1), pct = payload.pct, page = payload.page,
      total_pages = payload.total_pages, seconds = payload.seconds, last_at = action.occurred_at })
  end
  return days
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

-- The open book's current session stays in memory until insertDB flushes it.
function KoreaderSource.flushStatistics(ui)
  if ui and ui.statistics then
    ui.statistics:insertDB()
  end
end

-- Days of the book from the journal and statistics, nothing written: a linked book reads statistics only from its
-- last recorded day on, earlier days are already day actions. Also the book and its link.
local function readDays(md5)
  local book = Store:bookByMd5(md5)
  local link = book and Store:activeLink(book.id)
  local days = recordedDays(link)
  local since = link and link.derived_day and midnight(link.derived_day)
  local new_days = KoreaderSource.aggregateDays(StatisticsDb:pageRows(md5, since), days[#days])
  return days, new_days, book, link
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
  local days = md5 and append(readDays(md5)) or {}
  if #days == 0 then
    return false
  end
  local seconds = 0
  for _, day in ipairs(days) do
    seconds = seconds + day.seconds
  end
  return { pct = days[#days].pct, days = #days, first = days[1], last = days[#days], seconds = seconds }
end

-- Every reading day of the book, recorded as day actions for a linked book.
-- Pass ui only for the open book, its session is flushed first.
-- Second result: the days settled flat, nil when nothing was recorded.
function KoreaderSource:deriveDays(md5, ui)
  self.flushStatistics(ui)
  local days, new_days, book, link = readDays(md5)
  local flat
  if link and #new_days > 0 then
    recordDays(book.id, link.id, new_days)
    flat = FlatDays.settle(Store, book.id)
  end
  return append(days, new_days), flat
end

return KoreaderSource
