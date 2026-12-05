local UIManager = require("ui/uimanager")

local BookCard = require("hardcover/lib/ui/book_card")
local CardDraft = require("hardcover/lib/ui/card_draft")
local Page = require("hardcover/lib/ui/page")

local REASON = {
  unlinked = "нет совпадения",
  needs_confirm = "не подтверждено",
  no_pages = "нет числа страниц",
  conflict = "расходится с Hardcover",
  error = "ошибка",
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
    table.insert(items, { text = "Синхронизировать", bold = true, callback = function() self:sync() end })
  end
  for _, book in ipairs(rows) do
    table.insert(items, { text = book.title or "Без названия",
      mandatory = book.has_failed == 1 and "ошибка отправки" or REASON[book.plan_state],
      callback = function() self:openCard(book) end })
  end
  return items, string.format("%d книг", #rows)
end

function Attention:show()
  local items, subtitle = self:items()
  self.menu = Page.list { title = "Требует внимания", subtitle = subtitle, items = items,
    close_callback = function() self.menu = nil end }
  UIManager:show(self.menu)
end

function Attention:openCard(book)
  UIManager:show(BookCard:new { store = self.store, matcher = self.matcher, book = book, next_text = "Сохранить",
    on_next = function(card)
      self.planner:decide(book.id, CardDraft.decision(card.draft))
      UIManager:close(card)
      self:refresh()
    end }, "full")
end

function Attention:refresh()
  if self.menu then
    local items, subtitle = self:items()
    self.menu:switchItemTable(nil, items, nil, nil, subtitle)
  end
end

function Attention:sync()
  UIManager:close(self.menu)
  self.menu = nil
  require("hardcover/lib/ui/sync_progress"):new { store = self.store, planner = self.planner, engine = self.engine,
    matcher = self.matcher }:confirmAndRun()
end

return Attention
