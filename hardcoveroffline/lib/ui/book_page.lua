local Blitbuffer = require("ffi/blitbuffer")
local ConfirmBox = require("ui/widget/confirmbox")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local ImageWidget = require("ui/widget/imagewidget")
local LineWidget = require("ui/widget/linewidget")
local Notification = require("ui/widget/notification")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local time = require("ui/time")
local T = require("ffi/util").template

local _ = require("hardcoveroffline/lib/l10n")
local _t = require("hardcoveroffline/lib/table_util")
local Log = require("hardcoveroffline/lib/debug_log")
local PageMapper = require("hardcoveroffline/lib/page_mapper")
local KoreaderSource = require("hardcoveroffline/lib/sources/koreader")
local CardChoosers = require("hardcoveroffline/lib/ui/card_choosers")
local CardDraft = require("hardcoveroffline/lib/ui/card_draft")
local CardValues = require("hardcoveroffline/lib/ui/card_values")
local Page = require("hardcoveroffline/lib/ui/page")
local SettingRow = require("hardcoveroffline/lib/ui/setting_row")

local paragraph = Page.paragraph

-- The open book on one screen: what it is, how it is read, what waits to go to Hardcover. Status and rating open
-- the wizard card's choosers and save like the menu did; the Hardcover book opens the card itself.
local BookPage = Page:extend { padding = 0, spacing = 0, title_align = "left" }

-- A status or rating set after the card lives in the journal; before a link, in the plan item the draft reads.
-- A replaced link keeps its actions as superseded, and one of them may be dated later than the active link's.
local function newestPayload(actions, type)
  for _i, action in ipairs(actions) do
    if action.type == type and action.state ~= "superseded" then
      return action.payload
    end
  end
end

-- Everything the page shows, without widgets: one pass over the store and the statistics.
function BookPage:load()
  local store = self.store
  self.book = store:book(self.book_id)
  self.draft = CardDraft.load(store, self.book)
  self.actions = store:bookActions(self.book_id)
  local status, rating = newestPayload(self.actions, "status"), newestPayload(self.actions, "rating")
  self.draft.status = status and status.status_id or self.draft.status
  if rating then
    self.draft.rating = rating.rating -- nil when the rating was taken back
  end
  self.status, self.rating = self.draft.status, self.draft.rating
  self.stats = KoreaderSource.readingStats(self.book.md5, self.ui)
  self.pending = store:bookPending(self.book_id)
  self.volume = store:volumeGroup(self.book_id) ~= nil
end

function BookPage:init()
  local started = time.now()
  self:load()
  local width = Page.fullWidth()
  self.title = _("Current book")
  self.body = { self:header(width),
    LineWidget:new { dimen = Geom:new { w = width, h = Size.line.thick }, background = Blitbuffer.COLOR_BLACK } }
  self:addRows(width)
  self.buttons = { {
    { text = _("History"), callback = function() self:showHistory() end },
    { text = _("Sync now"), callback = function()
      UIManager:close(self, "full")
      self.plugin:startSync()
    end },
  } }
  Page.init(self)
  Log.event("book_page", { book_id = self.book_id, cover = self.has_cover, ms = time.to_ms(time.since(started)) })
end

-- The cover Project: Title or the cover browser cached; their module is there only with that plugin enabled.
-- Nothing is extracted or fetched: without a cached cover the title stands in a frame.
local function cover(file, title, w, h)
  local found, BookInfoManager = pcall(require, "bookinfomanager")
  local ok, info = found and pcall(BookInfoManager.getBookInfo, BookInfoManager, file, true)
  if ok and info and info.cover_bb then
    return ImageWidget:new { image = info.cover_bb, width = w, height = h, scale_factor = 0 }, true
  end
  local inset = 2 * (Size.border.thin + Size.padding.small)
  return FrameContainer:new { bordersize = Size.border.thin, padding = Size.padding.small,
    TextBoxWidget:new { text = title, width = w - inset, height = h - inset, alignment = "center",
      face = Font:getFace("smallinfofont") } }
end

function BookPage:subtitleLine()
  local props, parts = _t.dig(self.ui, "doc_props") or {}, {}
  if props.series and props.series ~= "" then
    table.insert(parts, props.series .. (props.series_index and " #" .. props.series_index or ""))
  end
  if self.draft.linked then
    table.insert(parts, "Hardcover: " .. CardValues.edition(self.draft.linked))
  end
  return parts[1] and table.concat(parts, " · ")
end

function BookPage:header(width)
  local cover_w = math.floor(width / 5)
  local text_w = width - cover_w - 3 * Size.padding.large
  local title = self.book.title or _("Untitled")
  local image
  image, self.has_cover = cover(self.ui.document.file, title, cover_w, math.floor(cover_w * 1.5))
  local lines = VerticalGroup:new { align = "left", paragraph(title, text_w, "tfont") }
  for _i, line in ipairs { self.book.authors, self:subtitleLine() } do
    if line and line ~= "" then
      table.insert(lines, paragraph(line, text_w))
    end
  end
  return FrameContainer:new { bordersize = 0, padding = Size.padding.large,
    HorizontalGroup:new { align = "top", image, HorizontalSpan:new { width = Size.padding.large }, lines } }
