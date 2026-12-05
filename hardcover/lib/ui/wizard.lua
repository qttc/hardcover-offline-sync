local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")

local HARDCOVER = require("hardcover/lib/constants/hardcover")
local BookCard = require("hardcover/lib/ui/book_card")
local CardDraft = require("hardcover/lib/ui/card_draft")
local Page = require("hardcover/lib/ui/page")

local STATUS = HARDCOVER.STATUS
local CURSOR = "wizard_cursor"

local Wizard = {}
Wizard.__index = Wizard

function Wizard:new(o)
  return setmetatable(o or {}, self)
end

-- Rows are plan items joined with their book; the card and the matcher address a book by id.
local function reviewBooks(store)
  local books = store:reviewItems()
  for _, book in ipairs(books) do
    book.id = book.book_id
  end
  return books
end

local function onlyIds(books, ids)
  local wanted, result = {}, {}
  for _, id in ipairs(ids) do
    wanted[id] = true
  end
  for _, book in ipairs(books) do
    if wanted[book.id] then
      table.insert(result, book)
    end
  end
  return result
end

-- The matcher accepts ISBN matches suggested as Read on its own (isbn_auto_accept), they leave the review list.
-- With on_nothing_new the wizard is the first step of a sync: it shows only new books and hands over to the
-- sending when there are none.
function Wizard:show(on_nothing_new)
  local info = InfoMessage:new { text = "Ищем совпадения на Hardcover…" }
  UIManager:show(info)
  UIManager:forceRePaint()
  self.planner:build()
  local new_ids = {}
  for _, book in ipairs(reviewBooks(self.store)) do
    if book.state == "new" then
      table.insert(new_ids, book.id)
    end
  end
  if #new_ids > 0 then
    self.auto_count = self.matcher:matchAll(new_ids).accepted
  end
  self.books = reviewBooks(self.store)
  self.first_run = not self.store:hasSuccessfulRun()
  if on_nothing_new then
    self.books = onlyIds(self.books, new_ids)
  end
  UIManager:close(info)
  if #self.books > 0 then
    self:resume()
  elseif on_nothing_new then
    on_nothing_new()
  else
    UIManager:show(InfoMessage:new { text = "Новых книг нет: всё уже разобрано." })
  end
end

function Wizard:resume()
  local cursor = tonumber(self.store:meta(CURSOR))
  for i, book in ipairs(self.books) do
    if book.id == cursor then
      return self:showCard(i)
    end
  end
  self:showStart()
end

-- Screens replace each other: the new one gets the only full refresh, the old one closes without its own.
function Wizard:switchTo(widget)
  local old = self.current
  self.current = widget
  UIManager:show(widget, "full")
  if old then
    UIManager:close(old)
  end
end

function Wizard:close()
  local current = self.current
  self.current = nil
  if current then
    UIManager:close(current)
  end
end

function Wizard:startCounts()
  local counts = { status = {}, method = {} }
  for _, book in ipairs(self.books) do
    local draft = CardDraft.load(self.store, book)
    local status, method = draft.status or 0, draft.link and draft.link.method or "none"
    counts.status[status] = (counts.status[status] or 0) + 1
    counts.method[method] = (counts.method[method] or 0) + 1
  end
  return counts
end

function Wizard:showStart()
  local width, counts = Page.contentWidth(), self:startCounts()
  local function count(t, key) return t[key] or 0 end
  local body = {
    Page.paragraph(#self.books .. " книг с историей чтения в KOReader", width, "tfont", true),
    Page.paragraph("Пройдём по каждой: совпадение на Hardcover, статус, даты, оценка. "
      .. "В конце всё уйдёт одной пачкой.", width),
    Page.paragraph(string.format("Прочитано: %d\nБрошено: %d\nЧитаю сейчас: %d", count(counts.status,
      STATUS.FINISHED), count(counts.status, STATUS.DNF), count(counts.status, STATUS.READING)), width, "cfont"),
    Page.paragraph(string.format("Совпадение по ISBN: %d\nПривязаны в старом плагине – проверить: %d\n"
      .. "По названию – нужно подтвердить: %d\nБез совпадения: %d", count(counts.method, "isbn"),
      count(counts.method, "legacy"), count(counts.method, "title"), count(counts.method, "none")), width, "cfont"),
    Page.paragraph(string.format("Принято по ISBN без вопросов: %d. Книги, которые на Hardcover уже в том же "
      .. "состоянии, мастер пропускает.", self.auto_count or 0), width),
  }
  self:switchTo(Page:new { title = self.first_run and "Первая синхронизация" or "Новые книги", subtitle = "Hardcover",
    body = body,
    close_callback = function() self:close() end,
    buttons = { {
      { text = "Позже", callback = function() self:close() end },
      { text = "Начать", callback = function() self:showCard(1) end },
    } } })
end

function Wizard:advance(i)
  if i < #self.books then
    self:showCard(i + 1)
  else
    self:showSummary()
  end
end

function Wizard:showCard(i)
  local book = self.books[i]
  self.store:meta(CURSOR, book.id)
  self:switchTo(BookCard:new { store = self.store, matcher = self.matcher, book = book, index = i,
    total = #self.books, next_text = i == #self.books and "К сводке" or nil,
    close_callback = function() self:close() end,
    on_prev = function() self:showCard(i - 1) end,
    on_skip = function(card)
      card.draft.item.state = "skipped"
      CardDraft.save(self.store, card.draft)
      self:advance(i)
    end,
    on_next = function(card)
      self.planner:decide(book.id, CardDraft.decision(card.draft))
      self:advance(i)
    end })
end

local function summaryLine(draft)
  local state = draft.item.state
  if state == "skipped" then
    return "пропущена"
  elseif state ~= "decided" then
    return "не решено"
  end
  local dates = CardDraft.formatDate(draft.started_at)
  if draft.status == STATUS.FINISHED then
    dates = dates .. "-" .. CardDraft.formatDate(draft.finished_at)
  end
  return (CardDraft.STATUS_NAME[draft.status] or "") .. " · " .. dates
    .. (draft.rating and " · " .. CardDraft.formatRating(draft.rating) or "")
end

function Wizard:summaryItems()
  local items, ready, rated = {}, 0, 0
  for i, book in ipairs(self.books) do
    local draft = CardDraft.load(self.store, book)
    local decided = draft.item.state == "decided"
    ready = ready + (decided and 1 or 0)
    rated = rated + (decided and draft.rating and 1 or 0)
    table.insert(items, { text = book.title, mandatory = summaryLine(draft), dim = not decided,
      callback = function() self:showCard(i) end })
  end
  local auto = self.auto_count or 0
  table.insert(items, 1, { text = "Отправить", bold = true, callback = function() self:send() end,
    mandatory = string.format("%d книг", ready + auto) })
  return items, string.format("Книг %d из %d · оценок %d · по ISBN без вопросов %d", ready, #self.books, rated, auto)
end

function Wizard:showSummary()
  local items, subtitle = self:summaryItems()
  self:switchTo(Page.list { title = "Сводка", subtitle = subtitle, items = items,
    close_callback = function() self.current = nil end })
end

function Wizard:send()
  self.store:meta(CURSOR, "")
  self:close()
  require("hardcover/lib/ui/sync_progress"):new { store = self.store, planner = self.planner, engine = self.engine,
    matcher = self.matcher }:confirmAndRun()
end

return Wizard
