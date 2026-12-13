local DataStorage = require("datastorage")
local Dispatcher = require("dispatcher")
local logger = require("logger")
local time = require("ui/time")
local T = require("ffi/util").template

local NetworkMgr = require("ui/network/manager")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")

local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local WidgetContainer = require("ui/widget/container/widgetcontainer")

local _ = require("hardcoveroffline/lib/l10n")
local _t = require("hardcoveroffline/lib/table_util")
local Api = require("hardcoveroffline/lib/hardcover_api")
local AutoWifi = require("hardcoveroffline/lib/auto_wifi")
local Hardcover = require("hardcoveroffline/lib/hardcover")
local Log = require("hardcoveroffline/lib/debug_log")
local HardcoverSettings = require("hardcoveroffline/lib/hardcover_settings")
local Token = require("hardcoveroffline/lib/token")
local User = require("hardcoveroffline/lib/user")

local HardcoverMenu = require("hardcoveroffline/lib/ui/hardcover_menu")

local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")

local HardcoverApp = WidgetContainer:extend {
  name = "hardcoveroffline",
  is_doc_only = false,
}

local HIGHLIGHT_MENU_NAME = "13_0_make_hardcoveroffline_highlight_item"

function HardcoverApp:init()
  local started = time.now()
  self.settings = HardcoverSettings:new(
    ("%s/%s"):format(DataStorage:getSettingsDir(), "hardcoveroffline_settings.lua"),
    self.ui
  )
  User.settings = self.settings
  Token.settings = self.settings
  Log.settings = self.settings
  Api.on_error = function(err)
    self:onApiError(err)
  end

  self.hardcover = Hardcover:new { settings = self.settings, ui = self.ui }
  self.menu = HardcoverMenu:new { plugin = self, hardcover = self.hardcover, settings = self.settings, ui = self.ui }

  Dispatcher:registerAction("hardcoveroffline_link", {
    category = "none",
    event = "HardcoverOfflineLink",
    title = _("Hardcover: Link book"),
    general = true,
  })
  Dispatcher:registerAction("hardcoveroffline_sync", {
    category = "none",
    event = "HardcoverOfflineSync",
    title = _("Hardcover: Sync"),
    general = true,
  })
  self.ui.menu:registerToMainMenu(self)
  Log.event("init", { ms = time.to_ms(time.since(started)), lang = G_reader_settings:readSetting("language") or "en",
    version = table.concat(require("hardcoveroffline/lib/version"), ".") })
end

-- A rejected JWT gets one refresh first; only a dead refresh chain (invalid_grant) forgets the account, then the
-- menu offers «Sign in to Hardcover» again and the journal keeps working. ERROR.TOKEN is that verdict already.
function HardcoverApp:onApiError(err)
  local message = type(err) == "table" and err.message or tostring(err)
  local dead = message:find(HARDCOVER.ERROR.TOKEN, 1, true)
  local invalid = dead or _t.dig(err, "extensions", "code") == HARDCOVER.ERROR.JWT or message:find("JWT", 1, true)
  if not (invalid and Token:saved()) then
    return
  end
  if not dead then
    local refreshed, refresh_err = Token:tryRefreshOnce()
    if refreshed or refresh_err ~= "invalid_grant" then
      return
    end
  end
  Token:forget()
  UIManager:show(InfoMessage:new {
    text = _("The Hardcover token is no longer valid. Sign in again: Hardcover → Sign in to Hardcover."),
    icon = "notice-warning",
  })
end

-- Second in Tools, right after Reading insights (first without it). Insights moves itself to the top a second
-- after start; placed after it or first, Hardcover ends up second either way.
local function placeInTools(order_module)
  local ok, order = pcall(require, order_module)
  local tools = ok and order.tools
  if not tools then
    return
  end
  local at = 1
  for i = #tools, 1, -1 do
    if tools[i] == "hardcoveroffline" then
      table.remove(tools, i)
    end
  end
  for i, key in ipairs(tools) do
    if key == "reading_insights_popup" then
      at = i + 1
    end
  end
  table.insert(tools, at, "hardcoveroffline")
