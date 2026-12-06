local FlatDays = require("hardcoveroffline/lib/sync/flat_days")

-- Books 1 and 2 on links 11 and 12; days are { key, pct, state, sent_page } per link.
local function fakeStore(opts)
  local store = { links = {}, days = {}, items = {}, group = opts.group }
  for book_id, days in pairs(opts.days) do
    store.links[book_id] = { id = 10 + book_id, edition_pages = opts.edition_pages }
    store.days[10 + book_id] = {}
    for i, day in ipairs(days) do
      table.insert(store.days[10 + book_id], { id = book_id * 100 + i, book_id = book_id, type = "day",
        key = "day:1:2026-12-0" .. i, payload = { pct = day[1] }, state = day[2] or "pending",
        last_error = day[2] == "skipped" and "flat" or nil,
        sent_payload = day[3] and { progress_pages = day[3] } or nil })
    end
  end
  store.items[opts.lead or 1] = { daily = opts.daily }
  function store:transaction(fn) fn() end
  function store:volumeGroup() return self.group end
  function store:planItem(book_id) return self.items[book_id] end
  function store:activeLink(book_id) return self.links[book_id] end
  function store:dayActions(link_id) return self.days[link_id] end
  function store:setFlat(id, flat)
    for _, days in pairs(self.days) do
      for _, day in ipairs(days) do
        if day.id == id then
          day.state, day.last_error = flat and "skipped" or "pending", flat and "flat" or nil
        end
      end
    end
  end
  return store
end

local function states(store, link_id)
  local result = {}
  for _, day in ipairs(store.days[link_id]) do
    table.insert(result, day.state == "skipped" and "flat" or day.state)
  end
  return result
end

describe("FlatDays.settle", function()
  it("settles a day that grew less than one edition page (1746 KOReader pages, 497 in the edition)", function()
    local store = fakeStore({ edition_pages = 497, days = { [1] = { { 401 / 1746 }, { 403 / 1746 },
      { 420 / 1746 } } } })

    assert.are.equal(1, FlatDays.settle(store, 1))
    assert.are.same({ "pending", "flat", "pending" }, states(store, 11))
    assert.are.equal("flat", store.days[11][2].last_error)
  end)

  it("compares with the page the last sent day went out with", function()
    local store = fakeStore({ edition_pages = 497, days = { [1] = { { 0.3, "sent", 149 }, { 0.3, "pending", 149 },
      { 0.301 } } } })

    FlatDays.settle(store, 1)

    assert.are.same({ "sent", "flat", "flat" }, states(store, 11))
  end)

  it("settles nothing without edition pages and puts a flat day back in the queue", function()
    local store = fakeStore({ days = { [1] = { { 0.3 }, { 0.3, "skipped" } } } })

    assert.are.equal(0, FlatDays.settle(store, 1))
    assert.are.same({ "pending", "pending" }, states(store, 11))
    assert.is_nil(store.days[11][2].last_error)
  end)

  it("with daily = 0 compares only with sent days: the days before the last never go out", function()
    local store = fakeStore({ edition_pages = 100, daily = 0, days = { [1] = { { 0.2, "sent", 20 }, { 0.205 },
      { 0.3 }, { 0.305 } } } })

    FlatDays.settle(store, 1)

    assert.are.same({ "sent", "flat", "pending", "pending" }, states(store, 11))
  end)

  it("compares a volume's days as the group's share, in reading order", function()
    local store = fakeStore({ edition_pages = 100, lead = 2, days = { [1] = { { 1 } }, [2] = { { 0.01 }, { 0.03 } } },
      group = { { book_id = 1, pages = 1000 }, { book_id = 2, pages = 1000 } } })

    assert.are.equal(1, FlatDays.settle(store, 1))
    assert.are.same({ "pending" }, states(store, 11))
    assert.are.same({ "flat", "pending" }, states(store, 12))
  end)
end)
