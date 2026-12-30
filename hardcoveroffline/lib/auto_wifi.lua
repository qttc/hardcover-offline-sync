local InfoMessage = require("ui/widget/infomessage")
local Device = require("device")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")

local _ = require("hardcoveroffline/lib/l10n")

-- turned_on: this plugin turned Wi-Fi on for the current action; release() turns it off again when it is over.
local AutoWifi = { turned_on = false }

-- KOReader's PocketBook turnOffWifi only disconnects: the radio stays powered and the status bar keeps the Wi-Fi
-- icon on (device find 09.12). turnOnWifi powers it with WiFiPower(1), this undoes that.
local function powerOffRadio()
  if Device:isPocketBook() then
    require("ffi/inkview").WiFiPower(0)
  end
end

-- KOReader closes its «Connecting…» message with the attempt still pending on success and already dropped on failure.
local function powerOffOnFailure(connecting)
  connecting.onCloseWidget = function(widget)
    if not NetworkMgr.pending_connection then
      AutoWifi.turned_on = false
      powerOffRadio()
    end
    return InfoMessage.onCloseWidget(widget)
  end
end

-- The user's tap on a network action is the consent: no second «Turn on Wi-Fi?» ask. The check is a live
-- connection: PocketBook drops it in sleep while its Wi-Fi stays on, and the power flag alone made the plugin
-- ask to turn on a Wi-Fi that was on. turnOnWifiAndWaitForConnection reconnects and shows «Connecting to Wi-Fi…».
function AutoWifi.whenConnected(callback)
  if NetworkMgr:isConnected() then
    return callback()
  end
  if G_reader_settings:isTrue("airplanemode") then
    return UIManager:show(InfoMessage:new { text = _("Airplane mode is on: turn it off to reach Hardcover.") })
  end
  -- KOReader drops the callback of a second attempt without a word.
  if NetworkMgr.pending_connection then
    return UIManager:show(InfoMessage:new { text = _("Wi-Fi is still connecting. Try again in a minute.") })
  end
  -- KOReader still counts Wi-Fi as on after sleep dropped its connection: that one is the user's and stays on.
  local ours = AutoWifi.turned_on or not NetworkMgr:getWifiState()
  local connecting = NetworkMgr:turnOnWifiAndWaitForConnection(function()
    AutoWifi.turned_on = ours
    callback()
  end)
  if connecting and ours then
    powerOffOnFailure(connecting)
  end
end

-- Wi-Fi the user turned on stays on. Returns true when it turned Wi-Fi off, for the sync result to say so.
function AutoWifi.release()
  if not AutoWifi.turned_on then
    return false
  end
  AutoWifi.turned_on = false
  NetworkMgr:disableWifi()
  powerOffRadio()
  return true
end

return AutoWifi