end

function HardcoverApp:addToMainMenu(menu_items)
  placeInTools("ui/elements/reader_menu_order")
  placeInTools("ui/elements/filemanager_menu_order")
  menu_items.hardcoveroffline = self.menu:mainMenu()
end

function HardcoverApp:syncServices()
  local Engine = require("hardcoveroffline/lib/sync/engine")
  local Limiter = require("hardcoveroffline/lib/sync/limiter")
  local Matcher = require("hardcoveroffline/lib/matcher")
  local Planner = require("hardcoveroffline/lib/sync/planner")
  local store, user_id = self.settings:store(), User:getId()
  self.engine = Engine:new { store = store, api = Api, limiter = Limiter:new {} }
  return {
    store = store,
    matcher = Matcher:new { store = store, api = Api, user_id = user_id },
    planner = Planner:new { store = store, api = Api, user_id = user_id },
    engine = self.engine,
  }
end

-- A confirmation in sync_progress or the offer below is the only way anything leaves the device.
function HardcoverApp:runSync(services, opts)
  require("hardcoveroffline/lib/ui/sync_progress"):new(services):confirmAndRun(opts)
end

-- Wi-Fi turned on outside KOReader sends no event, so open, resume and connect all ask; once per instance, and
-- not at all for a week after «In a week»: the plugin loads again for every book and would ask on each.
-- The ask reads the local journal only: no request goes out before the user agrees.
function HardcoverApp:offerSync()
  if self.sync_offered or not NetworkMgr:isConnected() or not Token:get() then
    return
  end
  local store, Reminder = self.settings:store(), require("hardcoveroffline/lib/reminder")
  if Reminder.snoozed(store) or store:pendingCount() == 0 then
    return
  end
  self.sync_offered = true
  UIManager:show(ConfirmBox:new {
    text = T(_("Hardcover: %1 waiting to send. Send now?\n\nYou can stop at any time."),
      Reminder.what(store:pendingSince().days)),
    -- Not dismissable: KOReader calls cancel_callback on a tap outside too, and a stray tap would snooze a week.
    ok_text = _("Send"), cancel_text = _("In a week"), dismissable = false,
    ok_callback = function()
      Trapper:wrap(function() self:runSync(self:syncServices(), { agreed = true }) end)
    end,
    cancel_callback = function() Reminder.snooze(store) end,
  })
end

-- The user id may be fetched on the first sync, so the services are built inside Trapper too.
function HardcoverApp:withNetwork(open)
  self.sync_offered = true
  AutoWifi.whenConnected(function()
    Trapper:wrap(function() open(self:syncServices()) end)
  end)
end

-- New books go through their cards first, then everything is sent. The send builds the plan again: the
-- matcher's ISBN auto-accepts are decisions made after the wizard's build.
-- opts.agreed: the user saw what goes and tapped Sync now on waiting to send, no second ask.
function HardcoverApp:startSync(opts)
  self:withNetwork(function(services)
    require("hardcoveroffline/lib/ui/wizard"):new(services):show(function()
      self:runSync(services, { reuse_fresh = true, agreed = opts and opts.agreed })
    end)
  end)
end

function HardcoverApp:openWizard()
  self:withNetwork(function(services)
    require("hardcoveroffline/lib/ui/wizard"):new(services):show()
  end)
end

function HardcoverApp:openAttention()
  self:withNetwork(function(services)
    require("hardcoveroffline/lib/ui/attention"):new(services):show()
  end)
end

-- The same card as in the wizard, for the open book; a book never matched is matched first.
function HardcoverApp:openBookCard(on_saved)
  local book_id = self.ui.document and self.settings:ensureBook(self.ui.document.file)
  if not book_id then
    return
  end
  self:withNetwork(function(services)
    local item = services.store:planItem(book_id)
    if not (item and item.candidates) and not services.store:activeLink(book_id) then
      services.matcher:matchAll({ book_id })
    end
    require("hardcoveroffline/lib/ui/book_card").open(services, services.store:book(book_id), on_saved)
  end)
