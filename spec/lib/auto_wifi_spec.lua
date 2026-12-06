local MODULES = { "ui/network/manager", "ui/uimanager", "ui/widget/infomessage", "hardcoveroffline/lib/l10n",
  "hardcoveroffline/lib/auto_wifi" }

describe("AutoWifi.whenConnected", function()
  local network, shown, AutoWifi

  before_each(function()
    network = { connected = false, turned_on = 0 }
    function network:isConnected() return self.connected end
    function network:turnOnWifiAndWaitForConnection(callback)
      self.turned_on = self.turned_on + 1
      callback()
    end
    shown = {}
    _G.G_reader_settings = { airplane = false, readSetting = function() return "en" end }
    function _G.G_reader_settings:isTrue(key) return key == "airplanemode" and self.airplane end
    package.loaded["ui/network/manager"] = network
    package.loaded["ui/uimanager"] = { show = function(_, widget) table.insert(shown, widget) end }
    package.loaded["ui/widget/infomessage"] = { new = function(_, o) return o end }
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
end)
