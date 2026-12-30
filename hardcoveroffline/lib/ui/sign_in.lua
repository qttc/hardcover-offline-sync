local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local NetworkMgr = require("ui/network/manager")
local QRWidget = require("ui/widget/qrwidget")
local TextWidget = require("ui/widget/textwidget")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local T = require("ffi/util").template

local _ = require("hardcoveroffline/lib/l10n")
local Api = require("hardcoveroffline/lib/hardcover_api")
local AutoWifi = require("hardcoveroffline/lib/auto_wifi")
local OAuth = require("hardcoveroffline/lib/oauth")
local Page = require("hardcoveroffline/lib/ui/page")
local Token = require("hardcoveroffline/lib/token")
local User = require("hardcoveroffline/lib/user")

local Screen = Device.screen

local HINT = _("Token: hardcover.app/account/api. You can also put a hardcover_token.txt file with the token into koreader/settings, the plugin picks it up by itself.")
local FAILURE = {
  expired = _("The code has expired. Start signing in again."),
  denied = _("Sign-in was declined on Hardcover."),
}

local SignIn = {}

local function notify(text)
  UIManager:show(InfoMessage:new { text = text })
end

-- Offline the token is only saved; online one `me` request checks it. An invalid one is forgotten by
-- the plugin's API error handler, which also tells the user.
local function signInWithToken(token, on_done)
  Token:save(token)
  local me = NetworkMgr:isConnected() and Api:me()
  AutoWifi.release()
  if me then
    User:remember(me)
  elseif not Token:saved() then
    return
  end
  UIManager:show(InfoMessage:new { text = me and _("Signed in") or _("Token saved, it will be checked on sync"),
    timeout = 2 })
  if on_done then
    on_done()
  end
end

function SignIn.manual(on_done)
  local dialog
  dialog = InputDialog:new {
    title = _("Sign in with a token"),
    description = HINT,
    hint = _("Token"),
    buttons = { {
      { text = _("Cancel"), id = "close", callback = function()
        UIManager:close(dialog)
        AutoWifi.releaseAfterRepaint()
      end },
      { text = _("Sign in"), is_enter_default = true, callback = function()
        local token = Token.clean(dialog:getInputText())
        if token then
          UIManager:close(dialog)
          Trapper:wrap(function() signInWithToken(token, on_done) end)
        end
      end },
    } },
  }
  UIManager:show(dialog)
  dialog:onShowKeyboard()
end

-- One device-code sign-in: the page with the code and a poll every `interval` seconds while it is open.
local Flow = {}
Flow.__index = Flow

function Flow:show()
  local width = Page.contentWidth()
  local qr_size = math.floor(math.min(width, Screen:getHeight() / 3))
  self.page = Page:new { title = _("Sign in to Hardcover"), body = {
      Page.paragraph(_("Enter this code at hardcover.app/link or scan the QR code with your phone:"), width, "cfont"),
      CenterContainer:new { dimen = Geom:new { w = width, h = Screen:scaleBySize(70) },
        TextWidget:new { text = self.device.user_code, face = Font:getFace("tfont", 40), bold = true } },
      CenterContainer:new { dimen = Geom:new { w = width, h = qr_size },
        QRWidget:new { text = self.device.verification_uri_complete, width = qr_size, height = qr_size } },
      Page.paragraph(_("Waiting for confirmation…"), width),
    },
    buttons = { {
      { text = _("Cancel"), callback = function() self:cancel() end },
      { text = _("Enter token manually"), callback = function()
        self:close()
        SignIn.manual(self.on_done)
      end },
    } },
    close_callback = function() self:cancel() end,
  }
  -- The poll timer dies with the page however it goes: closed by us, by KOReader, or on suspend.
  self.page.onCloseWidget = function(page)
    UIManager:unschedule(self.tick)
    self.page = nil
    Page.onCloseWidget(page)
  end
  self.page.onSuspend = function()
    self:close()
    AutoWifi.release()
  end
  self.tick = function() Trapper:wrap(function() self:poll() end) end
  UIManager:show(self.page, "full")
  UIManager:scheduleIn(self.device.interval, self.tick)
end

function Flow:close()
  UIManager:unschedule(self.tick)
  local page = self.page
  self.page = nil
  if page then
    UIManager:close(page, "full")
  end
end

-- The sign-in ends here: close() alone hands over to the token dialog or to finish, which still need Wi-Fi.
function Flow:cancel()
  self:close()
  AutoWifi.releaseAfterRepaint()
end

function Flow:poll()
  local tokens, step = OAuth.poll(self.device)
  if not self.page then
    return
  end
  if tokens then
    return self:finish(tokens)
  end
  if step == "wait" then
    return UIManager:scheduleIn(self.device.interval, self.tick)
  end
  self:cancel()
  notify(FAILURE[step] or T(_("Hardcover did not accept the sign-in: %1"), step))
end

function Flow:finish(tokens)
  Token:saveOAuth(tokens)
  self:close()
  local me = Api:me()
  AutoWifi.release()
  if me then
    User:remember(me)
  end
  notify(me and T(_("Signed in: %1"), me.username) or _("Signed in"))
  if self.on_done then
    self.on_done()
  end
end

local function start(on_done)
  Trapper:wrap(function()
    local device = OAuth.startDevice()
    if not device then
      AutoWifi.release()
      notify(_("Could not reach Hardcover. Check Wi-Fi and try again."))
      return
    end
    setmetatable({ device = device, on_done = on_done }, Flow):show()
  end)
end

function SignIn.show(on_done)
  AutoWifi.whenConnected(function() start(on_done) end)
end

return SignIn
