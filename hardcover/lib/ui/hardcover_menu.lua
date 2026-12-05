local _ = require("gettext")

local Font = require("ui/font")
local UIManager = require("ui/uimanager")

local InfoMessage = require("ui/widget/infomessage")
local Notification = require("ui/widget/notification")
local SpinWidget = require("ui/widget/spinwidget")

local Api = require("hardcover/lib/hardcover_api")
local User = require("hardcover/lib/user")
local _t = require("hardcover/lib/table_util")

local HARDCOVER = require("hardcover/lib/constants/hardcover")
local ICON = require("hardcover/lib/constants/icons")
local SETTING = require("hardcover/lib/constants/settings")
local VERSION = require("hardcover_version")

local DEFAULT_STALE_DAYS = 30

local HardcoverMenu = {}
HardcoverMenu.__index = HardcoverMenu

function HardcoverMenu:new(o)
  return setmetatable(o, self)
end

function HardcoverMenu:mainMenu()
  return {
    enabled_func = function()
      return self.enabled
    end,
    text_func = function()
      return self.ui.document and self.settings:bookLinked() and "Hardcover: " .. ICON.LINK or "Hardcover"
    end,
    sub_item_table_func = function()
      return self:getSubMenuItems(self.ui.document ~= nil)
    end,
  }
end

function HardcoverMenu:getSubMenuItems(book_view)
  local menu_items = {
    book_view and self:linkItem(),
    book_view and self:editionItem(),
    book_view and {
      text = _("Статус"),
      sub_item_table_func = function()
        return self:getStatusSubMenuItems()
      end,
    },
    book_view and self:ratingItem(),
    book_view and {
      text = _("Заметка"),
      callback = function()
        self.hardcover:showJournalDialog("", self.ui:getCurrentPage(), "note")
      end,
      separator = true,
    },
    {
      text = _("Синхронизировать"),
      callback = function()
        self.plugin:startSync()
      end,
    },
    {
      text_func = function()
        return _("Требует внимания") .. " (" .. #self.settings:store():attention() .. ")"
      end,
      callback = function()
        self.plugin:openAttention()
      end,
    },
    {
      text = _("Мастер первой синхронизации"),
      callback = function()
        self.plugin:openWizard()
      end,
      separator = true,
    },
    {
      text = _("Настройки"),
      sub_item_table_func = function()
        return self:getSettingsSubMenuItems()
      end,
    },
    self:aboutItem(),
  }
  return _t.filter(menu_items, function(v)
    return v
  end)
end

function HardcoverMenu:linkItem()
  return {
    text_func = function()
      local hc_book_id = self.settings:getLinkedBookId()
      return hc_book_id and _("Привязана к Hardcover #") .. hc_book_id or _("Привязать книгу")
    end,
    keep_menu_open = true,
    callback = function(menu_instance)
      local force_search = self.settings:bookLinked()
      self.wifi:wifiPrompt(function()
        self.hardcover:showLinkBookDialog(force_search, function()
          menu_instance:updateItems()
        end)
      end)
    end,
  }
end

function HardcoverMenu:editionItem()
  return {
    text_func = function()
      local pages = self.settings:pages()
      return pages and _("Издание: ") .. pages .. _(" стр.") or _("Выбрать издание")
    end,
    enabled_func = function()
      return self.settings:bookLinked()
    end,
    keep_menu_open = true,
    callback = function(menu_instance)
      self.wifi:wifiPrompt(function()
        local editions = Api:findEditions(self.settings:getLinkedBookId(), User:getId())
        self.dialog_manager:buildSearchDialog(
          "Select edition",
          editions,
          { edition_id = self.settings:getLinkedEditionId() },
          function(edition)
            self.hardcover:linkBook(edition)
            menu_instance:updateItems()
          end
        )
      end)
    end,
  }
end

local function notifySaved(saved)
  UIManager:show(Notification:new {
    text = saved and _("Сохранено, уйдёт при синхронизации") or _("Не сохранено"),
  })
end

local STATUS_ITEMS = {
  { ICON.BOOKMARK .. " Want To Read", HARDCOVER.STATUS.TO_READ },
  { ICON.OPEN_BOOK .. " Currently Reading", HARDCOVER.STATUS.READING },
  { ICON.CHECKMARK .. " Read", HARDCOVER.STATUS.FINISHED },
  { ICON.STOP_CIRCLE .. " Did Not Finish", HARDCOVER.STATUS.DNF },
}

