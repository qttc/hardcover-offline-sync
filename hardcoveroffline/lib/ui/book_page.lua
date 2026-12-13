local CenterContainer = require("ui/widget/container/centercontainer")
local ConfirmBox = require("ui/widget/confirmbox")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local ImageWidget = require("ui/widget/imagewidget")
local Notification = require("ui/widget/notification")
local RenderImage = require("ui/renderimage")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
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
local Plate = require("hardcoveroffline/lib/ui/plate")

-- The open book on one screen: what it is, how it is read, what waits to go to Hardcover. Status and rating open
-- the wizard card's choosers and save like the menu did; the Hardcover book opens the card itself.
local BookPage = Page:extend {}

-- A status or rating set after the card lives in the journal; before a link, in the plan item the draft reads.
-- A replaced link keeps its actions as superseded, and one of them may be dated later than the active link's.
local function newestPayload(actions, type)
  for _i, action in ipairs(actions) do
    if action.type == type and action.state ~= "superseded" then
      return action.payload
    end
  end
end

-- Runs fn and keeps its duration for the book_page event: the device journal says which step is slow.
function BookPage:timed(name, fn)
  local started = Log.now()
  local result = fn()
  self.timing[name] = Log.since(started)
  return result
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
  self.stats = self:timed("stats_ms", function()
    KoreaderSource.flushStatistics(self.ui)
    return KoreaderSource.readingStats(self.book.md5)
  end)
  self.pending = self:timed("pending_ms", function() return store:bookPending(self.book_id) end)
  self.volume = store:volumeGroup(self.book_id) ~= nil
end

function BookPage:init()
  local started = Log.now()
  self.timing = {}
  self:timed("data_ms", function() self:load() end)
  self:timed("build_ms", function() self:build() end)
  local fields = self.timing
  fields.book_id, fields.cover, fields.ms = self.book_id, self.has_cover, Log.since(started)
  Log.event("book_page", fields)
end

function BookPage:build()
  local width = Plate.width()
  self.title, self.padding, self.spacing = _("Current book"), Plate.margin(), 0
  self.body = { self:header(width), self:progressBar(width), self:facts(width), Plate.rule(width),
    self:choices(width) }
  self.footer = Plate.footer(self:footerLines(), width)
  self.buttons = { {
    { text = _("History"), callback = function() self:showHistory() end },
    { text = _("Sync now"), primary = true, callback = function()
      UIManager:close(self, "full")
      self.plugin:startSync()
    end },
  } }
  Page.init(self)
end

-- The open book's cover scaled to the page, false when there is none: kept until the book closes, so the page opens
-- again without the cover lookup, the decoding and the scaling. Only freeCover frees it, the image widget never does.
local cover_cache = {}

function BookPage.freeCover()
  if cover_cache.bb then
    cover_cache.bb:free()
  end
  cover_cache = {}
end

-- The cover Project: Title or the cover browser cached; their module is there only with that plugin enabled.
-- Nothing is extracted or fetched. Scaled to fit as ImageWidget's scale_factor 0 would, the original freed.
local function scaledCover(file, w, h)
  local found, BookInfoManager = pcall(require, "bookinfomanager")
  if not found then
    return false
  end
  local ok, info = pcall(BookInfoManager.getBookInfo, BookInfoManager, file, true)
  local bb = ok and info and info.cover_bb
  if not bb then
    return false
  end
  local scale = math.min(w / bb:getWidth(), h / bb:getHeight())
  return RenderImage:scaleBlitBuffer(bb, math.floor(bb:getWidth() * scale), math.floor(bb:getHeight() * scale), true)
end

-- Without a cached cover the title stands in a frame.
local function cover(file, title, w, h)
  local key = file .. ":" .. w .. "x" .. h
  if cover_cache.key ~= key then
    BookPage.freeCover()
    cover_cache = { key = key, bb = scaledCover(file, w, h) }
  end
  if cover_cache.bb then
    return ImageWidget:new { image = cover_cache.bb, image_disposable = false, width = w, height = h,
      scale_factor = 1 }, true
  end
  local border, padding = Plate.scaled(1), Plate.scaled(6)
  local inner = Geom:new { w = w - 2 * (border + padding), h = h - 2 * (border + padding) }
  local label = Plate.text(title, 12, inner.w, "bold", "center")
  if label:getSize().h > inner.h then -- a long title would run over the frame
    label:free()
    label = Plate.text(title, 12, inner.w, "bold", "center", inner.h)
  end
  return FrameContainer:new { bordersize = border, padding = padding, CenterContainer:new { dimen = inner, label } }
end

function BookPage:header(width)
  local cover_w = math.floor(width / 5)
  local gap = Plate.scaled(20)
  local text_w = width - cover_w - gap
  local title = self.book.title or _("Untitled")
  local props = _t.dig(self.ui, "doc_props") or {}
  local image = self:timed("cover_ms", function()
    local widget, has_cover = cover(self.ui.document.file, title, cover_w, math.floor(cover_w * 1.5))
    self.has_cover = has_cover
    return widget
  end)
  local lines = VerticalGroup:new { align = "left" }
  if props.series and props.series ~= "" then
    table.insert(lines, Plate.kicker(props.series .. (props.series_index and " · " .. props.series_index or ""),
      text_w, "left"))
  end
  table.insert(lines, Plate.text(title, 24, text_w, "bold"))
  if self.book.authors and self.book.authors ~= "" then
    table.insert(lines, Plate.text(self.book.authors, 16, text_w, "italic"))
  end
  if self.draft.linked then
    table.insert(lines, Plate.space(8))
    table.insert(lines, Plate.text("Hardcover: " .. CardValues.edition(self.draft.linked), 15, text_w))
  end
  return HorizontalGroup:new { align = "top", image, HorizontalSpan:new { width = gap }, lines }
