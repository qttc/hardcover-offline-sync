local DocSettings = require("docsettings")
local ReadHistory = require("readhistory")

local Book = require("hardcover/lib/book")
local StatisticsDb = require("hardcover/lib/sources/statistics_db")
local Store = require("hardcover/lib/store")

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

function KoreaderSource:scanBooks()
  local sidecars = sidecarsByMd5()
  local books = {}
  Store:transaction(function()
    for _, row in ipairs(StatisticsDb:books()) do
      local sidecar = sidecars[row.md5] or {}
      local identifiers = Book:parseIdentifiers(sidecar.identifiers)
      local book = {
        md5 = row.md5,
        source = "ko",
        title = row.title,
        authors = row.authors,
        isbn = identifiers.isbn_13 or identifiers.isbn_10,
        file_path = sidecar.file,
        last_open = row.last_open,
        status = sidecar.status,
      }
      book.id = Store:upsertBook(book)
      table.insert(books, book)
    end
  end)
  return books
end

-- Rows are ordered by start_time. The share is taken per row: total_pages of fb2 changes with the font.
-- A day keeps the highest share reached so far, so paging back does not lower progress.
function KoreaderSource.aggregateDays(rows)
  local days = {}
  local day
  for _, row in ipairs(rows) do
    if not day or day.date ~= row.day then
      day = { date = row.day, seconds = 0, pct = day and day.pct or 0,
              page = day and day.page, total_pages = day and day.total_pages }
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

local function recordDays(md5, days)
  local book = Store:bookByMd5(md5)
  local link = book and Store:activeLink(book.id)
  if not link then
    return
  end
  Store:transaction(function()
    for _, day in ipairs(days) do
      Store:upsertAction({
        book_id = book.id,
        link_id = link.id,
        type = "day",
        key = "day:1:" .. day.date,
        payload = { pct = day.pct, page = day.page, total_pages = day.total_pages, seconds = day.seconds },
        occurred_at = day.last_at,
        source = "ko",
      })
    end
  end)
end

-- Pass ui only for the open book: its current session stays in memory until insertDB flushes it.
function KoreaderSource:deriveDays(md5, ui)
  if ui and ui.statistics then
    ui.statistics:insertDB()
  end
  local days = self.aggregateDays(StatisticsDb:pageRows(md5))
  recordDays(md5, days)
  return days
end

return KoreaderSource
