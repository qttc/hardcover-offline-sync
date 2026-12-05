local Volumes = require("hardcoveroffline/lib/sync/volumes")

local function view(pages1, pages2, finished)
  local store = {}
  function store:volumeGroup()
    return { { book_id = 1, pages = pages1, first_at = 100, last_at = 200 },
      { book_id = 2, pages = pages2, first_at = 200, last_at = 300 } }
  end
  function store:planItem(id)
    return { status = id == 2 and (finished and 3 or 2) or 3, started_at = id == 1 and 50 or nil }
  end
  return Volumes.of(store, 1)
end

local function day(book_id, date, pct)
  return { id = book_id * 100, book_id = book_id, type = "day", key = "day:1:" .. date, payload = { pct = pct } }
end

describe("Volumes", function()
  it("is nil for a book alone", function()
    assert.is_nil(Volumes.of({ volumeGroup = function() return nil end }, 1))
  end)

  it("weights each volume's share by KOReader pages", function()
    local v = view(1710, 1622, true)
    local share1 = 1710 / 3332
    assert.are.equal(share1 * 0.5, Volumes.scale(v, day(1, "2026-11-24", 0.5)).payload.pct)
    assert.is_true(math.abs(share1 + (1 - share1) * 0.5 - Volumes.scale(v, day(2, "2026-11-30", 0.5)).payload.pct) < 1e-12)
  end)

  it("splits equally when a page count is missing", function()
    assert.are.equal(0.75, Volumes.scale(view(nil, 1622, true), day(2, "2026-11-30", 0.5)).payload.pct)
  end)

  it("dates the group read from the first volume's start to the last volume's last day, only when finished", function()
    assert.are.same({ started_at = 50, finished_at = 300 }, view(1, 1, true).dates)
    assert.are.same({ started_at = 50 }, view(1, 1, false).dates)
    local read = Volumes.scale(view(1, 1, true), { book_id = 1, type = "read", payload = { started_at = 99 } })
    assert.are.same({ started_at = 50, finished_at = 300 }, read.payload)
  end)

  it("keeps the later volume's value on a shared day and sorts by date", function()
    local v = view(1, 1, true)
    local shared1, shared2 = day(1, "2026-11-29", 1), day(2, "2026-11-29", 0.1)
    local merged, overtaken = Volumes.mergeDays(v, { day(1, "2026-11-28", 0.9), shared1, day(2, "2026-11-30", 0.2),
      shared2 })
    assert.are.same({ "day:1:2026-11-28", "day:1:2026-11-29", "day:1:2026-11-30" },
      { merged[1].key, merged[2].key, merged[3].key })
    assert.are.equal(shared2, merged[2])
    assert.are.same({ shared1 }, overtaken)
  end)
end)
