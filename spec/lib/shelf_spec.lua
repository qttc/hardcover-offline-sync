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

describe("Shelf:findUserBooks", function()
  local function shelfRecording(fail_on)
    local shelf = setmetatable({ requests = {} }, { __index = Shelf })
    function shelf:query(_, variables)
      table.insert(self.requests, variables.ids)
      if #self.requests == fail_on then
        return nil, { completed = false }
      end
      local rows = {}
      for _, id in ipairs(variables.ids) do
        table.insert(rows, { book_id = id })
      end
      return { user_books = rows }
    end
    return shelf
  end

  local function ids(n)
    local result = {}
    for i = 1, n do
      result[i] = 1000 + i
    end
    return result
  end

  -- Third round: 120 linked books went out in one request, a capped answer read as books off the shelf.
  it("asks for at most 50 books per request and merges the answers", function()
    local shelf = shelfRecording()

    local user_books = shelf:findUserBooks(ids(120), 9)

    assert.are.same({ 50, 50, 20 }, { #shelf.requests[1], #shelf.requests[2], #shelf.requests[3] })
    assert.are.equal(120, #user_books)
    assert.are.equal(1120, user_books[120].book_id)
  end)

  it("fails as a whole when one chunk fails", function()
    local user_books, err = shelfRecording(2):findUserBooks(ids(120), 9)

    assert.is_nil(user_books)
    assert.are.same({ completed = false }, err)
  end)
end)
