local UIManager = require("ui/uimanager")
local T = require("ffi/util").template

local _ = require("hardcoveroffline/lib/l10n")
local Plate = require("hardcoveroffline/lib/ui/plate")

local DAY = 24 * 3600

-- «Waiting to send»: what the next sync sends, by book, without Wi-Fi. The sync result's list before it happens.
local Pending = {}

-- «7 days, 28.11 – 06.12 · 2 without a new page»; nil for a book with only a status or a rating waiting.
local function bookDetail(book)
  local parts = {}
  if book.days > 0 then
    table.insert(parts, _.plural(book.days, "%1 day", "%1 days") .. ", " .. Plate.dayRange(book.first_day, book.last_day))
  end
  if book.flat_days > 0 then
    table.insert(parts, T(_("%1 without a new page"), book.flat_days))
  end
  return parts[1] and table.concat(parts, " · ")
end

function Pending.head(summary)
  local books = 0
  for _i, book in ipairs(summary.books) do
    books = books + (book.records > 0 and 1 or 0)
  end
  local since = summary.last_sync and math.floor((os.time() - summary.last_sync) / DAY) or 0
  return {
    kicker = summary.last_sync and T(_("Hardcover · last sync %1"), _.date(summary.last_sync))
      or _("Hardcover · never synced"),
    headline = summary.records == 0 and _("Nothing waits")
      or _.plural(books, "%1 book", "%1 books") .. ", " .. _.plural(summary.records, "%1 record", "%1 records"),
    sub = since > 0 and _.plural(since, "%1 day on the reader since then", "%1 days on the reader since then") or nil,
  }
end

-- o: store, current_book_id (the open document's book, its row opens the book page), open_book, sync.
function Pending.show(o)
  local summary, width = o.store:pendingSummary(), Plate.width()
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
  local flat = summary.flat_days > 0 and { _.plural(summary.flat_days, "%1 day without a new page will not be sent.",
    "%1 days without a new page will not be sent.") } or {}
  local page
  page = Plate.page { title = _("Waiting to send"), body = body, footer = Plate.footer(flat, width),
    buttons = { {
      { text = _("Close"), callback = function() page:onClose() end },
      { text = _("Sync now"), primary = true, callback = function()
        UIManager:close(page, "full")
        o.sync()
      end },
    } } }
  UIManager:show(page, "full")
  return page
end

return Pending