end

function HardcoverApp:onHardcoverOfflineSync()
  self:startSync()
end

function HardcoverApp:onHardcoverOfflineLink()
  self:openBookCard()
end

function HardcoverApp:onReaderReady()
  self:registerHighlight()
  self:offerSync()
end

function HardcoverApp:onResume()
  self:offerSync()
  self:remind()
end

function HardcoverApp:onNetworkConnected()
  self:offerSync()
end

-- The engine waits for the limiter on a scheduled task: stopping it unschedules that task.
function HardcoverApp:stopEngine()
  if self.engine then
    self.engine:stop()
  end
end

-- The reader usually goes to sleep with the book open: its days are recorded on sleep as well as on close.
function HardcoverApp:onSuspend()
  self:stopEngine()
  if self.ui.document then
    self:recordDays("suspend")
  end
end

-- The book page keeps the open book's cover until the book closes; its module is loaded only once it was opened.
local function freeCover()
  local book_page = package.loaded["hardcoveroffline/lib/ui/book_page"]
  return book_page and book_page.freeCover()
end

function HardcoverApp:onCloseDocument()
  freeCover()
  self:recordDays("close")
  self:remind()
end

-- Days are copied from statistics, so a reset or disabled statistics plugin later loses nothing.
function HardcoverApp:recordDays(on)
  local md5 = self.ui.doc_settings and self.ui.doc_settings:readSetting("partial_md5_checksum")
  local store = md5 and self.settings:store()
  local book = store and store:bookByMd5(md5)
  if book and store:activeLink(book.id) then
    local started, days = time.now(), {}
    local ok, err = pcall(store.transaction, store, function()
      days = require("hardcoveroffline/lib/sources/koreader"):deriveDays(md5, self.ui)
    end)
    if not ok then
      logger.warn("Hardcover: deriveDays failed", err)
      Log.event("error", { where = "close_book", message = err })
    end
    local ms = time.to_ms(time.since(started))
    logger.dbg("Hardcover: deriveDays", ms, "ms")
    Log.event("close_book", { book_id = book.id, days = #days, ms = ms, on = on })
  end
end

-- Shown on the next tick: the file manager opens after the close and would cover a message shown now.
function HardcoverApp:remind()
  local started = time.now()
  local ok, text = pcall(require("hardcoveroffline/lib/reminder").due, self.settings:store(), Token)
  if not ok then
    return Log.event("error", { where = "reminder", message = tostring(text):sub(1, 200) })
  end
  if text then
    Log.event("reminder", { ms = time.to_ms(time.since(started)) })
    UIManager:nextTick(function()
      UIManager:show(InfoMessage:new { text = text, timeout = 5 })
    end)
  end
end

function HardcoverApp:onEndOfBook()
  local action = G_reader_settings:readSetting("end_document_action")
  if G_reader_settings:isTrue("end_document_auto_mark") or action == "mark_read" then
    self.hardcover:recordStatus(self.ui.document.file, HARDCOVER.STATUS.FINISHED, "ko")
  end
end

-- Registered without a store query: opening a book stays free, the link is checked on tap.
function HardcoverApp:registerHighlight()
  self.ui.highlight:addToHighlightDialog(HIGHLIGHT_MENU_NAME, function(this)
    return {
      text = _("Hardcover quote"),
      callback = function()
        local selected_text = this.selected_text
        local raw_page = selected_text.pos0.page
          or self.ui.document:getPageFromXPointer(selected_text.pos0)
        this:onClose()
        self.hardcover:showJournalDialog(selected_text.text, raw_page, "quote")
      end,
    }
  end)
end

function HardcoverApp:onCloseWidget()
  freeCover()
  self:stopEngine()
  self.engine = nil
  -- finalizes the prepared statements; the next user (file manager instance) reopens lazily
  local store = package.loaded["hardcoveroffline/lib/store"]
  if store then
    store:close()
  end
  Api.on_error = nil
  self.settings.ui = nil
  self.ui = nil
  self.menu.ui = nil
  self.hardcover.ui = nil
end

return HardcoverApp
