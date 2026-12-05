local _ = require("gettext")

local ConfirmBox = require("ui/widget/confirmbox")
local Notification = require("ui/widget/notification")
local SpinWidget = require("ui/widget/spinwidget")
local UIManager = require("ui/uimanager")

local _t = require("hardcover/lib/table_util")
local Token = require("hardcover/lib/token")
local User = require("hardcover/lib/user")

local HARDCOVER = require("hardcover/lib/constants/hardcover")

local DEFAULT_STALE_DAYS = 30
local ACTION_TYPE = { status = "Статус", read = "Даты чтения", day = "День чтения", rating = "Оценка",
  quote = "Цитата", note = "Заметка" }
local ACTION_STATE = { pending = "ждёт отправки", sending = "отправляется", sent = "отправлено", failed = "ошибка",
  skipped = "уже на Hardcover", superseded = "заменено" }
local PRIVACY = { { "Все", HARDCOVER.PRIVACY.PUBLIC }, { "Подписчики", HARDCOVER.PRIVACY.FOLLOWS },
  { "Только я", HARDCOVER.PRIVACY.PRIVATE } }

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
    sub_item_table_func = function()
      return self:items()
    end,
  }
end

function HardcoverMenu:items()
  local items = {
    self:syncItem(),
    { text = _("Мастер"), callback = function() self.plugin:openWizard() end },
  }
  local attention = #self:store():attention()
  if attention > 0 then
    table.insert(items, { text = _("Требует внимания") .. " (" .. attention .. ")",
      callback = function() self.plugin:openAttention() end })
  end
  if self.ui.document then
    table.insert(items, { text = _("Эта книга: ") .. (_t.dig(self.ui, "doc_props", "display_title") or ""),
      sub_item_table_func = function() return self:bookItems() end })
  end
  -- Import from the PocketBook library joins «Ещё» in v1.5, on PocketBook devices only.
  table.insert(items, { text = _("Ещё"), sub_item_table = {
    { text = _("Настройки"), sub_item_table_func = function() return self:settingsItems() end },
  } })
  return items
end

-- Without a token the journal keeps filling offline; the main action becomes signing in.
function HardcoverMenu:syncItem()
  if not Token:get() then
    return { text = _("Войти в Hardcover"), callback = function() require("hardcover/lib/ui/sign_in").show() end }
  end
  local store = self:store()
  if not store:hasSuccessfulRun() then
    local books = require("hardcover/lib/sources/statistics_db"):bookCount()
    return { text = string.format(_("Первая синхронизация · %d книг"), books),
      callback = function() self.plugin:startSync() end }
  end
  return { text = _("Синхронизировать"), mandatory = string.format(_("%d записей"), store:pendingCount()),
    callback = function() self.plugin:startSync() end }
end

function HardcoverMenu:currentBookId()
  return self.ui.document and self.settings:ensureBook(self.ui.document.file)
end

function HardcoverMenu:bookItems()
  return {
    { text_func = function()
        local link = self.settings:currentLink()
        return link and _("Привязка: ") .. (link.title or "Hardcover #" .. link.hc_book_id) or _("Привязать книгу")
      end,
      callback = function() self.plugin:openBookCard() end },
    { text = _("Статус"), sub_item_table_func = function() return self:statusItems() end },
    self:ratingItem(),
    { text = _("История"), callback = function() self:showHistory() end },
  }
end

local function notifySaved(saved)
  UIManager:show(Notification:new {
    text = saved and _("Сохранено, уйдёт при синхронизации") or _("Не сохранено"),
  })
end

function HardcoverMenu:statusItems()
  local items = {}
  for _i, status in ipairs(require("hardcover/lib/ui/card_draft").STATUSES) do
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
    text = _("Оценка"),
    keep_menu_open = true,
    callback = function()
      UIManager:show(SpinWidget:new {
        value = 4, value_min = 0.5, value_max = 5, value_step = 0.5, value_hold_step = 1, precision = "%.1f",
        ok_text = _("Сохранить"), title_text = _("Оценка"),
        callback = function(spin)
          notifySaved(self.hardcover:recordRating(spin.value))
        end,
      })
    end,
  }
end

local function historyItem(action)
  local CardDraft = require("hardcover/lib/ui/card_draft")
  local payload = action.payload or {}
  local detail = CardDraft.STATUS_NAME[payload.status_id] or payload.rating and CardDraft.formatRating(payload.rating)
    or payload.pct and math.floor(payload.pct * 100 + 0.5) .. "%" or payload.entry
  return { text = (ACTION_TYPE[action.type] or action.type) .. " · " .. CardDraft.formatDate(action.occurred_at)
    .. (detail and " · " .. detail or ""), mandatory = ACTION_STATE[action.state] or action.state,
    callback = function() end }
end

function HardcoverMenu:showHistory()
  local book_id = self:currentBookId()
  if not book_id then
    return
  end
  local actions = self:store():bookActions(book_id)
  UIManager:show(require("hardcover/lib/ui/page").list { title = _("История"),
    subtitle = string.format(_("%d записей"), #actions), items = _t.map(actions, historyItem) })
end

function HardcoverMenu:accountItem()
  return {
    text = _("Аккаунт: ") .. (User:name() or _("вход выполнен")),
    keep_menu_open = true,
    callback = function(menu_instance)
      UIManager:show(ConfirmBox:new {
        text = _("Выйти из Hardcover? Журнал на устройстве сохранится и уйдёт после нового входа."),
        ok_text = _("Выйти"),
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
    { text = _("Принимать совпадения по ISBN без просмотра"),
      checked_func = function() return store:meta("isbn_auto_accept") == "1" end,
      callback = function() store:meta("isbn_auto_accept", store:meta("isbn_auto_accept") == "1" and 0 or 1) end },
    self:staleDaysItem(),
    { text = _("Видимость на Hardcover"), sub_item_table_func = function() return self:privacyItems() end },
    { text = _("Спрашивать подтверждение смены статуса"),
      checked_func = function() return self.settings:menuConfirm() end,
      callback = function() self.settings:setMenuConfirm(not self.settings:menuConfirm()) end },
  }
  if Token:saved() then
    table.insert(items, 1, self:accountItem())
  end
  return items
end

function HardcoverMenu:staleDaysItem()
  local store = self:store()
  local function staleDays()
    return tonumber(store:meta("stale_days")) or DEFAULT_STALE_DAYS
  end
  return {
    text_func = function() return _("Брошена, если не открывалась дней: ") .. staleDays() end,
    keep_menu_open = true,
    callback = function(menu_instance)
      UIManager:show(SpinWidget:new {
        value = staleDays(), value_min = 7, value_max = 365, value_step = 1, value_hold_step = 30,
        ok_text = _("Сохранить"), title_text = _("Порог «Брошено», дней"),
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
  return _t.map(PRIVACY, function(privacy)
    return { text = privacy[1], radio = true,
      checked_func = function() return tonumber(store:meta("privacy")) == privacy[2] end,
      callback = function() store:meta("privacy", privacy[2]) end }
  end)
end

return HardcoverMenu
