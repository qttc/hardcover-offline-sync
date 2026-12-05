local DataStorage = require("datastorage")
local Dispatcher = require("dispatcher")
local logger = require("logger")
local time = require("ui/time")

local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")

local InfoMessage = require("ui/widget/infomessage")
local WidgetContainer = require("ui/widget/container/widgetcontainer")

local _ = require("hardcoveroffline/lib/l10n")
local _t = require("hardcoveroffline/lib/table_util")
local Api = require("hardcoveroffline/lib/hardcover_api")
local AutoWifi = require("hardcoveroffline/lib/auto_wifi")
local Hardcover = require("hardcoveroffline/lib/hardcover")
local HardcoverSettings = require("hardcoveroffline/lib/hardcover_settings")
local Token = require("hardcoveroffline/lib/token")
local User = require("hardcoveroffline/lib/user")

local HardcoverMenu = require("hardcoveroffline/lib/ui/hardcover_menu")

local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")

local HardcoverApp = WidgetContainer:extend {
  name = "hardcoveroffline",
  is_doc_only = false,
}

local HIGHLIGHT_MENU_NAME = "13_0_make_hardcover_highlight_item"

local STATUS_BY_SUMMARY = {
  complete = HARDCOVER.STATUS.FINISHED,
  reading = HARDCOVER.STATUS.READING,
  abandoned = HARDCOVER.STATUS.DNF,
}

function HardcoverApp:init()
  self.settings = HardcoverSettings:new(
    ("%s/%s"):format(DataStorage:getSettingsDir(), "hardcoveroffline_settings.lua"),
    self.ui
  )
  User.settings = self.settings
  Token.settings = self.settings
  Api.on_error = function(err)
    self:onApiError(err)
  end

  self.wifi = AutoWifi:new()
  self.hardcover = Hardcover:new { settings = self.settings, ui = self.ui }
  self.menu = HardcoverMenu:new { plugin = self, hardcover = self.hardcover, settings = self.settings, ui = self.ui }

  Dispatcher:registerAction("hardcover_link", {
    category = "none",
    event = "HardcoverLink",
    title = _("Hardcover: Link book"),
    general = true,
  })
  Dispatcher:registerAction("hardcover_sync", {
    category = "none",
    event = "HardcoverSync",
    title = _("Hardcover: Sync"),
    general = true,
  })
  self.ui.menu:registerToMainMenu(self)
end

-- An invalid token is forgotten once: the menu offers «Sign in to Hardcover» again, the journal keeps working.
function HardcoverApp:onApiError(err)
  local message = type(err) == "table" and err.message or tostring(err)
  local invalid = _t.dig(err, "extensions", "code") == HARDCOVER.ERROR.JWT or message:find("JWT", 1, true)
    or message:find(HARDCOVER.ERROR.TOKEN, 1, true)
  if invalid and Token:saved() then
    Token:forget()
    UIManager:show(InfoMessage:new {
      text = _("The Hardcover token is no longer valid. Sign in again: Hardcover → Sign in to Hardcover."),
      icon = "notice-warning",
    })
  end
end

function HardcoverApp:addToMainMenu(menu_items)
  menu_items.hardcover = self.menu:mainMenu()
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

-- The confirmation screen of sync_progress is the only way anything leaves the device.
function HardcoverApp:runSync(services)
  require("hardcoveroffline/lib/ui/sync_progress"):new(services):confirmAndRun()
end

-- Wi-Fi turned on outside KOReader sends no event, so open, resume and connect all ask; once per instance.
function HardcoverApp:offerSync()
  if self.sync_offered or not NetworkMgr:isConnected() or not Token:get() then
    return
  end
  if self.settings:store():pendingCount() > 0 then
    self.sync_offered = true
    self:runSync(self:syncServices())
  end
end

function HardcoverApp:withNetwork(open)
  self.sync_offered = true
  self.wifi:wifiPrompt(function()
    open(self:syncServices())
  end)
end

-- New books go through their cards first, then everything is sent.
function HardcoverApp:startSync()
  self:withNetwork(function(services)
    require("hardcoveroffline/lib/ui/wizard"):new(services):show(function()
      self:runSync(services)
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
function HardcoverApp:openBookCard()
  local book_id = self.ui.document and self.settings:ensureBook(self.ui.document.file)
  if not book_id then
    return
  end
  self:withNetwork(function(services)
    local item = services.store:planItem(book_id)
    if not (item and item.candidates) and not services.store:activeLink(book_id) then
      services.matcher:matchAll({ book_id })
    end
    require("hardcoveroffline/lib/ui/book_card").open(services, services.store:book(book_id))
  end)
end

function HardcoverApp:onHardcoverSync()
  self:startSync()
end

function HardcoverApp:onHardcoverLink()
  self:openBookCard()
end

function HardcoverApp:onReaderReady()
  self:registerHighlight()
  self:offerSync()
end

function HardcoverApp:onResume()
  self:offerSync()
end

function HardcoverApp:onNetworkConnected()
  self:offerSync()
end

-- The engine waits for the limiter on a scheduled task: stopping it unschedules that task.
function HardcoverApp:onSuspend()
  if self.engine then
    self.engine:stop()
  end
end

-- Days are copied from statistics on close, so a reset or disabled statistics plugin later loses nothing.
function HardcoverApp:onCloseDocument()
  local md5 = self.ui.doc_settings and self.ui.doc_settings:readSetting("partial_md5_checksum")
  local store = md5 and self.settings:store()
  local book = store and store:bookByMd5(md5)
  if not (book and store:activeLink(book.id)) then
    return
  end
  local started = time.now()
  local ok, err = pcall(store.transaction, store, function()
    require("hardcoveroffline/lib/sources/koreader"):deriveDays(md5, self.ui)
  end)
  if not ok then
    logger.warn("Hardcover: deriveDays failed", err)
  end
  logger.dbg("Hardcover: deriveDays", time.to_ms(time.since(started)), "ms")
end

function HardcoverApp:onEndOfBook()
  local action = G_reader_settings:readSetting("end_document_action")
  if G_reader_settings:isTrue("end_document_auto_mark") or action == "mark_read" then
    self.hardcover:recordStatus(self.ui.document.file, HARDCOVER.STATUS.FINISHED, "ko")
  end
end

function HardcoverApp:onDocSettingsItemsChanged(file, doc_settings)
  local status = STATUS_BY_SUMMARY[_t.dig(doc_settings, "summary", "status")]
  if status and file then
    self.hardcover:recordStatus(file, status, "ko")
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
  self:onSuspend()
  self.engine = nil
  Api.on_error = nil
  self.settings.ui = nil
  self.ui = nil
  self.menu.ui = nil
  self.hardcover.ui = nil
end

return HardcoverApp
