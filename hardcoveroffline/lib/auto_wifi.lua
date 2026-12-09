local InfoMessage = require("ui/widget/infomessage")
local Device = require("device")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")

local _ = require("hardcoveroffline/lib/l10n")

-- turned_on: this plugin turned Wi-Fi on for the current action; release() turns it off again when it is over.
local AutoWifi = { turned_on = false }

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
  NetworkMgr:turnOnWifiAndWaitForConnection(function()
    AutoWifi.turned_on = true
    callback()
  end)
end

-- Wi-Fi the user turned on stays on. Returns true when it turned Wi-Fi off, for the sync result to say so.
function AutoWifi.release()
  if not AutoWifi.turned_on then
    return false
  end
  AutoWifi.turned_on = false
  NetworkMgr:disableWifi()
  -- KOReader's PocketBook turnOffWifi only disconnects: the radio stays powered and the status bar keeps the
  -- Wi-Fi icon on (device find 09.12). turnOnWifi powers it with WiFiPower(1), this undoes that.
  if Device:isPocketBook() then
    require("ffi/inkview").WiFiPower(0)
  end
  return true
end

return AutoWifi
