local _ = require("gettext")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")

local Api = require("hardcover/lib/hardcover_api")
local Token = require("hardcover/lib/token")
local User = require("hardcover/lib/user")

local HINT = _("Токен – на hardcover.app/account/api. Можно не вводить: положите файл hardcover_token.txt с токеном "
  .. "в папку koreader/settings, плагин заберёт его сам.")

local SignIn = {}

-- Offline the token is only saved; online one `me` request checks it. An invalid one is forgotten by
-- the plugin's API error handler, which also tells the user.
local function signIn(token, on_done)
  Token:save(token)
  local me = NetworkMgr:isConnected() and Api:me()
  if me then
    User:remember(me)
  elseif not Token:saved() then
    return
  end
  UIManager:show(InfoMessage:new { text = me and _("Вход выполнен") or _("Токен сохранён, проверим при синхронизации"),
    timeout = 2 })
  if on_done then
    on_done()
  end
end

function SignIn.show(on_done)
  local dialog
  dialog = InputDialog:new {
    title = _("Войти в Hardcover"),
    description = HINT,
    hint = _("Токен"),
    buttons = { {
      { text = _("Отмена"), id = "close", callback = function() UIManager:close(dialog) end },
      { text = _("Войти"), is_enter_default = true, callback = function()
        local token = Token.clean(dialog:getInputText())
        if token then
          UIManager:close(dialog)
          signIn(token, on_done)
        end
      end },
    } },
  }
  UIManager:show(dialog)
  dialog:onShowKeyboard()
end

return SignIn
