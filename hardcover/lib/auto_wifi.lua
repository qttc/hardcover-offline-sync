local NetworkMgr = require("ui/network/manager")

local AutoWifi = {}
AutoWifi.__index = AutoWifi

function AutoWifi:new(o)
  return setmetatable(o or {}, self)
end

-- callback(wifi_enabled): wifi_enabled is true when this prompt turned Wi-Fi on.
function AutoWifi:wifiPrompt(callback)
  if NetworkMgr:isWifiOn() then
    if callback then
      callback(false)
    end
    return
  end

  if G_reader_settings:isTrue("airplanemode") then
    return
  end

  NetworkMgr:promptWifiOn(callback and function() callback(true) end or nil)
end

function AutoWifi:wifiDisablePrompt()
  NetworkMgr:toggleWifiOff()
end

return AutoWifi
