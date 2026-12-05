local table_util = require("hardcoveroffline/lib/table_util")
describe("table_util", function()
  describe("dig", function()
    it("fetches nested table values", function()
      local t = {
        a = {
          b = {
            10,
            20,
            30,
          }
        }
      }
      assert.are.equal(30, table_util.dig(t, "a", "b", 3))
    end)

    it("returns nil for missing values", function()
      local t = {
        a = {
          b = {
            10,
            20,
            30,
          }
        }
      }
      assert.is_nil(table_util.dig(t, "a", "c", 3))
    end)
  end)

  describe("map", function()
    it("returns table containing callback result", function()
      local input = { 1, 2, 3, 4 }
      local result = table_util.map(input, function(el) return el * 2 end)

      assert.are.same(result, { 2, 4, 6, 8 })
    end)

    it("passes table index to map callbacks", function()
      local input = { "a", "b", "c" }

      local result = table_util.map(input, function(el, index) return index end)

      assert.are.same(result, { 1, 2, 3 })
    end)
  end)
end)
