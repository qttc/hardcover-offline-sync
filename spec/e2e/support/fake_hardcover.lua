-- In-memory Hardcover behind the hardcover_api.lua surface. Mimics the v0 facts (ARCHITECTURE §9):
-- insert_user_book creates a read started today; update_user_book_read with progress writes a progress_updated
-- journal event dated action_at; delete_user_book_read leaves the journal events.
local Env = require("spec/e2e/support/env")
local json = require("json")

local Fake = {}
Fake.__index = Fake

-- A kill leaves the engine coroutine suspended forever: nothing after the request runs, like a crashed device.
Fake.KILLED = setmetatable({}, { __tostring = function() return "KILLED" end })

-- A kill outside the engine coroutine (the plan's shelf request) unwinds the call stack instead.
local function kill()
  if coroutine.running() then
    coroutine.yield(Fake.KILLED)
  end
  error(Fake.KILLED, 0)
end

local function copy(value)
  if type(value) ~= "table" or value == json.util.null then
    return value
  end
  local result = {}
  for k, v in pairs(value) do
    result[k] = copy(v)
  end
  return result
end

-- catalog: { { id, title, authors, editions = { { id, pages, isbn_13, edition_format } } } }
function Fake:new(catalog, opts)
  local fake = setmetatable({ catalog = {}, user_books = {}, reads = {}, journals = {}, calls = {},
    next_id = 1000, today = os.date("%Y-%m-%d"), privacy = 1, failures = {}, record_args = true }, self)
  for _, book in ipairs(catalog or {}) do
    fake.catalog[book.id] = book
  end
  for k, v in pairs(opts or {}) do
    fake[k] = v
  end
  return fake
end

function Fake:id()
  self.next_id = self.next_id + 1
  return self.next_id
end

-- failures[n] = kind for the n-th request: offline | lost_request | lost_response | token | api | kill_before | kill_after
-- offline also turns NetworkMgr off. A function failures(n, method, args) can decide instead.
function Fake:failureFor(n, method, args)
  if type(self.failures) == "function" then
    return self.failures(n, method, args)
  end
  return self.failures[n]
end

local function snapshotUserBook(self, user_book)
  local reads = {}
  for _, read in pairs(self.reads) do
    if read.user_book_id == user_book.id then
      table.insert(reads, copy(read))
    end
  end
  table.sort(reads, function(a, b) return a.id < b.id end)
  local result = copy(user_book)
  result.user_book_reads = reads
  result.edition = self:editionOf(user_book.book_id, user_book.edition_id)
  return result
end

-- user_books.edition as the shelf query asks it: { pages }, or nil without an edition.
function Fake:editionOf(book_id, edition_id)
  local book = self.catalog[book_id]
  for _, edition in ipairs(book and book.editions or {}) do
    if edition.id == edition_id then
      return { pages = edition.pages }
    end
  end
end

function Fake:userBookByBook(book_id)
  for _, user_book in pairs(self.user_books) do
    if user_book.book_id == book_id then
      return user_book
    end
  end
end

function Fake:journal(event, fields)
  local entry = { id = self:id(), event = event }
  for k, v in pairs(fields) do
    entry[k] = v
  end
  table.insert(self.journals, entry)
  return entry
end

local function apiError(message)
  return nil, { errors = { { message = message } } }
end

local handlers = {}

function handlers.me(self)
  return { id = 1, username = "e2e", account_privacy_setting_id = self.privacy }
end

function handlers.findUserBooks(self, book_ids)
  local result = {}
  for _, book_id in ipairs(book_ids) do
    local user_book = self:userBookByBook(book_id)
    if user_book then
      table.insert(result, snapshotUserBook(self, user_book))
    end
  end
  return result
end

local function authorsOf(book)
  return { { author = { name = book.authors } } }
end

function handlers.findEditionsByIsbn(self, isbns)
  local wanted, result = {}, {}
  for _, isbn in ipairs(isbns) do
    wanted[tostring(isbn)] = true
  end
  for _, book in pairs(self.catalog) do
    for _, edition in ipairs(book.editions or {}) do
      if edition.isbn_13 and wanted[edition.isbn_13] then
        table.insert(result, { id = edition.id, isbn_13 = edition.isbn_13, pages = edition.pages,
          edition_format = edition.edition_format, book = { id = book.id, title = book.title,
          contributions = authorsOf(book) } })
      end
    end
  end
  return result
end

function handlers.findBooks(self, title)
  local result = {}
  for _, book in pairs(self.catalog) do
    if title and book.title:lower():find(title:lower(), 1, true) then
      table.insert(result, { book_id = book.id, title = book.title, contributions = authorsOf(book),
        release_year = 2000, users_read_count = 10, pages = book.editions and book.editions[1].pages })
    end
  end
  table.sort(result, function(a, b) return a.book_id < b.book_id end)
  return result
end

function handlers.findEditions(self, book_id)
  local book = self.catalog[book_id]
  return book and copy(book.editions) or {}
end

-- Hardcover keeps one user_book per book: a second insert is a validation error, not a duplicate.
function handlers.insertUserBook(self, object)
  if self:userBookByBook(object.book_id) then
    return apiError("User book already exists")
  end
  local user_book = { id = self:id(), book_id = object.book_id, status_id = object.status_id,
    edition_id = object.edition_id, privacy_setting_id = object.privacy_setting_id }
  self.user_books[user_book.id] = user_book
  local read = { id = self:id(), user_book_id = user_book.id, started_at = self.today, edition_id = object.edition_id }
  self.reads[read.id] = read
  self:journal("status_updated", { user_book_id = user_book.id, status_id = object.status_id })
  return snapshotUserBook(self, user_book)
end

function handlers.updateUserBook(self, user_book_id, object)
  local user_book = self.user_books[user_book_id]
  if not user_book then
    return apiError("User book not found")
  end
  for k, v in pairs(object) do
    user_book[k] = v ~= json.util.null and v or nil
  end
  return snapshotUserBook(self, user_book)
end

function handlers.updateRating(self, user_book_id, rating)
  return handlers.updateUserBook(self, user_book_id, { rating = rating or json.util.null })
end

local READ_FIELDS = { "started_at", "finished_at", "progress_pages", "edition_id" }

local function assignDates(read, dates)
  for _, field in ipairs(READ_FIELDS) do
    if dates[field] ~= nil then
      read[field] = dates[field]
    end
  end
end

function handlers.insertRead(self, user_book_id, dates)
  if not self.user_books[user_book_id] then
    return apiError("User book not found")
  end
  local read = { id = self:id(), user_book_id = user_book_id }
  assignDates(read, dates)
  self.reads[read.id] = read
  return read.id
end

-- v0: every update with progress is a separate progress_updated event dated action_at.
function handlers.updateRead(self, read_id, dates)
  local read = self.reads[read_id]
  if not read then
    return apiError("Read not found")
  end
  local before = read.progress_pages or 0
  assignDates(read, dates)
  if dates.progress_pages ~= nil then
    self:journal("progress_updated", { user_book_read_id = read_id, user_book_id = read.user_book_id,
      action_at = dates.action_at or self.today, pages = dates.progress_pages,
      increase = dates.progress_pages - before, edition_id = dates.edition_id })
  end
  return { id = read_id }
end

function handlers.deleteRead(self, read_id)
  self.reads[read_id] = nil
  return { id = read_id }
end

function handlers.journalsForRead(self, read_id)
  local result = {}
  for _, entry in ipairs(self.journals) do
    if entry.user_book_read_id == read_id then
      table.insert(result, copy(entry))
    end
  end
  return result
end

function handlers.deleteJournal(self, journal_id)
  for i, entry in ipairs(self.journals) do
    if entry.id == journal_id then
      table.remove(self.journals, i)
      return { id = journal_id }
    end
  end
  return apiError("Journal not found")
end

function handlers.findJournalEntries(self, book_id)
  local result = {}
  for _, entry in ipairs(self.journals) do
    if entry.book_id == book_id and (entry.event == "quote" or entry.event == "note") then
      table.insert(result, { id = entry.id, event = entry.event, entry = entry.entry })
    end
  end
  return result
end

-- Hardcover deletes a user_book from the website: its reads go with it.
function Fake:removeFromShelf(hc_book_id)
  local user_book = self:userBookByBook(hc_book_id)
  for id, read in pairs(self.reads) do
    if read.user_book_id == user_book.id then
      self.reads[id] = nil
    end
  end
  self.user_books[user_book.id] = nil
end

function handlers.createJournalEntry(self, object)
  return { id = self:journal(object.event, copy(object)).id }
end

-- Every API function: record the call, apply the injected failure, run the handler on copies.
for name, handler in pairs(handlers) do
  Fake[name] = function(self, ...)
    local n = #self.calls + 1
    local args = { ... }
    table.insert(self.calls, { n = n, method = name, args = self.record_args and copy(args) or nil })
    local kind = self:failureFor(n, name, args)
    if kind == "offline" then
      Env.connected = false
      return nil
    elseif kind == "lost_request" then
      return nil, { completed = false }
    elseif kind == "token" then
      return apiError("invalid-jwt")
    elseif kind == "api" then
      return apiError("Something went wrong")
    elseif kind == "kill_before" then
      kill()
    end
    local result, err = handler(self, unpack(copy(args)))
    if kind == "lost_response" then
      return nil, { completed = false }
    elseif kind == "kill_after" then
      kill()
    end
    return copy(result), err
  end
end

-- Helpers for assertions.
function Fake:callsOf(method)
  local result = {}
  for _, call in ipairs(self.calls) do
    if call.method == method then
      table.insert(result, call)
    end
  end
  return result
end

function Fake:progressEvents(hc_book_id)
  local user_book = self:userBookByBook(hc_book_id)
  local result = {}
  for _, entry in ipairs(self.journals) do
    if entry.event == "progress_updated" and user_book and entry.user_book_id == user_book.id then
      table.insert(result, entry)
    end
  end
  return result
end

function Fake:readsOf(hc_book_id)
  local user_book = self:userBookByBook(hc_book_id)
  return user_book and snapshotUserBook(self, user_book).user_book_reads or {}
end

-- Puts a book on the shelf directly, as if the user had done it on the website.
function Fake:seedShelf(hc_book_id, status_id, edition_id, read)
  local user_book = { id = self:id(), book_id = hc_book_id, status_id = status_id, edition_id = edition_id }
  self.user_books[user_book.id] = user_book
  if read then
    read.id, read.user_book_id = self:id(), user_book.id
    self.reads[read.id] = read
  end
  return user_book
end

-- Drops everything the fake holds, so a memory measurement sees only what the plugin keeps.
function Fake:forget()
  self.user_books, self.reads, self.journals, self.calls, self.catalog = {}, {}, {}, {}, {}
end

return Fake
