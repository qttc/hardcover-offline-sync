local MODULES = { "device", "ffi/inkview", "ui/network/manager", "ui/uimanager", "ui/widget/infomessage", "hardcoveroffline/lib/l10n",
  "hardcoveroffline/lib/auto_wifi" }

describe("AutoWifi.whenConnected", function()
  local network, shown, AutoWifi, device, power

  before_each(function()
    network = { connected = false, turned_on = 0, wifi_state = false }
    function network:getWifiState() return self.wifi_state end
    function network:isConnected() return self.connected end
    function network:disableWifi() self.connected = false end
    device, power = { pocketbook = false }, nil
    function device:isPocketBook() return self.pocketbook end
    package.loaded["device"] = device
    package.loaded["ffi/inkview"] = { WiFiPower = function(on) power = on end }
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
    device.pocketbook, network.wifi_state = true, true
    local runs = 0
    AutoWifi.whenConnected(function() runs = runs + 1 end)
    assert.are.equal(1, runs)
    assert.is_false(AutoWifi.release())
    assert.is_nil(power)
  end)

  it("still turns off its own Wi-Fi after a reconnect", function()
    AutoWifi.whenConnected(function() end)
    network.wifi_state = true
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

  it("leaves Wi-Fi the user turned on", function()
    device.pocketbook = true
    network.connected = true
    AutoWifi.whenConnected(function() end)
    assert.is_false(AutoWifi.release())
    assert.is_nil(power)
  end)
end)