end

-- The share of the open document, fresher than statistics, which KOReader writes on close, and the share the
-- last sent day reached. The caption counts edition pages; a volume's share is not a page of the whole edition.
function BookPage:progress()
  local pages, current = self.ui.document:getPageCount(), self.ui:getCurrentPage()
  local pct = current / pages
  local edition = self.draft.linked and self.draft.linked.edition_pages
  local sent_pct
  for _i, action in ipairs(self.actions) do
    if action.type == "day" and action.sent_at and action.state ~= "superseded" then
      sent_pct = action.payload.pct
      break
    end
  end
  if edition and not self.volume then
    current, pages = PageMapper.mapPct(pct, edition), edition
  end
  return pct, sent_pct, T(_("page %1 of %2"), current, pages)
end

-- Side by side, not overlapped: a TextBoxWidget paints its whole width, the second would wipe the first.
function BookPage:progressBar(width)
  local pct, sent_pct, caption = self:progress()
  local share_w = Plate.scaled(60)
  return VerticalGroup:new { align = "left", Plate.space(16), Plate.bar(pct, sent_pct, width),
    HorizontalGroup:new { Plate.text(caption, 15, width - share_w),
      Plate.text(math.floor(pct * 100 + 0.5) .. "%", 15, share_w, nil, "right") } }
end

local function duration(seconds)
  local hours, minutes = math.floor(seconds / 3600), math.floor(seconds % 3600 / 60)
  return hours > 0 and T(_("%1 h %2 min"), hours, minutes) or T(_("%1 min"), minutes)
end

function BookPage:facts(width)
  local stats = self.stats
  return Plate.tally({ { stats and stats.days or "–", _.plural(stats and stats.days or 0, "day", "days") },
    { stats and duration(stats.seconds) or "–", _("read") },
    { stats and _.date(stats.first.date) or "–", _("started") } }, width, 25)
end

function BookPage:choices(width)
  local draft = self.draft
  return Plate.choices({
    { label = _("Status"), value = CardDraft.STATUS_NAME[draft.status] or "–",
      callback = function() CardChoosers.status(self) end },
    { label = _("Rating"), value = _.number(draft.rating), callback = function() CardChoosers.rating(self) end },
    { label = _("Hardcover book"), value = CardValues.book(draft),
      callback = function() self.plugin:openBookCard(function() self:rebuild() end) end },
  }, width)
end

function BookPage:footerLines()
  local lines = {}
  if self.pending.days > 0 then
    table.insert(lines, _.plural(self.pending.days, "%1 reading day of this book is not sent yet.",
      "%1 reading days of this book are not sent yet."))
  elseif self.pending.records > 0 then
    table.insert(lines, _("Changes to this book are not sent yet."))
  end
  if self.pending.last_sent then
    table.insert(lines, T(_("Last sent %1."), _.date(self.pending.last_sent)))
  end
  return lines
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

-- A read action carries the dates the user chose: the finish when there is one, otherwise the start.
local function historyLabel(action, payload)
  if action.type == "read" and (payload.finished_at or payload.started_at) then
    return payload.finished_at and T(_("Finished · %1"), _.date(payload.finished_at))
      or T(_("Started reading · %1"), _.date(payload.started_at))
  end
  local ACTION_TYPE = { status = _("Status"), read = _("Reading dates"), day = _("Reading day"),
    rating = _("Rating"), quote = _("Quote"), note = _("Note") }
  return (ACTION_TYPE[action.type] or action.type) .. " · " .. _.date(action.occurred_at)
end

-- A flat day (less than a page of the edition) is mentioned only here: the other screens keep silent about it.
local function historyItem(action)
  local ACTION_STATE = { pending = _("waiting to send"), sending = _("sending"), sent = _("sent"),
    failed = _("error, will retry on sync"), skipped = _("synced"), superseded = _("moved to another book"),
    flat = _("goes with a new page") }
  local state = action.state == "skipped" and action.last_error == "flat" and "flat" or action.state
  local payload = action.payload or {}
  local detail = CardDraft.STATUS_NAME[payload.status_id] or payload.rating and _.number(payload.rating)
    or payload.pct and math.floor(payload.pct * 100 + 0.5) .. "%" or payload.entry
  return { text = historyLabel(action, payload) .. (detail and " · " .. detail or ""),
    mandatory = ACTION_STATE[state] or state, callback = function() end }
end

function BookPage:showHistory()
  UIManager:show(Page.list { title = _("History"), subtitle = _.plural(#self.actions, "%1 record", "%1 records"),
    items = _t.map(self.actions, historyItem) })
end

return BookPage
