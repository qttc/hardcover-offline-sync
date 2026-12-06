local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local InfoMessage = require("ui/widget/infomessage")
local Notification = require("ui/widget/notification")
local SpinWidget = require("ui/widget/spinwidget")
local UIManager = require("ui/uimanager")
local T = require("ffi/util").template

local _ = require("hardcoveroffline/lib/l10n")
local _t = require("hardcoveroffline/lib/table_util")
local Log = require("hardcoveroffline/lib/debug_log")
local Token = require("hardcoveroffline/lib/token")
local User = require("hardcoveroffline/lib/user")

local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")

local DEFAULT_STALE_DAYS = 30

-- ARCHITECTURE §8: items ordered by how often they are used; the screens behind them load on tap.
local HardcoverMenu = {}
HardcoverMenu.__index = HardcoverMenu

function HardcoverMenu:new(o)
  return setmetatable(o, self)
end

function HardcoverMenu:store()
  return self.settings:store()
end

function HardcoverMenu:mainMenu()
  return {
    text = "Hardcover",
    sorting_hint = "tools", -- without a hint KOReader puts the item in the first tab as "NEW: Hardcover"
    sub_item_table_func = function()
      return self:items()
    end,
  }
end

function HardcoverMenu:items()
  local items = {
    self:syncItem(),
    { text = _("Wizard"), callback = function() self.plugin:openWizard() end },
  }
  local attention = #self:store():attention()
  if attention > 0 then
    table.insert(items, { text = T(_("Needs attention (%1)"), attention),
      callback = function() self.plugin:openAttention() end })
  end
  if self.ui.document then
    table.insert(items, { text = T(_("This book: %1"), _t.dig(self.ui, "doc_props", "display_title") or ""),
      sub_item_table_func = function() return self:bookItems() end })
  end
  -- Import from the PocketBook library joins «More» in v1.5, on PocketBook devices only.
  table.insert(items, { text = _("More"), sub_item_table = {
    { text = _("Settings"), sub_item_table_func = function() return self:settingsItems() end },
  } })
  return items
end

-- Without a token the journal keeps filling offline; the main action becomes signing in.
function HardcoverMenu:syncItem()
  if not Token:get() then
    return { text = _("Sign in to Hardcover"), callback = function() require("hardcoveroffline/lib/ui/sign_in").show() end }
  end
  local store = self:store()
  if not store:hasSuccessfulRun() then
    local books = require("hardcoveroffline/lib/sources/statistics_db"):bookCount()
    return { text = T(_("First sync · %1"), _.plural(books, "%1 book", "%1 books")),
      callback = function() self.plugin:startSync() end }
  end
  return { text = _("Sync now"), mandatory = _.plural(store:pendingCount(), "%1 record", "%1 records"),
    callback = function() self.plugin:startSync() end }
end

function HardcoverMenu:currentBookId()
  return self.ui.document and self.settings:ensureBook(self.ui.document.file)
end

function HardcoverMenu:bookItems()
  return {
    { text_func = function()
        local link = self.settings:currentLink()
        return link and T(_("Linked: %1"), link.title or "Hardcover #" .. link.hc_book_id) or _("Link book")
      end,
      callback = function() self.plugin:openBookCard() end },
    { text = _("Status"), sub_item_table_func = function() return self:statusItems() end },
    self:ratingItem(),
    { text = _("History"), callback = function() self:showHistory() end },
  }
end

local function notifySaved(saved)
  UIManager:show(Notification:new {
    text = saved and _("Saved, will be sent with the next sync") or _("Not saved"),
  })
end

function HardcoverMenu:statusItems()
  local items = {}
  for _i, status in ipairs(require("hardcoveroffline/lib/ui/card_draft").STATUSES) do
    local status_id, label = status[1], status[2]
    local function save()
      notifySaved(self.hardcover:recordStatus(self.ui.document.file, status_id, "user"))
    end
    table.insert(items, { text = label, callback = function()
      if self.settings:menuConfirm() then
        UIManager:show(ConfirmBox:new { text = label .. "?", ok_callback = save })
      else
        save()
      end
    end })
  end
  return items
end

function HardcoverMenu:ratingItem()
  return {
    text = _("Rating"),
    keep_menu_open = true,
    callback = function()
      UIManager:show(SpinWidget:new {
        value = 4, value_min = 0.5, value_max = 5, value_step = 0.5, value_hold_step = 1, precision = "%.1f",
        ok_text = _("Save"), title_text = _("Rating"),
        callback = function(spin)
          notifySaved(self.hardcover:recordRating(spin.value))
        end,
      })
    end,
  }
