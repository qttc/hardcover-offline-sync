local Blitbuffer = require("ffi/blitbuffer")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local LineWidget = require("ui/widget/linewidget")
local Size = require("ui/size")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local T = require("ffi/util").template

local _ = require("hardcoveroffline/lib/l10n")
local KoreaderSource = require("hardcoveroffline/lib/sources/koreader")
local StatisticsDb = require("hardcoveroffline/lib/sources/statistics_db")
local CardChoosers = require("hardcoveroffline/lib/ui/card_choosers")
local CardDraft = require("hardcoveroffline/lib/ui/card_draft")
local CardValues = require("hardcoveroffline/lib/ui/card_values")
local MatchPickers = require("hardcoveroffline/lib/ui/match_pickers")
local Page = require("hardcoveroffline/lib/ui/page")
local SettingRow = require("hardcoveroffline/lib/ui/setting_row")

local paragraph = Page.paragraph

-- The card is a settings screen: one row per decision, each opens a full-screen chooser.
local ROWS = {
  { id = "book", label = _("Hardcover book"), open = MatchPickers.pickBook },
  { id = "edition", label = _("Edition"), open = MatchPickers.pickEdition },
  { id = "status", label = _("Status"), open = CardChoosers.status },
  { id = "dates", label = _("Dates"), open = CardChoosers.dates },
  { id = "rating", label = _("Rating"), open = CardChoosers.rating },
  { id = "daily", label = _("Daily progress"), mark = "toggle", open = function(card) card:toggleDaily() end },
}

local function readingStats(book)
  if not book.md5 then
    return false
  end
  local days = KoreaderSource.aggregateDays(StatisticsDb:pageRows(book.md5))
  if #days == 0 then
    return false
  end
  return { pct = days[#days].pct, days = #days, first = days[1], last = days[#days] }
end

local BookCard = Page:extend { padding = 0, spacing = 0, title_align = "left" }

function BookCard:init()
  if not self.draft then
    self.draft = CardDraft.load(self.store, self.book)
    self.stats = readingStats(self.book)
    self.draft.daily = self.draft.daily and self.stats and true or false
    if self.stats then
      self.draft.started_at = self.draft.started_at or self.stats.first.last_at
      self.draft.finished_at = self.draft.finished_at or self.stats.last.last_at
    end
    -- After a send the link carries remote ids; changing it is the v2 relink, not a card edit.
    self.editable = self.matcher ~= nil and not self.store:linkHasSent(self.book.id)
    if self.records and self.stats then
      self.records[self.book.id] = self.stats.days
    end
  end
  local width = Page.fullWidth()
  self.title = self.index and T(_("Book %1 of %2"), self.index, self.total) or "Hardcover"
  self.body = { self:header(width),
    LineWidget:new { dimen = Geom:new { w = width, h = Size.line.thick }, background = Blitbuffer.COLOR_BLACK } }
  self:addRows(width)
  self.buttons = { self:navRow() }
  Page.init(self)
end

-- Outside the wizard (attention list, «This book») one button decides and closes the card.
function BookCard.open(services, book, on_saved)
  UIManager:show(BookCard:new { store = services.store, matcher = services.matcher, book = book, next_text = _("Save"),
    on_next = function(card)
      services.planner:decide(book.id, CardDraft.decision(card.draft))
      UIManager:close(card, "full")
      if on_saved then
        on_saved()
      end
    end }, "full")
end

-- After a new match: the header (volume line) and the rows change together.
function BookCard:rebuild()
  self:free()
  self:init()
  UIManager:setDirty(self, "ui")
end

-- A chooser changed the draft: save it and redraw only the rows whose value moved.
function BookCard:changed()
  CardDraft.save(self.store, self.draft)
  for id, state in pairs(self:rowStates()) do
    self.rows[id]:update(state[1], state[2], state[3])
  end
end

function BookCard:toggleDaily()
  self.draft.daily = not self.draft.daily
  self:changed()
end

function BookCard:header(width)
  local book, draft, inner = self.book, self.draft, width - 2 * Size.padding.large
  local group = VerticalGroup:new { align = "left", paragraph(book.title, inner, "tfont") }
  local volume = CardValues.volumeLine(self.store:volumeGroup(book.id), book.id, draft.link and draft.link.title)
  for _i, line in ipairs { book.authors, volume, self.stats and CardValues.statsLine(self.stats) } do
    if line and line ~= "" then
      table.insert(group, paragraph(line, inner))
    end
  end
  if draft.item.state == "needs_confirm" and draft.link and draft.link.method ~= "title" then
    table.insert(group, paragraph(_("Check the link: this Hardcover book is also linked to another book on the reader."),
      inner, nil, true))
  end
  return FrameContainer:new { bordersize = 0, padding = Size.padding.default, padding_left = Size.padding.large,
    padding_right = Size.padding.large, group }
end

-- id → { value, enabled, checked } of every row.
function BookCard:rowStates()
  local draft = self.draft
  return {
    book = { CardValues.book(draft), self.editable },
    edition = { CardValues.edition(draft.link), self.editable and draft.link ~= nil },
    status = { CardValues.status(draft), true },
    dates = { CardValues.dates(draft), true },
    rating = { CardValues.rating(draft), CardDraft.rateable(draft.status) },
    daily = { CardValues.daily(self.stats), self.stats and true or false, draft.daily },
  }
end

function BookCard:addRows(width)
  local states = self:rowStates()
  self.rows = {}
  for _i, spec in ipairs(ROWS) do
    local state = states[spec.id]
    self.rows[spec.id] = SettingRow:new { width = width, label = spec.label, mark = spec.mark or "chooser",
      value = state[1], enabled = state[2], checked = state[3], show_parent = self,
      callback = function() spec.open(self) end }
    table.insert(self.body, self.rows[spec.id])
  end
  local shelf = CardDraft.shelfLine(self.draft.item.remote)
  if shelf then
    table.insert(self.body, SettingRow:new { width = width, label = _("On your shelf"), value = shelf })
  end
end

-- «Next» is never a dead button: while the card cannot go on it opens the chooser that is missing.
function BookCard:next()
  local missing = CardDraft.missingStep(self.draft)
  if missing == "book" and self.editable then
    MatchPickers.pickBook(self)
  elseif missing == "status" then
    CardChoosers.status(self)
  elseif not missing then
    self.on_next(self)
  end
end

function BookCard:navRow()
  local row = {}
  if self.on_skip then
    table.insert(row, { text = _("Skip"), callback = function() self.on_skip(self) end })
  end
  if self.on_prev then
    table.insert(row, { text = _("Back"), enabled = self.index > 1, callback = function() self.on_prev(self) end })
  end
  table.insert(row, { text = self.next_text or _("Next"), callback = function() self:next() end })
  return row
end

return BookCard
