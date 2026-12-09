local UIManager = require("ui/uimanager")
local T = require("ffi/util").template

local _ = require("hardcoveroffline/lib/l10n")
local Log = require("hardcoveroffline/lib/debug_log")
local Plate = require("hardcoveroffline/lib/ui/plate")

-- «Waiting to send»: what the next sync sends, by book, without Wi-Fi. The sync result's list before it happens.
local Pending = {}

local function dateRange(first, last)
  return (first == last or not last) and _.date(first) or T(_("from %1 to %2"), _.date(first), _.date(last))
end

-- «7 reading days, rating, status · from 28.11 to 06.12»: only what waits; nil when nothing of these does.
local function bookDetail(book)
  local parts = {}
  if book.days > 0 then
    table.insert(parts, _.plural(book.days, "%1 reading day", "%1 reading days"))
  end
  if book.ratings > 0 then
    table.insert(parts, _("rating"))
  end
  if book.statuses > 0 then
    table.insert(parts, _("status"))
  end
  if book.quotes > 0 then
    table.insert(parts, _.plural(book.quotes, "quote", "quotes"))
  end
  local detail = parts[1] and table.concat(parts, ", ")
  return detail and book.days > 0 and detail .. " · " .. dateRange(book.first_day, book.last_day) or detail
end

function Pending.head(summary)
  local books = #summary.books
  return {
    kicker = summary.last_sync and T(_("Hardcover · last sync %1"), _.date(summary.last_sync))
      or _("Hardcover · never synced"),
    headline = summary.records == 0 and _("Nothing waits")
      or _.plural(books, "%1 book", "%1 books") .. ", " .. _.plural(summary.records, "%1 record", "%1 records"),
    sub = summary.records > 0 and _("Everything is kept on the reader, nothing gets lost.") or nil,
  }
end

-- o: store, current_book_id (the open document's book, its row opens the book page), open_book, sync.
function Pending.show(o)
  local started = Log.now()
  local summary, width = o.store:pendingSummary(), Plate.width()
  local data_ms = Log.since(started)
  local body, rows = { Plate.head(Pending.head(summary), width) }, {}
  for _i, book in ipairs(summary.books) do
    table.insert(rows, { title = book.title or _("Untitled"), sub = bookDetail(book),
      value = _.plural(book.records, "%1 record", "%1 records"),
      callback = book.book_id == o.current_book_id and o.open_book or nil })
  end
  if #rows > 0 then
    table.insert(body, Plate.rule(width))
    table.insert(body, Plate.rows(rows, width, { numbered = true }))
  end
  local page
  page = Plate.page { title = _("Waiting to send"), body = body,
    buttons = { {
      { text = _("Close"), callback = function() page:onClose() end },
      { text = _("Sync now"), primary = true, callback = function()
        UIManager:close(page, "full")
        o.sync()
      end },
    } } }
  local ms = Log.since(started)
  Log.event("pending_page", { books = #summary.books, records = summary.records, data_ms = data_ms,
    build_ms = ms - data_ms, ms = ms })
  UIManager:show(page, "full")
  return page
end

return Pending
