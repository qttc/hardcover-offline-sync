local PageMapper = require("hardcoveroffline/lib/page_mapper")

describe("PageMapper", function()
  local ui = function(page_map, use_page_map)
    use_page_map = use_page_map == nil and true or use_page_map

    return {
      document = {
        getPageMap = function()
          return page_map
        end
      },
      pagemap = {
        wantsPageLabels = function()
          return use_page_map
        end
      }
    }
  end

  describe("cachePageMap", function()
    it("does not translate page map when document has no page map", function()
      local map = nil
      local state = {}

      local page_map = PageMapper:new {
        state = state,
        ui = ui(map, false)
      }

      page_map:cachePageMap()
      assert.is_nil(state.page_map)
    end)

    it("create a table of raw page numbers to canonical book page integers", function()
      local map = {
        {
          page = 1,
          label = "i",
        },
        {
          page = 2,
          label = "ii",
        },
        {
          page = 3,
          label = "iii"
        },
        {
          page = 4,
          label = "2"
        }
      }

      local state = {}

      local page_map = PageMapper:new {
        state = state,
        ui = ui(map)
      }
      page_map:cachePageMap()
      local expected = {
        [1] = 1,
        [2] = 1,
        [3] = 1,
        [4] = 2
      }
      assert.are.same(expected, state.page_map)
    end)

    it("fills gaps in raw page numbers", function()
      local map = {
        {
          page = 1,
          label = "i",
        },
        {
          page = 3,
          label = "ii",
        },
        {
          page = 5,
          label = "4"
        }
      }

      local state = {}

      local page_map = PageMapper:new {
        state = state,
        ui = ui(map)
      }
      page_map:cachePageMap()
      local expected = {
        [1] = 1,
        [2] = 1,
        [3] = 1,
        [4] = 1,
        [5] = 4
      }
      assert.are.same(expected, state.page_map)
    end)

    it("maps multiple pages to canonical page integers", function()
      local map = {
        {
          page = 1,
          label = "1",
        },
        {
          page = 2,
          label = "1",
        },
        {
          page = 3,
          label = "2"
        }
      }

      local state = {}

      local page_map = PageMapper:new {
        state = state,
        ui = ui(map)
      }
      page_map:cachePageMap()
      local expected = {
        [1] = 1,
        [2] = 1,
        [3] = 2,
      }
      assert.are.same(expected, state.page_map)
    end)
  end)

  describe("getRemotePagePercent", function()
    it("returns the percent of the equivalent floored remote page", function()
      local page_map = PageMapper:new {
        state = {},
        ui = ui({}, false)
      }

      local percent, page = page_map:getRemotePagePercent(10, 20, 29)

      assert.are.equal(14 / 29, percent)
      assert.are.equal(14, page)
    end)

    it("returns a simple percentage if remote page is unavailable", function()
      local page_map = PageMapper:new {
        state = {},
        ui = ui({}, false)
      }

      local percent, page = page_map:getRemotePagePercent(10, 20)

      assert.are.equal(0.5, percent)
      assert.are.equal(10, page)
    end)
    describe("when there is a page map", function()
      local map = {
        {
          page = 20,
          label = "50",
        },
        {
          page = 30,
          label = "200"
        }
      }

      it("returns the percent of mapped page to remote page", function()
        local page_map = PageMapper:new {
          state = {},
          ui = ui(map)
        }

        local percent, page = page_map:getRemotePagePercent(20, 20, 100)

        assert.are.equal(0.5, percent)
        assert.are.equal(50, page)
      end)

      it("returns the percent of mapped page to document pages if no remote page available", function()
        local page_map = PageMapper:new {
          state = {},
          ui = ui(map)
        }

        local percent, page = page_map:getRemotePagePercent(20, 20)

        assert.are.equal(0.25, percent)
        assert.are.equal(50, page)
      end)
    end)
  end)
end)
