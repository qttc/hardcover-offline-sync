local InfoMessage = require("ui/widget/infomessage")
local Device = require("device")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")

local _ = require("hardcoveroffline/lib/l10n")
local Log = require("hardcoveroffline/lib/debug_log")

-- turned_on: this plugin turned Wi-Fi on for the current action; release() turns it off again when it is over.
local AutoWifi = { turned_on = false }

-- The network switch of the PocketBook settings: 1 on, 0 or -1 off, nil when the firmware has no such call. Unlike
-- QueryNetwork() it tells «off» (PB634). In the SDK header, not in KOReader's.
local function netMgrStatus()
  pcall(function() require("ffi").cdef("int NetMgr(int status); int NetMgrStatus(void);") end)
  local ok, status = pcall(function() return tonumber(require("ffi/inkview").NetMgrStatus()) end)
  return ok and status or nil
end

local function probe(fields)
  fields.network = ("0x%04x"):format(require("ffi/inkview").QueryNetwork())
  fields.netmgr = netMgrStatus() or "none"
  local file = io.open("/sys/class/net/eth0/operstate") -- the interface is gone while the radio is off
  fields.eth0 = file and file:read("*l") or "none"
  if file then
    file:close()
  end
end

-- One «wifi» line of the debug journal.
function AutoWifi.note(step, fields)
  fields = fields or {}
  fields.step = step
  if Device:isPocketBook() then
    probe(fields)
  end
  Log.event("wifi", fields)
end

-- KOReader's PocketBook turnOffWifi only disconnects: the radio stays powered and the status bar keeps the Wi-Fi
-- icon on (device find 09.12). turnOnWifi powers it with WiFiPower(1), this undoes that. The network switch goes back
-- off too: this runs only for Wi-Fi the plugin turned on.
local function powerOff()
  if Device:isPocketBook() then
    local inkview = require("ffi/inkview")
    inkview.WiFiPower(0)
    if netMgrStatus() == 1 then
      inkview.NetMgr(0)
    end
  end
end

-- Before the plugin connects: is the user's Wi-Fi on, only without a connection (sleep drops it)? KOReader's
-- isWifiOn means a connection on PocketBook, and the NET_WIFI bit of QueryNetwork() is set with Wi-Fi off too.
local function isUsersWifiOn()
  if Device:isPocketBook() then
    return (netMgrStatus() or 0) > 0
  end
  return NetworkMgr:isWifiOn()
end

-- With the network switch off NetConnect opens the firmware's own «turn on Wi-Fi?» dialog; the tap already said yes.
local function switchOn()
  if Device:isPocketBook() and netMgrStatus() and netMgrStatus() <= 0 then
    local started = Log.now()
    local result = require("ffi/inkview").NetMgr(1)
    AutoWifi.note("switch_on", { result = result, ms = Log.since(started) })
  end
end

-- KOReader closes its «Connecting…» message with the attempt still pending on success and already dropped on failure.
local function powerOffOnFailure(connecting, started)
  connecting.onCloseWidget = function(widget)
    if not NetworkMgr.pending_connection then
      AutoWifi.turned_on = false
      powerOff()
      AutoWifi.note("failed", { ms = Log.since(started) })
    end
    return InfoMessage.onCloseWidget(widget)
  end
end

-- The user's tap on a network action is the consent: no second «Turn on Wi-Fi?» ask. The check is a live
-- connection: PocketBook drops it in sleep while its Wi-Fi stays on, and the power flag alone made the plugin
-- ask to turn on a Wi-Fi that was on. turnOnWifiAndWaitForConnection reconnects and shows «Connecting to Wi-Fi…».
function AutoWifi.whenConnected(callback)
  if NetworkMgr:isConnected() then
    AutoWifi.note("live", { ours = AutoWifi.turned_on })
    return callback()
  end
  if G_reader_settings:isTrue("airplanemode") then
    return UIManager:show(InfoMessage:new { text = _("Airplane mode is on: turn it off to reach Hardcover.") })
  end
  -- KOReader drops the callback of a second attempt without a word.
  if NetworkMgr.pending_connection then
    AutoWifi.note("busy")
    return UIManager:show(InfoMessage:new { text = _("Wi-Fi is still connecting. Try again in a minute.") })
  end
  local ours = AutoWifi.turned_on or not isUsersWifiOn()
  local started = Log.now()
  AutoWifi.note("connecting", { ours = ours })
  switchOn()
  local connecting = NetworkMgr:turnOnWifiAndWaitForConnection(function()
    AutoWifi.turned_on = ours
    AutoWifi.note("connected", { ours = ours, ms = Log.since(started) })
    callback()
  end)
  if connecting and ours then
    powerOffOnFailure(connecting, started)
  end
end

-- Wi-Fi the user turned on stays on. Returns true when it turned Wi-Fi off, for the sync result to say so.
function AutoWifi.release()
  if not AutoWifi.turned_on then
    AutoWifi.note("release", { ours = false })
    return false
  end
  AutoWifi.turned_on = false
  NetworkMgr:disableWifi()
  powerOff()
  AutoWifi.note("release", { ours = true })
  return true
end

-- For a tap that closes a screen: disconnecting blocks, and KOReader runs a nextTick before the repaint.
function AutoWifi.releaseAfterRepaint()
  UIManager:tickAfterNext(AutoWifi.release)
end

return AutoWifi