end

local function duration(seconds)
  local hours, minutes = math.floor(seconds / 3600), math.floor(seconds % 3600 / 60)
  return hours > 0 and T(_("%1 h %2 min"), hours, minutes) or T(_("%1 min"), minutes)
end

-- Progress of the open document, fresher than statistics, which KOReader writes on close; a volume's share is not
-- a page of the whole edition.
function BookPage:progress()
  local pct = self.ui:getCurrentPage() / self.ui.document:getPageCount()
  local percent = math.floor(pct * 100 + 0.5)
  local pages = self.draft.linked and self.draft.linked.edition_pages
  if not pages or self.volume then
    return percent .. "%"
  end
  return T(_("%1% · p. %2 of %3"), percent, PageMapper.mapPct(pct, pages), pages)
end

function BookPage:readingFacts()
  local stats = self.stats
  return {
    { _("Progress"), self:progress() },
    { _("Reading days"), stats and T(_("%1, since %2"), stats.days, _.date(stats.first.first_at)) or "–" },
    { _("Time read"), stats and duration(stats.seconds) or "–" },
  }
end

function BookPage:hardcoverFacts()
  local pending = self.pending
  local facts = { { _("Waiting to send"), _.plural(pending.records, "%1 record", "%1 records") } }
  if pending.flat_days > 0 then
    table.insert(facts, { _("Days without a new page"), tostring(pending.flat_days) })
  end
  table.insert(facts, { _("Last sent"), _.date(pending.last_sent) })
  return facts
end

function BookPage:addSection(width, title, facts)
  table.insert(self.body, FrameContainer:new { bordersize = 0, padding = Size.padding.default,
    padding_left = Size.padding.large, paragraph(title, width - 2 * Size.padding.large, nil, true) })
  for _i, fact in ipairs(facts) do
    table.insert(self.body, SettingRow:new { width = width, label = fact[1], value = fact[2], compact = true })
  end
end

function BookPage:addRows(width)
  local draft = self.draft
  local rows = {
    { _("Status"), CardDraft.STATUS_NAME[draft.status] or "–", function() CardChoosers.status(self) end },
    { _("Rating"), _.number(draft.rating), function() CardChoosers.rating(self) end },
    { _("Hardcover book"), CardValues.book(draft), function()
      self.plugin:openBookCard(function() self:rebuild() end)
    end },
  }
  for _i, row in ipairs(rows) do
    table.insert(self.body, SettingRow:new { width = width, label = row[1], value = row[2], mark = "chooser",
      show_parent = self, callback = row[3] })
  end
  self:addSection(width, _("Reading"), self:readingFacts())
  self:addSection(width, "Hardcover", self:hardcoverFacts())
end

function BookPage:rebuild()
  self:free()
  self:init()
  UIManager:setDirty(self, "ui")
end

local function notifySaved(saved)
  UIManager:show(Notification:new {
    text = saved and _("Saved, will be sent with the next sync") or _("Not saved"),
  })
end

-- A chooser changed the draft (CardChoosers call this, as on the card): record it in the journal.
function BookPage:changed()
  local draft = self.draft
  if draft.status ~= self.status then
    local function save()
      notifySaved(self.hardcover:recordStatus(self.ui.document.file, draft.status, "user"))
      self:rebuild()
    end
    if not self.settings:menuConfirm() then
      return save()
    end
    UIManager:show(ConfirmBox:new { text = CardDraft.STATUS_NAME[draft.status] .. "?", ok_callback = save,
      cancel_callback = function() draft.status = self.status end })
  elseif draft.rating ~= self.rating then
    notifySaved(self.hardcover:recordRating(draft.rating))
    self:rebuild()
  end
end

local function historyItem(action)
  local ACTION_TYPE = { status = _("Status"), read = _("Reading dates"), day = _("Reading day"),
    rating = _("Rating"), quote = _("Quote"), note = _("Note") }
  local ACTION_STATE = { pending = _("waiting to send"), sending = _("sending"), sent = _("sent"),
    failed = _("error"), skipped = _("already on Hardcover"), superseded = _("replaced"),
    flat = _("no new page in this edition") }
  local state = action.state == "skipped" and action.last_error == "flat" and "flat" or action.state
  local payload = action.payload or {}
  local detail = CardDraft.STATUS_NAME[payload.status_id] or payload.rating and _.number(payload.rating)
    or payload.pct and math.floor(payload.pct * 100 + 0.5) .. "%" or payload.entry
  return { text = (ACTION_TYPE[action.type] or action.type) .. " · " .. _.date(action.occurred_at)
    .. (detail and " · " .. detail or ""), mandatory = ACTION_STATE[state] or state,
    callback = function() end }
end

function BookPage:showHistory()
  UIManager:show(Page.list { title = _("History"), subtitle = _.plural(#self.actions, "%1 record", "%1 records"),
    items = _t.map(self.actions, historyItem) })
end

return BookPage
