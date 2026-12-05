local InfoMessage = require("ui/widget/infomessage")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local T = require("ffi/util").template

local _ = require("hardcoveroffline/lib/l10n")
local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")
local BookCard = require("hardcoveroffline/lib/ui/book_card")
local CardDraft = require("hardcoveroffline/lib/ui/card_draft")
local Page = require("hardcoveroffline/lib/ui/page")
local SyncProgress = require("hardcoveroffline/lib/ui/sync_progress")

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
  for _i, book in ipairs(books) do
    book.id = book.book_id
  end
  return books
end

-- A book with no match from an earlier run waits in attention; one the matcher just looked up gets its card.
-- Linked books keep theirs: a legacy link is checked on the card before anything goes out.
local CARD_STATES = { new = true, matched = true, needs_confirm = true }

local function cardBooks(books, matched_ids)
  local just_matched, result = {}, {}
  for _i, id in ipairs(matched_ids) do
    just_matched[id] = true
  end
  for _i, book in ipairs(books) do
    if CARD_STATES[book.state] or just_matched[book.id] then
      table.insert(result, book)
    end
  end
  return result
end

-- The matcher accepts ISBN matches suggested as Read on its own (isbn_auto_accept), they leave the review list.
-- With on_nothing_new the wizard is the first step of a sync: it shows the books waiting for a card and hands over
-- to the sending when there are none. Planning and matching ask Hardcover, so they run inside Trapper.
function Wizard:show(on_nothing_new)
  Trapper:wrap(function() self:load(on_nothing_new) end)
end

function Wizard:load(on_nothing_new)
  local info = InfoMessage:new { text = _("Looking for matches on Hardcover…") }
  UIManager:show(info)
  UIManager:forceRePaint()
  local summary, err = self.planner:build()
  if not summary then
    UIManager:close(info)
    return SyncProgress.showError(err)
  end
  local unlinked_ids = {}
  for _i, book in ipairs(reviewBooks(self.store)) do
    -- A linked book keeps its link: the card shows it, the matcher is not asked again.
    if book.state == "new" and not self.store:activeLink(book.id) then
      table.insert(unlinked_ids, book.id)
    end
  end
  if #unlinked_ids > 0 then
    self.auto_count = self.matcher:matchAll(unlinked_ids).accepted
  end
  self.books = reviewBooks(self.store)
  self.first_run = not self.store:hasSuccessfulRun()
  if on_nothing_new then
    self.books = cardBooks(self.books, unlinked_ids)
  end
  UIManager:close(info)
  if #self.books > 0 then
    self:resume()
  elseif on_nothing_new then
    on_nothing_new()
  else
    UIManager:show(InfoMessage:new { text = _("No new books: everything is sorted out.") })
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
  for _i, book in ipairs(self.books) do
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
    Page.paragraph(T(_("%1 with reading history in KOReader"), _.plural(#self.books, "%1 book", "%1 books")),
      width, "tfont", true),
    Page.paragraph(_("We'll go through each one: match on Hardcover, status, dates, rating. At the end everything goes out in one batch."), width),
    Page.paragraph(T(_("Read: %1\nAbandoned: %2\nReading now: %3"), count(counts.status, STATUS.FINISHED),
      count(counts.status, STATUS.DNF), count(counts.status, STATUS.READING)), width, "cfont"),
    Page.paragraph(T(_("ISBN match: %1\nLinked in the old plugin – check: %2\nBy title – needs confirming: %3\nNo match: %4"),
      count(counts.method, "isbn"), count(counts.method, "legacy"), count(counts.method, "title"),
      count(counts.method, "none")), width, "cfont"),
    Page.paragraph(T(_("Accepted by ISBN without questions: %1. The wizard skips books that are already in the same state on Hardcover."),
      self.auto_count or 0), width),
  }
  self:switchTo(Page:new { title = self.first_run and _("First sync") or _("New books"), subtitle = "Hardcover",
    body = body,
    close_callback = function() self:close() end,
    buttons = { {
      { text = _("Later"), callback = function() self:close() end },
      { text = _("Start"), callback = function() self:showCard(1) end },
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
    total = #self.books, next_text = i == #self.books and _("To summary") or nil,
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
    return _("skipped")
  elseif state ~= "decided" then
    return _("undecided")
  end
  local dates = _.date(draft.started_at)
  if draft.status == STATUS.FINISHED then
    dates = dates .. "-" .. _.date(draft.finished_at)
  end
  return (CardDraft.STATUS_NAME[draft.status] or "") .. " · " .. dates
    .. (draft.rating and " · " .. _.number(draft.rating) or "")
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
  -- One request per journal record plus the shelf entry of each book: the engine's cost, give or take a retry.
  table.insert(items, 1, { text = _("Hardcover requests, approx."), dim = true, callback = function() end,
    mandatory = tostring(self.store:pendingCount() + ready + auto) })
  table.insert(items, 1, { text = _("Send"), bold = true, callback = function() self:send() end,
    mandatory = _.plural(ready + auto, "%1 book", "%1 books") })
  return items, T(_("Books %1 of %2 · ratings %3 · by ISBN without questions %4"), ready, #self.books, rated, auto)
end

function Wizard:showSummary()
  local items, subtitle = self:summaryItems()
  self:switchTo(Page.list { title = _("Summary"), subtitle = subtitle, items = items,
    close_callback = function() self.current = nil end })
end

function Wizard:send()
  self.store:meta(CURSOR, "")
  self:close()
  -- The opening plan fed the cards; the send rebuilds it so the engine works from the decisions just made.
  SyncProgress:new { store = self.store, planner = self.planner, engine = self.engine,
    matcher = self.matcher }:confirmAndRun()
end

return Wizard
