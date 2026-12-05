package.loaded["json"] = package.loaded["json"] or { util = { null = {} } }

local Shelf = require("hardcoveroffline/lib/api/shelf")

local function shelfAnswering(data)
  return setmetatable({ query = function() return data end }, { __index = Shelf })
end

describe("Shelf:createJournalEntry", function()
  it("returns the new entry id", function()
    local entry = shelfAnswering({ insert_reading_journal = { id = 7, errors = {} } }):createJournalEntry({})
    assert.are.same({ id = 7 }, entry)
  end)

  -- Before: the mutation selected no error, a rejected entry came back as nil, nil and was retried as offline.
  it("reports the server's errors as an API error, not as a lost connection", function()
    local entry, err = shelfAnswering({ insert_reading_journal = { errors = { "entry is too long" } } })
      :createJournalEntry({})
    assert.is_nil(entry)
    assert.are.same({ errors = { { message = "entry is too long" } } }, err)
  end)

  it("treats an answer without an id as an API error", function()
    local entry, err = shelfAnswering({ insert_reading_journal = {} }):createJournalEntry({})
    assert.is_nil(entry)
    assert.is_not_nil(err.errors)
  end)
end)