function HardcoverMenu:getStatusSubMenuItems()
  local items = {}
  for _i, status in ipairs(STATUS_ITEMS) do
    local label, status_id = status[1], status[2]
    table.insert(items, {
      text = label,
      callback = function()
        self.dialog_manager:maybeConfirm({
          text = label .. "?",
          ok_callback = function()
            notifySaved(self.hardcover:recordStatus(self.ui.document.file, status_id, "user"))
          end,
        })
      end,
    })
  end
  return items
end

function HardcoverMenu:ratingItem()
  return {
    text = _("Оценка"),
    keep_menu_open = true,
    callback = function()
      UIManager:show(SpinWidget:new {
        value = 2.5,
        value_min = 0.5,
        value_max = 5,
        value_step = 0.5,
        value_hold_step = 2,
        precision = "%.1f",
        ok_text = _("Save"),
        title_text = _("Оценка"),
        callback = function(spin)
          notifySaved(self.hardcover:recordRating(spin.value))
        end
      })
    end,
    separator = true,
  }
end

local PRIVACY_LABELS = {
  { "Public", HARDCOVER.PRIVACY.PUBLIC },
  { "Follows", HARDCOVER.PRIVACY.FOLLOWS },
  { "Private", HARDCOVER.PRIVACY.PRIVATE },
}

-- Wizard options live in the store meta: planner and wizard read them there.
function HardcoverMenu:getPrivacySubMenuItems()
  local items = {}
  for _i, privacy in ipairs(PRIVACY_LABELS) do
    table.insert(items, {
      text = privacy[1],
      radio = true,
      checked_func = function()
        return (tonumber(self.settings:store():meta("privacy")) or HARDCOVER.PRIVACY.PUBLIC) == privacy[2]
      end,
      callback = function()
        self.settings:store():meta("privacy", privacy[2])
      end,
    })
  end
  return items
end

function HardcoverMenu:getSettingsSubMenuItems()
  return {
    {
      text = _("Принимать совпадения по ISBN без просмотра"),
      checked_func = function()
        return self.settings:store():meta("isbn_auto_accept") == "1"
      end,
      callback = function()
        local store = self.settings:store()
        store:meta("isbn_auto_accept", store:meta("isbn_auto_accept") == "1" and 0 or 1)
      end,
    },
    {
      text_func = function()
        return _("Брошена, если не открывалась дней: ") .. self:staleDays()
      end,
      keep_menu_open = true,
      callback = function(menu_instance)
        UIManager:show(SpinWidget:new {
          value = self:staleDays(),
          value_min = 7,
          value_max = 365,
          value_step = 1,
          value_hold_step = 30,
          ok_text = _("Save"),
          title_text = _("Порог DNF, дней"),
          callback = function(spin)
            self.settings:store():meta("stale_days", spin.value)
            menu_instance:updateItems()
          end
        })
      end,
    },
    {
      text = _("Видимость на Hardcover"),
      sub_item_table_func = function()
        return self:getPrivacySubMenuItems()
      end,
      separator = true,
    },
    {
      text = "Confirm changes to book read status",
      checked_func = function()
        return self.settings:menuConfirm()
      end,
      callback = function()
        self.settings:setMenuConfirm(not self.settings:menuConfirm())
      end
    },
    {
      text = "Compatibility mode",
      checked_func = function()
        return self.settings:compatibilityMode()
      end,
      callback = function()
        self.settings:updateSetting(SETTING.COMPATIBILITY_MODE, not self.settings:compatibilityMode())
      end,
      hold_callback = function()
        UIManager:show(InfoMessage:new {
          text = [[Disable fancy menu for book and edition search results.

May improve compatibility for some versions of KOReader]],
        })
      end
    }
  }
end

function HardcoverMenu:staleDays()
  return tonumber(self.settings:store():meta("stale_days")) or DEFAULT_STALE_DAYS
end

function HardcoverMenu:aboutItem()
  return {
    text = _("About"),
    keep_menu_open = true,
    callback = function()
      UIManager:show(InfoMessage:new {
        text = "Hardcover Offline Sync\nv" .. table.concat(VERSION, ".") .. [[


Keeps a local reading journal and sends it to Hardcover.app in batches.

Based on github.com/billiam/hardcoverapp.koplugin]],
        face = Font:getFace("cfont", 18),
        show_icon = false,
      })
    end,
  }
end

return HardcoverMenu