end

local function historyItem(action)
  local CardDraft = require("hardcoveroffline/lib/ui/card_draft")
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

function HardcoverMenu:showHistory()
  local book_id = self:currentBookId()
  if not book_id then
    return
  end
  local actions = self:store():bookActions(book_id)
  UIManager:show(require("hardcoveroffline/lib/ui/page").list { title = _("History"),
    subtitle = _.plural(#actions, "%1 record", "%1 records"), items = _t.map(actions, historyItem) })
end

function HardcoverMenu:accountItem()
  return {
    text = T(_("Account: %1"), User:name() or _("signed in")),
    keep_menu_open = true,
    callback = function(menu_instance)
      UIManager:show(ConfirmBox:new {
        text = _("Sign out of Hardcover? The journal on the device stays and will be sent after you sign in again."),
        ok_text = _("Sign out"),
        ok_callback = function()
          Token:signOut()
          menu_instance:updateItems()
        end,
      })
    end,
    separator = true,
  }
end

function HardcoverMenu:settingsItems()
  local store = self:store()
  local items = {
    { text = _("Accept ISBN matches without review"),
      checked_func = function() return store:meta("isbn_auto_accept") == "1" end,
      callback = function() store:meta("isbn_auto_accept", store:meta("isbn_auto_accept") == "1" and 0 or 1) end },
    self:staleDaysItem(),
    { text = _("Visibility on Hardcover"), sub_item_table_func = function() return self:privacyItems() end },
    { text = _("Confirm status changes"),
      checked_func = function() return self.settings:menuConfirm() end,
      callback = function() self.settings:setMenuConfirm(not self.settings:menuConfirm()) end },
    { text = _("Debug journal"), checked_func = function() return Log.enabled() end,
      callback = function() self.settings:updateSetting("debug_log", not Log.enabled()) end },
    { text = _("Export debug journal"), keep_menu_open = true, callback = function() self:exportDebugLog() end },
  }
  if Token:saved() then
    table.insert(items, 1, self:accountItem())
  end
  local last_sync = tonumber(store:meta("last_sync"))
  if last_sync then
    table.insert(items, { text = T(_("Last sync: %1"), _.date(last_sync) .. ", " .. os.date("%H:%M", last_sync)),
      enabled = false })
  end
  return items
end

local function readFile(path)
  local file = io.open(path, "rb")
  if not file then
    return ""
  end
  local text = file:read("*a") or ""
  file:close()
  return text
end

-- Next to the KOReader folder, where a USB connection finds it; the rotated older part goes first.
function HardcoverMenu:exportDebugLog()
  local text = readFile(Log.path() .. ".1") .. readFile(Log.path())
  if text == "" then
    return UIManager:show(InfoMessage:new { text = _("The debug journal is empty.") })
  end
  local target = DataStorage:getDataDir() .. "/hardcoveroffline-debug.log"
  local file = io.open(target, "wb")
  if not (file and file:write(text) and file:close()) then
    return UIManager:show(InfoMessage:new { text = T(_("Could not write %1"), target), icon = "notice-warning" })
  end
  UIManager:show(InfoMessage:new { text = T(_("Debug journal saved to %1"), target) })
end

function HardcoverMenu:staleDaysItem()
  local store = self:store()
  local function staleDays()
    return tonumber(store:meta("stale_days")) or DEFAULT_STALE_DAYS
  end
  return {
    text_func = function() return T(_("Abandoned threshold: %1"), _.plural(staleDays(), "%1 day", "%1 days")) end,
    keep_menu_open = true,
    callback = function(menu_instance)
      UIManager:show(SpinWidget:new {
        value = staleDays(), value_min = 7, value_max = 365, value_step = 1, value_hold_step = 30,
        ok_text = _("Save"), title_text = _("Abandoned threshold, days"),
        callback = function(spin)
          store:meta("stale_days", spin.value)
          menu_instance:updateItems()
        end,
      })
    end,
  }
end

-- Unset means the account default, which the engine asks Hardcover for.
function HardcoverMenu:privacyItems()
  local store = self:store()
  local privacy_levels = { { _("Public"), HARDCOVER.PRIVACY.PUBLIC }, { _("Followers"), HARDCOVER.PRIVACY.FOLLOWS },
    { _("Private"), HARDCOVER.PRIVACY.PRIVATE } }
  return _t.map(privacy_levels, function(privacy)
    return { text = privacy[1], radio = true,
      checked_func = function() return tonumber(store:meta("privacy")) == privacy[2] end,
      callback = function() store:meta("privacy", privacy[2]) end }
  end)
end

return HardcoverMenu
