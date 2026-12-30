local InfoMessage = require("ui/widget/infomessage")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local T = require("ffi/util").template

local AutoWifi = require("hardcoveroffline/lib/auto_wifi")
local _ = require("hardcoveroffline/lib/l10n")
local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")
local Log = require("hardcoveroffline/lib/debug_log")
local BookCard = require("hardcoveroffline/lib/ui/book_card")
local CardDraft = require("hardcoveroffline/lib/ui/card_draft")
local CardValues = require("hardcoveroffline/lib/ui/card_values")
local Plate = require("hardcoveroffline/lib/ui/plate")
local SyncProgress = require("hardcoveroffline/lib/ui/sync_progress")

local STATUS = HARDCOVER.STATUS
local CURSOR = "wizard_cursor"

local Wizard = {}
Wizard.__index = Wizard

function Wizard:new(o)
  return setmetatable(o or {}, self)
end

-- Rows are plan items joined with their book; the card and the matcher address a book by id.
local function reviewBooks(store, all)
  local books = store:reviewItems(all)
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
  Log.event("wizard", { step = "open" })
  Trapper:wrap(function() self:load(on_nothing_new) end)
end

-- New books without a link go to the matcher; a linked book keeps its link: the card shows it, the matcher is not
-- asked again. Returns the ids of the books it looked up.
function Wizard:matchUnlinked()
  local ids = {}
  for _i, book in ipairs(reviewBooks(self.store)) do
    if book.state == "new" and not self.store:activeLink(book.id) then
      table.insert(ids, book.id)
    end
  end
  if #ids > 0 then
    self.auto_count = self.matcher:matchAll(ids).accepted
  end
  return ids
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
  local unlinked_ids = self:matchUnlinked()
  -- From the menu the wizard goes over every book again; as the first step of a sync, only those waiting for a card.
  self.books = reviewBooks(self.store, not on_nothing_new)
  self.first_run = not self.store:hasSuccessfulRun()
  if on_nothing_new then
    self.books = cardBooks(self.books, unlinked_ids)
  end
  UIManager:close(info)
  if #self.books > 0 then
    -- Only the sync step continues an interrupted review; from the menu the wizard starts over.
    self:resume(on_nothing_new ~= nil)
  elseif on_nothing_new then
    on_nothing_new()
  else
    AutoWifi.release()
    UIManager:show(InfoMessage:new { text = _("No new books: everything is sorted out.") })
  end
end

function Wizard:resume(continue)
  local cursor = continue and tonumber(self.store:meta(CURSOR))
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

-- handing_over: the send goes on in the sync screen, which releases Wi-Fi when it is done.
function Wizard:close(handing_over)
  if not handing_over then
    AutoWifi.releaseAfterRepaint()
  end
  local current = self.current
  self.current = nil
  if current then
    UIManager:close(current, "full") -- e-ink: without a refresh type the screen under it is not redrawn
  end
  Log.event("wizard", { step = "close" })
  Log.event("memory", { kb = math.floor(collectgarbage("count")) })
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

-- How the books were found, one row per way that found any.
local function foundRows(by_method)
  local rows = {}
  for _i, method in ipairs { { "isbn", _("by ISBN") }, { "legacy", _("from the old Hardcover plugin, check") },
    { "title", _("by title, confirm the book") }, { "none", _("no match") } } do
    if by_method[method[1]] then
      table.insert(rows, { title = method[2], value = tostring(by_method[method[1]]), plain = true })
    end
  end
  return rows
end

