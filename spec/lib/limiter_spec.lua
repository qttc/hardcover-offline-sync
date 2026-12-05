local Limiter = require("hardcoveroffline/lib/sync/limiter")

describe("Limiter", function()
  it("lets the first request go at once", function()
    assert.are.equal(0, Limiter:new():reserve(100))
  end)

  it("spaces requests made at the same moment one interval apart", function()
    local limiter = Limiter:new()
    limiter:reserve(100)

    assert.are.equal(1, limiter:reserve(100))
    assert.are.equal(2, limiter:reserve(100))
  end)

  it("waits only the rest of the interval", function()
    local limiter = Limiter:new()
    limiter:reserve(100)

    assert.are.equal(0.75, limiter:reserve(100.25))
  end)

  it("does not save up idle time for a burst", function()
    local limiter = Limiter:new()
    limiter:reserve(100)

    assert.are.equal(0, limiter:reserve(110))
    assert.are.equal(1, limiter:reserve(110))
  end)

  it("keeps state per instance and honours a custom interval", function()
    local slow = Limiter:new { interval = 2 }
    local other = Limiter:new()
    slow:reserve(100)

    assert.are.equal(2, slow:reserve(100))
    assert.are.equal(0, other:reserve(100))
  end)
end)
