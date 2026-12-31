local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local InfoMessage = require("ui/widget/infomessage")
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

-- design/CONTRACTS.md «Menu»: items ordered by how often they are used; the screens behind them load on tap.
local HardcoverMenu = {}
HardcoverMenu.__index = HardcoverMenu

function HardcoverMenu:new(o)
  return setmetatable(o, self)
end

function HardcoverMenu:store()
  return self.settings:store()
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

function HardcoverMenu:mainMenu()
  placeInTools("ui/elements/reader_menu_order")
  placeInTools("ui/elements/filemanager_menu_order")
  return {
    text = "Hardcover",
    sorting_hint = "tools", -- without a hint KOReader puts the item in the first tab as "NEW: Hardcover"
    sub_item_table_func = function()
      return self:items()
    end,
  }
end

-- KOReader's TouchMenu draws no right-hand value (it ignores mandatory): the value goes into the label.
local function withValue(text, value)
  return value and value ~= "" and text .. " · " .. value or text
end

function HardcoverMenu:items()
  local store = self:store()
  local records = Token:get() and store:pendingCount()
  local items = { self:syncItem(records) }
  local attention = #store:attention()
  if attention > 0 then
    table.insert(items, { text = T(_("Needs attention (%1)"), attention),
      callback = function() self.plugin:openAttention() end })
  end
  if self.ui.document then
    table.insert(items, { text = T(_("Current book: %1"), _t.dig(self.ui, "doc_props", "display_title") or ""),
      callback = function() self:showBookPage() end })
  end
  table.insert(items, { text = _("Wizard"), callback = function() self.plugin:openWizard() end })
  table.insert(items, { text = _("Settings"), sub_item_table_func = function() return self:settingsItems() end })
  return items
end

-- Without a token (records nil) the journal keeps filling offline; the main action becomes signing in.
function HardcoverMenu:syncItem(records)
  if not records then
    return { text = _("Sign in to Hardcover"),
      callback = function() require("hardcoveroffline/lib/ui/sign_in").show() end }
  end
  if not self:store():hasSuccessfulRun() then
    local books = require("hardcoveroffline/lib/sources/statistics_db"):bookCount()
    return { text = T(_("First sync · %1"), _.plural(books, "%1 book", "%1 books")),
      callback = function() self.plugin:startSync() end }
  end
  local new_books = require("hardcoveroffline/lib/sources/koreader"):newBookCount()
  if records == 0 and new_books == 0 then
    return self:allSentItem()
  end
  local counts = { records > 0 and HardcoverMenu.waitingValue(self:store()) or nil }
  if new_books > 0 then
    table.insert(counts, _.plural(new_books, "%1 new book", "%1 new books"))
  end
  -- With something waiting, the tap shows what goes first; its «Sync now» starts the sync.
  return { text = withValue(_("Sync now"), table.concat(counts, " · ")),
    callback = function()
      if records > 0 then
        self:showPending()
      else
        self.plugin:startSync()
      end
    end }
end

-- «9 reading days»; a book with only a status or a rating waiting has no days to show. nil for a record left
-- in sending by a broken run: it counts in records, but no book waits.
function HardcoverMenu.waitingValue(store)
  local days = store:pendingDays()
  if days > 0 then
    return _.plural(days, "%1 reading day", "%1 reading days")
  end
  local books = #store:pendingBooks()
  return books > 0 and _.plural(books, "%1 book", "%1 books") or nil
end

-- Nothing to send and no new book: a tap answers right away, without turning Wi-Fi on for nothing.
function HardcoverMenu:allSentItem()
  local last_sync = self:store():lastSync()
  return { text = withValue(_("Sync now"), last_sync and T(_("all sent %1"), _.date(last_sync))), keep_menu_open = true,
    callback = function()
      UIManager:show(InfoMessage:new { text = _("Nothing to send: everything is already on Hardcover.") })
    end }
end

function HardcoverMenu:currentBookId()
  return self.ui.document and self.settings:ensureBook(self.ui.document.file)
end