function Wizard:showStart()
  local started = Log.now()
  local width, counts = Plate.width(), self:startCounts()
  local by_status = counts.status
  local head = Plate.head({ kicker = "Hardcover · " .. (self.first_run and _("first sync") or _("new books")),
    headline = _.plural(#self.books, "%1 book with reading history", "%1 books with reading history"),
    sub = _("I show the books one by one, then send everything at once.") }, width)
  local tally = Plate.tally({ { by_status[STATUS.FINISHED] or 0, _("read") },
    { by_status[STATUS.DNF] or 0, _("abandoned") }, { by_status[STATUS.READING] or 0, _("reading") } }, width)
  local footer = { _("Books that are the same on Hardcover I skip.") }
  if (self.auto_count or 0) > 0 then
    table.insert(footer, 1, T(_("%1 of them I accept without questions: Hardcover has them for sure."),
      self.auto_count))
  end
  self:switchTo(Plate.page { title = self.first_run and _("First sync") or _("New books"),
    body = { head, Plate.rule(width), tally, Plate.group(_("Found on Hardcover"), nil, width),
      Plate.rows(foundRows(counts.method), width, { tight = true }) },
    footer = Plate.footer(footer, width),
    close_callback = function() self:close() end,
    buttons = { {
      { text = _("Later"), callback = function() self:close() end },
      { text = _("Start"), primary = true, callback = function() self:showCard(1) end },
    } } })
  Log.event("wizard", { step = "start", ms = Log.since(started) })
end

function Wizard:advance(i)
  if i < #self.books then
    self:showCard(i + 1)
  else
    self:showSummary()
  end
end

function Wizard:showCard(i)
  local started, book = Log.now(), self.books[i]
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
  Log.event("wizard", { step = "card", book_id = book.id, index = i, ms = Log.since(started) })
end

function Wizard:summaryRows()
  local rows, ready, rated, days = {}, 0, 0, {}
  for _i, pending in ipairs(self.store:pendingSummary().books) do
    days[pending.book_id] = pending.days
  end
  for i, book in ipairs(self.books) do
    local draft = CardDraft.load(self.store, book)
    local decided = draft.item.state == "decided"
    ready = ready + (decided and 1 or 0)
    rated = rated + (decided and draft.rating and 1 or 0)
    local value, sub = CardValues.summaryLine(draft, days[book.id])
    table.insert(rows, { title = book.title or _("Untitled"), value = value, sub = sub,
      callback = function() self:showCard(i) end })
  end
  return rows, { ready = ready, rated = rated }
end

-- «Send» is the pinned primary button: as the first list row it was not recognised as an action.
function Wizard:showSummary()
  local started = Log.now()
  self.store:meta(CURSOR, "") -- the review reached its end: the next one starts from the first card
  local width = Plate.width()
  local rows, counts = self:summaryRows()
  -- Books the matcher accepted are decided and on the list already: ready counts them.
  local auto, count, days = self.auto_count or 0, counts.ready, self.store:pendingDays()
  local sub = {}
  if counts.rated > 0 then
    table.insert(sub, T(_("%1 rated"), counts.rated))
  end
  if auto > 0 then
    table.insert(sub, T(_("%1 by ISBN without questions"), auto))
  end
  local headline = _.plural(count, "%1 book", "%1 books")
  if days > 0 then
    headline = headline .. ", " .. _.plural(days, "%1 reading day", "%1 reading days")
  end
  local head = Plate.head({ kicker = "Hardcover · " .. _("ready to send"), headline = headline,
    sub = sub[1] and table.concat(sub, " · ") }, width)
  self:switchTo(Plate.page { title = _("Summary"),
    body = { head, Plate.rule(width), Plate.rows(rows, width, { numbered = true, tight = true }) },
    footer = Plate.footer({ _("A tap on a book opens its card.") }, width),
    close_callback = function() self:close() end,
    buttons = { {
      { text = _("Back"), callback = function() self:showCard(#self.books) end },
      { text = T(_("Send %1"), _.plural(count, "%1 book", "%1 books")), enabled = count > 0, primary = true,
        callback = function() self:send() end },
    } } })
  Log.event("wizard", { step = "summary", ms = Log.since(started) })
end

function Wizard:send()
  Log.event("wizard", { step = "send" })
  self.store:meta(CURSOR, "")
  self:close(true)
  -- The opening plan fed the cards; the send rebuilds it so the engine works from the decisions just made.
  SyncProgress.from(self):confirmAndRun()
end

return Wizard
