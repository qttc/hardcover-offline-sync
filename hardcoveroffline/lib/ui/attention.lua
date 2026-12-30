local UIManager = require("ui/uimanager")

local AutoWifi = require("hardcoveroffline/lib/auto_wifi")
local _ = require("hardcoveroffline/lib/l10n")
local BookCard = require("hardcoveroffline/lib/ui/book_card")
local Page = require("hardcoveroffline/lib/ui/page")

local REASON = {
  unlinked = _("no match"),
  needs_confirm = _("not confirmed"),
  no_pages = _("no page count"),
  conflict = _("differs from Hardcover"),
  error = _("error"),
}

local Attention = {}
Attention.__index = Attention

function Attention:new(o)
  return setmetatable(o or {}, self)
end

function Attention:items()
  local rows = self.store:attention()
  local items = {}
  if self.engine:hasPending() then
    table.insert(items, { text = _("Sync now"), bold = true, callback = function() self:sync() end })
  end
  for _i, book in ipairs(rows) do
    table.insert(items, { text = book.title or _("Untitled"),
      mandatory = book.has_failed == 1 and _("send error") or REASON[book.plan_state],
      callback = function() self:openCard(book) end })
  end
  return items, _.plural(#rows, "%1 book", "%1 books")
end

function Attention:show()
  local items, subtitle = self:items()
  self.menu = Page.list { title = _("Needs attention"), subtitle = subtitle, items = items,
    close_callback = function()
      self.menu = nil
      AutoWifi.releaseAfterRepaint()
    end }
  UIManager:show(self.menu)
end

function Attention:openCard(book)
  BookCard.open(self, book, function() self:refresh() end)
end

function Attention:refresh()
  if self.menu then
    local items, subtitle = self:items()
    self.menu:switchItemTable(nil, items, nil, nil, subtitle)
  end
end

function Attention:sync()
  UIManager:close(self.menu, "full")
  self.menu = nil
  require("hardcoveroffline/lib/ui/sync_progress"):new { store = self.store, planner = self.planner, engine = self.engine,
    matcher = self.matcher }:confirmAndRun()
end

return Attention
