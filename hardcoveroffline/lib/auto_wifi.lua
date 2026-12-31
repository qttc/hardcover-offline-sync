local InfoMessage = require("ui/widget/infomessage")
local Device = require("device")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")

local _ = require("hardcoveroffline/lib/l10n")
local Log = require("hardcoveroffline/lib/debug_log")

-- turned_on: this plugin turned Wi-Fi on for the current action; release() turns it off again when it is over.
local AutoWifi = { turned_on = false }

-- What may tell «on without a connection» from «off» on PocketBook, for the journal only until a device run shows
-- which one does. NetMgrStatus is in the SDK header but not in KOReader's, and may be missing from the firmware.
local function probe(fields)
  local inkview = require("ffi/inkview")
  fields.network = ("0x%04x"):format(inkview.QueryNetwork())
  local ok, status = pcall(function()
    require("ffi").cdef("int NetMgrStatus(void);")
    return tonumber(inkview.NetMgrStatus())
  end)
  fields.netmgr = ok and status or "none"
  local file = io.open("/sys/class/net/eth0/operstate")
  fields.eth0 = file and file:read("*l") or "none"
  if file then
    file:close()
  end
end

-- The probed values as one line, for the Wi-Fi test to show on the screen.
function AutoWifi.state()
  local fields = {}
  if Device:isPocketBook() then
    probe(fields)
  end
  return ("%s / %s / %s"):format(tostring(fields.network), tostring(fields.netmgr), tostring(fields.eth0))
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
-- icon on (device find 09.12). turnOnWifi powers it with WiFiPower(1), this undoes that.
local function powerOffRadio()
  if Device:isPocketBook() then
    require("ffi/inkview").WiFiPower(0)
  end
end

-- Before the plugin connects: is the user's Wi-Fi on, only without a connection (sleep drops it)? PocketBook gives no
-- known answer: the NET_WIFI bit of QueryNetwork() is set with Wi-Fi off too (PB634, 31.12.2026). Until there is one,
-- Wi-Fi the plugin had to connect counts as its own: turned off once too often costs a tap, left on costs the battery.
local function isUsersWifiOn()
  return not Device:isPocketBook() and NetworkMgr:isWifiOn()
end

-- KOReader closes its «Connecting…» message with the attempt still pending on success and already dropped on failure.
local function powerOffOnFailure(connecting, started)
  connecting.onCloseWidget = function(widget)
    if not NetworkMgr.pending_connection then
      AutoWifi.turned_on = false
      powerOffRadio()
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
  powerOffRadio()
  AutoWifi.note("release", { ours = true })
  return true
end

-- For a tap that closes a screen: disconnecting blocks, and KOReader runs a nextTick before the repaint.
function AutoWifi.releaseAfterRepaint()
  UIManager:tickAfterNext(AutoWifi.release)
end

return AutoWifi
