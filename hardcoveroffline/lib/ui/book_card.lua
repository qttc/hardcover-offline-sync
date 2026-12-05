local ButtonTable = require("ui/widget/buttontable")
local DateTimeWidget = require("ui/widget/datetimewidget")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local ProgressWidget = require("ui/widget/progresswidget")
local Size = require("ui/size")
local SpinWidget = require("ui/widget/spinwidget")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local T = require("ffi/util").template

local _ = require("hardcoveroffline/lib/l10n")
local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")
local KoreaderSource = require("hardcoveroffline/lib/sources/koreader")
local StatisticsDb = require("hardcoveroffline/lib/sources/statistics_db")
local CardDraft = require("hardcoveroffline/lib/ui/card_draft")
local Page = require("hardcoveroffline/lib/ui/page")

local Screen = Device.screen
local STATUS = HARDCOVER.STATUS
local METHOD = { isbn = _("by ISBN"), title = _("by title – check"), legacy = _("linked earlier"),
  hardcover_id = _("by Hardcover ID"), manual = _("picked manually") }
local formatDate, formatRating, formatPages = CardDraft.formatDate, CardDraft.formatRating, CardDraft.formatPages
local paragraph = Page.paragraph

local function readingStats(book)
  if not book.md5 then
    return false
  end
  local days = KoreaderSource.aggregateDays(StatisticsDb:pageRows(book.md5))
  if #days == 0 then
    return false
  end
  local seconds = 0
  for _i, day in ipairs(days) do
    seconds = seconds + day.seconds
  end
  return { pct = days[#days].pct, days = #days, seconds = seconds, first = days[1], last = days[#days] }
end

local BookCard = Page:extend {}

function BookCard:init()
  if not self.draft then
    self.draft = CardDraft.load(self.store, self.book)
    self.stats = readingStats(self.book)
    self.draft.daily = self.draft.daily and self.stats and true or false
    if self.stats then
      self.draft.started_at = self.draft.started_at or self.stats.first.last_at
      self.draft.finished_at = self.draft.finished_at or self.stats.last.last_at
    end
  end
  local width = Page.contentWidth()
  self.title = self.index and T(_("Book %1 of %2"), self.index, self.total) or self.book.title
  self.subtitle = self.book.authors
  self.body = { self:bookBlock(width), paragraph(_("ON HARDCOVER"), width, nil, true), self:matchBox(width),
    paragraph(_("STATUS"), width, nil, true), self:statusTable(width), self:reasonText(width),
    self:fieldsTable(width), self:dailyTable(width) }
  if self.index then
    table.insert(self.body, 1, ProgressWidget:new { width = width, height = Screen:scaleBySize(5),
      percentage = self.index / self.total, margin_h = 0, margin_v = 0 })
  end
  self.buttons = { self:navRow() }
  Page.init(self)
end

-- Outside the wizard (attention list, «This book») one button decides and closes the card.
function BookCard.open(services, book, on_saved)
  UIManager:show(BookCard:new { store = services.store, matcher = services.matcher, book = book, next_text = _("Save"),
    on_next = function(card)
      services.planner:decide(book.id, CardDraft.decision(card.draft))
      UIManager:close(card)
      if on_saved then
        on_saved()
      end
    end }, "full")
end

function BookCard:rebuild()
  self:free()
  self:init()
  UIManager:setDirty(self, "ui")
end

function BookCard:save()
  CardDraft.save(self.store, self.draft)
end

function BookCard:bookBlock(width)
  local book, stats = self.book, self.stats
  local cover_w = math.floor(width / 5)
  local info_w = width - cover_w - Size.padding.large
  local inset = 2 * (Size.padding.small + Size.border.thin)
  -- v1 has no covers: a frame with the title stands in for one.
  local cover = FrameContainer:new { bordersize = Size.border.thin, padding = Size.padding.small,
    TextBoxWidget:new { text = book.title, face = Font:getFace("xx_smallinfofont"), alignment = "center",
      width = cover_w - inset, height = math.floor(cover_w * 1.5) - inset, height_overflow_show_ellipsis = true } }
  local info = VerticalGroup:new { align = "left", paragraph(book.title, info_w, "smalltfont", true),
    paragraph(book.authors or "", info_w) }
  if stats then
    local minutes = math.floor(stats.seconds / 60)
    table.insert(info, VerticalSpan:new { width = Size.padding.default })
    table.insert(info, ProgressWidget:new { width = info_w, height = Screen:scaleBySize(8), percentage = stats.pct,
      margin_h = 0, margin_v = 0 })
    table.insert(info, paragraph(T(_("read %1% · days %2 · time %3 h %4 min"),
      math.floor(stats.pct * 100 + 0.5), stats.days, math.floor(minutes / 60), minutes % 60), info_w))
  else
    table.insert(info, paragraph(T(_("opened %1 · PocketBook"), formatDate(book.last_open)), info_w))
  end
  return HorizontalGroup:new { align = "top", cover, HorizontalSpan:new { width = Size.padding.large }, info }
end

function BookCard:matchBox(width)
  local link = self.draft.link
  local inner = width - 2 * (Size.padding.default + Size.border.thin)
  local group = VerticalGroup:new { align = "left" }
  if self.draft.item.state == "needs_confirm" and link and link.method ~= "title" then
    table.insert(group, paragraph(_("Check the link: this Hardcover book is also linked to another book on the reader."),
      inner, "x_smallinfofont", true))
  end
  if link then
    local badge = link.confirmed and link.method ~= "isbn" and _("confirmed") or METHOD[link.method] or link.method
    table.insert(group, paragraph((link.title or "Hardcover #" .. link.hc_book_id)
      .. (link.year and "  " .. link.year or ""), inner, "smallinfofont", true))
    table.insert(group, paragraph((link.edition or (link.hc_edition_id and _("Edition selected") or _("No edition selected")))
      .. (link.edition_pages and " · " .. formatPages(link.edition_pages) or ""), inner))
    table.insert(group, paragraph(badge .. (link.edition_pages and "" or " · " .. _("no page count")), inner, nil, true))
  else
    table.insert(group, paragraph(_("No match found on Hardcover"), inner))
  end
  local row = {}
  if link and not link.confirmed then
    table.insert(row, { text = _("This is it"), callback = function() self:confirmMatch() end })
  end
  table.insert(row, { text = link and _("Another book") or _("Find"), enabled = self.matcher ~= nil,
    callback = function() self:pickBook() end })
  table.insert(row, { text = _("Edition"), enabled = link ~= nil and self.matcher ~= nil,
    callback = function() self:pickEdition() end })
  table.insert(group, ButtonTable:new { width = inner, buttons = { row }, show_parent = self })
  return FrameContainer:new { bordersize = Size.border.thin, padding = Size.padding.default,
    radius = Size.radius.default, group }
end

function BookCard:statusTable(width)
  local row = {}
  for _i, s in ipairs(CardDraft.STATUSES) do
    local id = s[1]
    table.insert(row, { id = id, text = s[2], checked_func = function() return self.draft.status == id end,
      callback = function() self:setStatus(id) end })
  end
  self.status_table = ButtonTable:new { width = width, buttons = { row }, show_parent = self }
  return self.status_table
end

function BookCard:reasonText(width)
  local item = self.draft.item
  local suggested = CardDraft.STATUS_NAME[item.suggest_status]
  local reason = item.suggest_reason or ""
  return paragraph(suggested and T(_("Suggested: %1. %2"), suggested, reason) or reason, width)
end

function BookCard:fieldStates()
  local draft = self.draft
  local finished, rateable = draft.status == STATUS.FINISHED, CardDraft.rateable(draft.status)
  local approx = self.book.source == "pb" and draft.started_at and "≈" or ""
  return {
    start = { T(_("Start %1"), approx .. formatDate(draft.started_at)), true },
    finish = { T(_("Finish %1"), finished and formatDate(draft.finished_at) or "–"), finished },
    rating = { T(_("Rating %1"), rateable and formatRating(draft.rating) or "–"), rateable },
  }
end

function BookCard:fieldsTable(width)
  local states = self:fieldStates()
  local function field(id, callback)
    return { id = id, text = states[id][1], enabled = states[id][2], callback = callback }
  end
  self.fields_table = ButtonTable:new { width = width, show_parent = self, buttons = { {
    field("start", function() self:pickDate("started_at", _("Start date")) end),
    field("finish", function() self:pickDate("finished_at", _("Finish date")) end),
    field("rating", function() self:pickRating() end),
  } } }
  return self.fields_table
end

function BookCard:dailyTable(width)
  local stats = self.stats
  local text = stats and T(_("Daily progress: %1, %2-%3"), _.plural(stats.days, "%1 day", "%1 days"),
    formatDate(stats.first.last_at), formatDate(stats.last.last_at)) or _("Daily progress: no daily data")
  return ButtonTable:new { width = width, show_parent = self, buttons = { { {
    text = text, enabled = stats and true or false, checked_func = function() return self.draft.daily end,
    callback = function()
      self.draft.daily = not self.draft.daily
      self:save()
    end,
  } } } }
end

function BookCard:navRow()
  local row = {}
  if self.on_skip then
    table.insert(row, { text = _("Skip"), callback = function() self.on_skip(self) end })
  end
  if self.on_prev then
    table.insert(row, { text = _("Back"), enabled = self.index > 1, callback = function() self.on_prev(self) end })
  end
  table.insert(row, { id = "next", text = self.next_text or _("Next"), enabled = CardDraft.canProceed(self.draft),
    callback = function() self.on_next(self) end })
  return row
end

function BookCard:setStatus(id)
  self.draft.status = id
  self:save()
  for _i, s in ipairs(CardDraft.STATUSES) do
    self:redrawButton(self.status_table:getButtonById(s[1]))
  end
  self:redrawFields()
  self:redrawButton(self.button_table:getButtonById("next"), nil, CardDraft.canProceed(self.draft))
end

function BookCard:redrawFields()
  for id, state in pairs(self:fieldStates()) do
    self:redrawButton(self.fields_table:getButtonById(id), state[1], state[2])
  end
end

function BookCard:pickDate(field, title)
  local date = os.date("*t", self.draft[field] or os.time())
  UIManager:show(DateTimeWidget:new { year = date.year, month = date.month, day = date.day, title_text = title,
    ok_text = _("Done"), callback = function(picked)
      self.draft[field] = os.time { year = picked.year, month = picked.month, day = picked.day, hour = 12 }
      self:save()
      self:redrawFields()
    end })
end

function BookCard:setRating(rating)
  CardDraft.setRating(self.draft, rating)
  self:save()
  self:redrawFields()
end

function BookCard:pickRating()
  UIManager:show(SpinWidget:new { title_text = _("Rating"), info_text = _("From 0.5 to 5, step 0.5"),
    value = self.draft.rating or 4, value_min = 0.5, value_max = 5, value_step = 0.5, value_hold_step = 1,
    precision = "%.1f", ok_always_enabled = true, ok_text = _("Apply"), cancel_text = _("Cancel"),
    extra_text = _("No rating"), extra_callback = function() self:setRating(nil) end,
    callback = function(spin) self:setRating(spin.value) end })
end

function BookCard:confirmMatch()
  self.draft.link.confirmed = true
  self:rebuild()
end

-- A picked value closes the picker and goes to on_pick.
local function toItems(list, toItem, on_pick)
  local items = {}
  for i, value in ipairs(list or {}) do
    items[i] = toItem(value)
    items[i].callback = function(menu)
      UIManager:close(menu)
      on_pick(value)
    end
  end
  return items
end

function BookCard:pickBook()
  local function pick(candidate)
    CardDraft.setMatch(self.draft, candidate, "manual")
    self:rebuild()
  end
  UIManager:show(Page.list { title = _("Pick a book"), subtitle = self.book.title, query = self.book.title,
    items = toItems(self.draft.item.candidates, CardDraft.candidateItem, pick),
    on_search = function(query) return toItems(self.matcher:search(self.book.id, query), CardDraft.candidateItem, pick) end })
end

function BookCard:pickEdition()
  local link = self.draft.link
  UIManager:show(Page.list { title = _("Edition"), subtitle = self.book.title,
    items = toItems(self.matcher:editions(link.hc_book_id), CardDraft.editionItem, function(edition)
      link.hc_edition_id, link.edition_pages = edition.edition_id, edition.pages
      link.edition = edition.edition_format or edition.filetype
      self:rebuild()
    end) })
end

return BookCard
