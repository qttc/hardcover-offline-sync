local MODULES = { "device", "ffi/inkview", "ui/network/manager", "ui/uimanager", "ui/widget/infomessage", "hardcoveroffline/lib/debug_log", "hardcoveroffline/lib/l10n",
  "hardcoveroffline/lib/auto_wifi" }

describe("AutoWifi.whenConnected", function()
  local network, shown, AutoWifi, device, power, inkview, notes

  before_each(function()
    network = { connected = false, turned_on = 0 }
    function network:isConnected() return self.connected end
    function network:isWifiOn() return false end
    function network:disableWifi() self.connected = false end
    device, power = { pocketbook = false }, nil
    function device:isPocketBook() return self.pocketbook end
    package.loaded["device"] = device
    inkview = { network = 0, netmgr = 0, WiFiPower = function(on) power = on end }
    function inkview.NetMgrStatus() return inkview.netmgr end
    function inkview.NetMgr(on) inkview.netmgr = on return 0 end
    function inkview.QueryNetwork() return inkview.network end
    package.loaded["ffi/inkview"] = inkview
    notes = {}
    package.loaded["hardcoveroffline/lib/debug_log"] = { now = function() return 0 end, since = function() return 0 end,
      event = function(_, fields)
        table.insert(notes, ("%s %s %s"):format(fields.step, tostring(fields.network), tostring(fields.ours)))
      end }
    function network:turnOnWifiAndWaitForConnection(callback)
      self.turned_on = self.turned_on + 1
      if self.fails then
        return self.connecting
      end
      callback()
    end
    shown = {}
    _G.G_reader_settings = { airplane = false, readSetting = function() return "en" end }
    function _G.G_reader_settings:isTrue(key) return key == "airplanemode" and self.airplane end
    package.loaded["ui/network/manager"] = network
    package.loaded["ui/uimanager"] = { show = function(_, widget) table.insert(shown, widget) end }
    package.loaded["ui/widget/infomessage"] = { new = function(_, o) return o end, onCloseWidget = function() end }
    AutoWifi = require("hardcoveroffline/lib/auto_wifi")
  end)

  after_each(function()
    for _, name in ipairs(MODULES) do
      package.loaded[name] = nil
    end
    _G.G_reader_settings = nil
  end)

  it("runs the action at once on a live connection", function()
    network.connected = true
    local runs = 0
    AutoWifi.whenConnected(function() runs = runs + 1 end)
    assert.are.equal(1, runs)
    assert.are.equal(0, network.turned_on)
  end)

  it("connects first when offline and runs the action once", function()
    local runs = 0
    AutoWifi.whenConnected(function() runs = runs + 1 end)
    assert.are.equal(1, runs)
    assert.are.equal(1, network.turned_on)
  end)

  it("says why nothing happens in airplane mode", function()
    _G.G_reader_settings.airplane = true
    local runs = 0
    AutoWifi.whenConnected(function() runs = runs + 1 end)
    assert.are.equal(0, runs)
    assert.are.equal(0, network.turned_on)
    assert.are.equal("Airplane mode is on: turn it off to reach Hardcover.", shown[1] and shown[1].text)
  end)

  it("turns off on PocketBook the radio it powered for the sync, not only the connection", function()
    device.pocketbook = true
    AutoWifi.whenConnected(function() end)
    assert.is_true(AutoWifi.release())
    assert.is_false(network.connected)
    assert.are.equal(0, power)
    assert.is_false(AutoWifi.release(), "only once")
  end)

  it("leaves on the user's Wi-Fi whose connection was lost in sleep", function()
    device.pocketbook, inkview.network, inkview.netmgr = true, 0x0003, 1
    local runs = 0
    AutoWifi.whenConnected(function() runs = runs + 1 end)
    assert.are.equal(1, runs)
    assert.is_false(AutoWifi.release())
    assert.is_nil(power)
  end)

  it("does not take the user's Wi-Fi over after a failed reconnect", function()
    device.pocketbook, inkview.netmgr, network.fails, network.connecting = true, 1, true, {}
    AutoWifi.whenConnected(function() end)
    network.fails = false
    AutoWifi.whenConnected(function() end)
    assert.is_false(AutoWifi.release())
    assert.is_nil(power)
  end)

  it("turns off its own Wi-Fi when only Bluetooth was on before", function()
    device.pocketbook, inkview.network = true, 0x0101
    AutoWifi.whenConnected(function() end)
    assert.is_true(AutoWifi.release())
  end)

  it("turns off Wi-Fi that was off although the NET_WIFI bit was set, as on PB634", function()
    device.pocketbook, inkview.network = true, 0x0003
    AutoWifi.whenConnected(function() inkview.netmgr = 1 end) -- the firmware's own question turns the switch on
    assert.is_true(AutoWifi.release())
    assert.are.equal(0, power)
    assert.are.equal(0, inkview.netmgr, "the switch is off again")
  end)

  it("turns the network switch on before connecting, so the firmware does not ask", function()
    device.pocketbook = true
    local seen
    function network:turnOnWifiAndWaitForConnection(callback)
      seen = inkview.netmgr
      callback()
    end
    AutoWifi.whenConnected(function() end)
    assert.are.equal(1, seen)
    AutoWifi.release()
    assert.are.equal(0, inkview.netmgr)
  end)

  it("turns the switch back off when the connection failed", function()
    device.pocketbook, network.fails, network.connecting = true, true, {}
    AutoWifi.whenConnected(function() end)
    assert.are.equal(1, inkview.netmgr)
    network.connecting:onCloseWidget()
    assert.are.equal(0, inkview.netmgr)
  end)

  it("turns off its own Wi-Fi on a firmware without the network switch calls", function()
    device.pocketbook, inkview.NetMgrStatus, inkview.NetMgr = true, nil, nil
    AutoWifi.whenConnected(function() end)
    assert.is_true(AutoWifi.release())
    assert.are.equal(0, power)
  end)

  it("still turns off its own Wi-Fi after a reconnect", function()
    AutoWifi.whenConnected(function() end)
    device.pocketbook, inkview.network, network.connected = true, 0x0002, false
    AutoWifi.whenConnected(function() end)
    assert.is_true(AutoWifi.release())
  end)

  it("powers the radio off when the connection failed, not when its message was dismissed", function()
    device.pocketbook, network.fails, network.connecting = true, true, {}
    AutoWifi.whenConnected(function() end)
    network.pending_connection = true
    network.connecting:onCloseWidget()
    assert.is_nil(power, "dismissed: KOReader still connects")
    network.pending_connection = false
    network.connecting:onCloseWidget()
    assert.are.equal(0, power)
    assert.is_false(AutoWifi.release())
  end)

  it("answers a tap while an earlier attempt still connects", function()
    network.pending_connection = true
    AutoWifi.whenConnected(function() end)
    assert.are.equal(0, network.turned_on)
    assert.are.equal("Wi-Fi is still connecting. Try again in a minute.", shown[1] and shown[1].text)
  end)

  it("journals the network state before connecting, once connected and after the release", function()
    device.pocketbook = true
    function network:turnOnWifiAndWaitForConnection(callback)
      inkview.network = 0x0202
      callback()
    end
    function network:disableWifi() inkview.network = 0 end
    AutoWifi.whenConnected(function() end)
    AutoWifi.release()
    assert.are.same({ "connecting 0x0000 true", "switch_on 0x0000 nil", "connected 0x0202 true", "release 0x0000 true" }, notes)
  end)

  it("leaves Wi-Fi the user turned on", function()
    device.pocketbook = true
    network.connected = true
    AutoWifi.whenConnected(function() end)
    assert.is_false(AutoWifi.release())
    assert.is_nil(power)
  end)
end)
