-- The hardcover_api.lua surface for the dry run. Reads run the plugin's own GraphQL (api/books.lua, api/shelf.lua)
-- against the real account through hc_read.py; nothing can write:
--   1. ReadOnlyApi raises on every mutation method and on mutate();
--   2. hc_read.py refuses any request text containing "mutation";
--   3. Recorder sits in front and answers mutations itself with synthetic results, so the engine runs its real
--      order of steps while each call is only written down.
local json = require("json")

local MUTATIONS = { "insertUserBook", "updateUserBook", "insertRead", "updateRead", "deleteRead", "deleteJournal",
  "updateRating", "createJournalEntry", "deleteUserBook" }

local ReadOnlyApi = {}

function ReadOnlyApi.new(helper_dir, tmp_dir)
  local api = { helper_dir = helper_dir, tmp_dir = tmp_dir, requests = 0 }
  for _, part in ipairs({ "books", "shelf" }) do
    for name, fn in pairs(require("hardcoveroffline/lib/api/" .. part)) do
      api[name] = fn
    end
  end
  for _, name in ipairs(MUTATIONS) do
    api[name] = function() error("dry run: mutation " .. name .. " refused", 0) end
  end
  api.mutate = function() error("dry run: mutate refused", 0) end
  api.query = ReadOnlyApi.query
  return api
end

local function shellQuote(s)
  return "'" .. s:gsub("'", "'\\''") .. "'"
end

-- Same contract as api/client.lua: data on success, nil + { errors } otherwise.
function ReadOnlyApi.query(self, query, variables)
  self.requests = self.requests + 1
  local request_path = self.tmp_dir .. "/request.json"
  local f = assert(io.open(request_path, "w"))
  f:write(json.encode({ query = query, variables = variables }))
  f:close()
  local script = debug.getinfo(1, "S").source:sub(2):gsub("read_only_api%.lua$", "hc_read.py")
  local pipe = io.popen(("python3 -I %s %s %s"):format(shellQuote(script), shellQuote(self.helper_dir),
    shellQuote(request_path)))
  local out = pipe:read("*a")
  pipe:close()
  local data = out ~= "" and json.decode(out)
  if not data then
    return nil, { completed = false }
  end
  if data.data then
    return data.data
  end
  return nil, { errors = data.errors or { data.error } }
end

-- Answers mutations like Hardcover would (v0 facts: insert_user_book creates a read started today) and records them.
local Recorder = {}

function Recorder.new(api)
  local recorder = setmetatable({ calls = {}, shelf = {}, next_id = 900000000 }, { __index = api })
  local function id()
    recorder.next_id = recorder.next_id + 1
    return recorder.next_id
  end
  local function record(method, ...)
    table.insert(recorder.calls, { book = recorder.book, method = method, args = { ... } })
  end

  function recorder:findUserBooks(book_ids, user_id)
    local user_books, err = api.findUserBooks(self, book_ids, user_id)
    for _, user_book in ipairs(user_books or {}) do
      recorder.shelf[user_book.id] = user_book
    end
    return user_books, err
  end

  function recorder:insertUserBook(object)
    record("insertUserBook", object)
    local user_book = { id = id(), book_id = object.book_id, status_id = object.status_id,
      edition_id = object.edition_id, user_book_reads = { { id = id(), started_at = os.date("%Y-%m-%d") } } }
    recorder.shelf[user_book.id] = user_book
    return user_book
  end

  function recorder:updateUserBook(user_book_id, object)
    record("updateUserBook", user_book_id, object)
    local user_book = recorder.shelf[user_book_id] or { id = user_book_id, user_book_reads = {} }
    for k, v in pairs(object) do
      user_book[k] = v
    end
    return user_book
  end

  function recorder:updateRating(user_book_id, rating)
    record("updateRating", user_book_id, rating)
    return recorder.shelf[user_book_id] or { id = user_book_id }
  end

  function recorder:insertRead(user_book_id, dates)
    record("insertRead", user_book_id, dates)
    return id()
  end

  function recorder:updateRead(read_id, dates)
    record("updateRead", read_id, dates)
    return { id = read_id }
  end

  function recorder:createJournalEntry(object)
    record("createJournalEntry", object)
    return { id = id() }
  end

  for _, name in ipairs({ "deleteRead", "deleteJournal", "deleteUserBook" }) do
    recorder[name] = function(_, ...)
      record(name, ...)
      return true
    end
  end
  return recorder
end

return { ReadOnlyApi = ReadOnlyApi, Recorder = Recorder, MUTATIONS = MUTATIONS }