function HardcoverMenu:showBookPage()
  local book_id = self:currentBookId()
  if book_id then
    UIManager:show(require("hardcoveroffline/lib/ui/book_page"):new { book_id = book_id, store = self:store(),
      settings = self.settings, hardcover = self.hardcover, plugin = self.plugin, ui = self.ui }, "full")
  end
end

function HardcoverMenu:showPending()
  require("hardcoveroffline/lib/ui/pending").show { store = self:store(), current_book_id = self:currentBookId(),
    open_book = function() self:showBookPage() end, sync = function() self.plugin:startSync({ agreed = true }) end }
end

function HardcoverMenu:accountItem()
  local expiry = Token:signInExpiry()
  return {
    text = withValue(T(_("Account: %1"), User:name() or _("signed in")), expiry and T(_("expires %1"), _.date(expiry))),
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
    self:daysItem("stale_days", DEFAULT_STALE_DAYS, _("Abandoned threshold: %1"), _("Abandoned threshold, days")),
    self:daysItem("reminder_days", require("hardcoveroffline/lib/reminder").DEFAULT_DAYS,
      _("Remind to sync after: %1"), _("Remind to sync after, days")),
    self:daysItem("snooze_days", require("hardcoveroffline/lib/reminder").DEFAULT_SNOOZE_DAYS,
      _("Ask again after «Not now»: %1"), _("Ask again after «Not now», days"), 1),
    { text = _("Visibility on Hardcover"), sub_item_table_func = function() return self:privacyItems() end },
    { text = _("Confirm status changes"),
      checked_func = function() return self.settings:menuConfirm() end,
      callback = function() self.settings:setMenuConfirm(not self.settings:menuConfirm()) end },
    { text = _("Debug journal"), checked_func = function() return Log.enabled() end,
      callback = function() self.settings:updateSetting("debug_log", not Log.enabled()) end },
    { text = _("Test Wi-Fi"), callback = function() self:testWifi() end },
    { text = _("Export debug journal"), keep_menu_open = true, callback = function() self:exportDebugLog() end },
  }
  if Token:saved() then
    table.insert(items, 1, self:accountItem())
  end
  local last_sync = store:lastSync()
  if last_sync then
    table.insert(items, { text = T(_("Last sync: %1"), _.date(last_sync) .. ", " .. os.date("%H:%M", last_sync)),
      enabled = false })
  end
  table.insert(items, { text = T(_("Version %1"), table.concat(require("hardcoveroffline/lib/version"), ".")),
    enabled = false })
  return items
end

-- The Wi-Fi steps of a sync with nothing to send: connect, one read of the profile, release. For test builds.
function HardcoverMenu:testWifi()
  local AutoWifi = require("hardcoveroffline/lib/auto_wifi")
  self.plugin.sync_offered = true -- as in withNetwork: no offer to send on top when Wi-Fi connects
  Log.event("wifi_test", { step = "start" })
  local before = AutoWifi.state()
  AutoWifi.whenConnected(function()
    require("ui/trapper"):wrap(function()
      local me = require("hardcoveroffline/lib/hardcover_api"):me()
      local released = AutoWifi.release()
      Log.event("wifi_test", { step = "done", answered = me ~= nil, released = released })
      UIManager:show(InfoMessage:new { text = table.concat({
        me and _("Hardcover answered.") or _("Hardcover did not answer."),
        released and _("Wi-Fi was on for the sync and is off again.")
          or _("Wi-Fi was on before the sync and stays on."),
        T(_("Before: %1"), before), T(_("After: %1"), AutoWifi.state()) }, "\n") })
    end)
  end)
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

-- A threshold in days kept in the store's meta, set with a spinner; label has %1 for «30 days».
function HardcoverMenu:daysItem(key, default, label, title, min)
  local store = self:store()
  local function days()
    return tonumber(store:meta(key)) or default
  end
  return {
    text_func = function() return T(label, _.plural(days(), "%1 day", "%1 days")) end,
    keep_menu_open = true,
    callback = function(menu_instance)
      UIManager:show(SpinWidget:new {
        value = days(), value_min = min or 7, value_max = 365, value_step = 1, value_hold_step = 30,
        ok_text = _("Save"), title_text = title,
        callback = function(spin)
          store:meta(key, spin.value)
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
