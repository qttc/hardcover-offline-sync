local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")

local _ = require("hardcoveroffline/lib/l10n")

local AutoWifi = {}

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
  NetworkMgr:turnOnWifiAndWaitForConnection(callback)
end

return AutoWifi
