local FrameContainer = require("ui/widget/container/framecontainer")
local Size = require("ui/size")
local UIManager = require("ui/uimanager")
local T = require("ffi/util").template

local _ = require("hardcoveroffline/lib/l10n")
local Page = require("hardcoveroffline/lib/ui/page")
local SettingRow = require("hardcoveroffline/lib/ui/setting_row")

-- «Waiting to send»: what the next sync sends, by book, without Wi-Fi.
local Pending = {}

local function summaryBox(summary, width)
  local books = 0
  for _i, book in ipairs(summary.books) do
    books = books + (book.records > 0 and 1 or 0)
  end
  local lines = { T(_("Records: %1"), summary.records), T(_("Books: %1"), books) }
  if summary.flat_days > 0 then
    table.insert(lines, T(_("Days without a new page, will not be sent: %1"), summary.flat_days))
  end
  local inset = 2 * (Size.border.thin + Size.padding.large)
  return FrameContainer:new { bordersize = Size.border.thin, padding = Size.padding.large,
    margin = Size.padding.large, Page.paragraph(table.concat(lines, "\n"), width - inset - 2 * Size.padding.large) }
end

-- «7 days, 28.11 – 06.12 · 2 without a new page»; nil for a book with only a status or a rating waiting.
local function bookDetail(book)
  local parts = {}
  if book.days > 0 then
    local range = book.first_day == book.last_day and _.date(book.first_day)
      or _.date(book.first_day) .. " – " .. _.date(book.last_day)
    table.insert(parts, _.plural(book.days, "%1 day", "%1 days") .. ", " .. range)
  end
  if book.flat_days > 0 then
    table.insert(parts, T(_("%1 without a new page"), book.flat_days))
  end
  return parts[1] and table.concat(parts, " · ")
end

-- o: store, current_book_id (the open document's book, its row opens the book page), open_book, sync.
function Pending.show(o)
  local summary, width = o.store:pendingSummary(), Page.fullWidth()
  local body = { summaryBox(summary, width) }
  for _i, book in ipairs(summary.books) do
    local current = book.book_id == o.current_book_id
    table.insert(body, SettingRow:new { width = width, label = book.title or _("Untitled"), detail = bookDetail(book),
      value = _.plural(book.records, "%1 record", "%1 records"), mark = current and "chooser" or nil,
      callback = current and o.open_book or nil })
  end
  local page
  page = Page:new { title = _("Waiting to send"), title_align = "left", padding = 0, spacing = 0, body = body,
    subtitle = summary.last_sync and T(_("last sync %1"), _.date(summary.last_sync)) or _("never synced"),
    buttons = { {
      { text = _("Close"), callback = function() page:onClose() end },
      { text = _("Sync now"), callback = function()
        UIManager:close(page, "full")
        o.sync()
      end },
    } } }
  UIManager:show(page, "full")
end

return Pending
