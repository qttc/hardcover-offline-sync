local DataStorage = require("datastorage")
local SQ3 = require("lua-ljsqlite3/init")
local json = require("json")

local Store = {
  -- An action that failed this many times stays failed and waits in "Needs attention".
  MAX_ATTEMPTS = 5,
}

local JSON_FIELDS = { payload = true, sent_payload = true, remote_before = true, remote_seen = true, candidates = true,
  remote = true, suggest_params = true }

local conn
local statements = {}
local in_transaction = false

-- ljsqlite3 returns INTEGER columns as int64 cdata, which breaks arithmetic and comparisons with Lua numbers.
local function toLua(value)
  if type(value) == "cdata" then
    return tonumber(value)
  end
  return value
end

local function prepared(sql)
  local stmt = statements[sql]
  if not stmt then
    stmt = Store:open():prepare(sql)
    statements[sql] = stmt
  end
  return stmt:reset():clearbind()
end

local function rowToTable(row, header)
  local t = {}
  for i, name in ipairs(header) do
    local value = toLua(row[i])
    if JSON_FIELDS[name] and value then
      value = json.decode(value)
    end
    t[name] = value
  end
  return t
end

-- Shared with the statistics reader: the same row decoding for a statement of another connection.
function Store.collectRows(stmt)
  local rows = {}
  local row, header = stmt:step({}, {})
  while row do
    table.insert(rows, rowToTable(row, header))
    row = stmt:step({})
  end
  return rows
end

local function queryRows(sql, ...)
  return Store.collectRows(prepared(sql):bind(...))
end

local function queryRow(sql, ...)
  return queryRows(sql, ...)[1]
end

local function run(sql, ...)
  prepared(sql):bind(...):step()
end

function Store.lastInsertId()
  return toLua(conn:rowexec("SELECT last_insert_rowid()"))
end

-- Keys sorted: upsertAction compares payloads as text, and pairs() order differs between equal tables.
local function canonical(value)
  if type(value) ~= "table" or next(value) == nil or value[1] ~= nil then
    if type(value) == "table" and value[1] ~= nil then
      local items = {}
      for i, item in ipairs(value) do
        items[i] = canonical(item)
      end
      return "[" .. table.concat(items, ",") .. "]"
    end
    return json.encode(value)
  end
  local keys = {}
  for key in pairs(value) do
    table.insert(keys, key)
  end
  table.sort(keys)
  for i, key in ipairs(keys) do
    keys[i] = json.encode(tostring(key)) .. ":" .. canonical(value[key])
  end
  return "{" .. table.concat(keys, ",") .. "}"
end

local function encode(value)
  return value ~= nil and canonical(value) or nil
end

local function bool(value)
  return value and 1 or 0
end

local function migrate()
  conn:exec("CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT);")
  local version = tonumber(Store:meta("schema_version")) or 0
  local migrations = require("hardcoveroffline/lib/store/schema")
  for i = version + 1, #migrations do
    Store:transaction(function()
      if type(migrations[i]) == "function" then
        migrations[i](Store)
      else
        conn:exec(migrations[i])
      end
      Store:meta("schema_version", i)
    end)
  end
end

function Store:open()
  if not conn then
    conn = SQ3.open(DataStorage:getSettingsDir() .. "/hardcoveroffline.sqlite3")
    migrate()
  end
  return conn
end

function Store:close()
  if conn then
    conn:close() -- finalizes every prepared statement of the connection
    conn = nil
    statements = {}
  end
end

-- Nested calls join the outer transaction: deriveDays runs alone on close and inside the batch before sync.
function Store:transaction(fn)
  if in_transaction then
    return fn()
  end
  self:open():exec("BEGIN;")
  in_transaction = true
  local ok, err = pcall(fn)
  in_transaction = false
  conn:exec(ok and "COMMIT;" or "ROLLBACK;")
  if not ok then
    error(err, 0)
  end
end

function Store:meta(key, value)
  if value == nil then
    local row = queryRow("SELECT value FROM meta WHERE key = ?", key)
    return row and row.value
  end
  run("INSERT INTO meta(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
    key, tostring(value))
end

function Store:upsertBook(book)
  run([[
    INSERT INTO book(md5, source, title, authors, isbn, file_path, last_open, pages) VALUES(?, ?, ?, ?, ?, ?, ?, ?)
    ON CONFLICT(md5) DO UPDATE SET title = excluded.title, authors = excluded.authors,
      isbn = coalesce(excluded.isbn, isbn), file_path = coalesce(excluded.file_path, file_path),
      last_open = max(coalesce(last_open, 0), coalesce(excluded.last_open, 0)), pages = coalesce(excluded.pages, pages)
  ]], book.md5, book.source or "ko", book.title, book.authors, book.isbn, book.file_path, book.last_open, book.pages)
  return queryRow("SELECT id FROM book WHERE md5 = ?", book.md5).id
end

function Store:book(book_id)
  return queryRow("SELECT * FROM book WHERE id = ?", book_id)
end

function Store:bookByMd5(md5)
  return queryRow("SELECT * FROM book WHERE md5 = ?", md5)
end

function Store:setSidecarStatus(book_id, status)
  run("UPDATE book SET sidecar_status = ? WHERE id = ?", status, book_id)
end

-- has_sent: something of the link reached Hardcover. status_sent: a status did, so remote_seen is a baseline the
-- plugin itself set; before that the shelf may hold the user's own changes from the website. sent_at stays when a
-- changed payload puts a sent action back in the queue.
function Store:activeLink(book_id)
  return queryRow([[
    SELECT link.*,
      EXISTS(SELECT 1 FROM action WHERE action.link_id = link.id AND action.sent_at IS NOT NULL) AS has_sent,
      EXISTS(SELECT 1 FROM action WHERE action.link_id = link.id AND action.sent_at IS NOT NULL
        AND action.type = 'status') AS status_sent
    FROM link WHERE book_id = ? AND active = 1
  ]], book_id)
end

function Store:linkHasSent(book_id)
  local link = self:activeLink(book_id)
  return link ~= nil and link.has_sent == 1
end

function Store:activeHcBookIds()
  return queryRows("SELECT book_id, hc_book_id FROM link WHERE active = 1")
end

-- Relinking before anything was sent is local only: unsent actions move to the new link, the old ones are superseded.
-- After a send it would leave the old book's history on Hardcover (ARCHITECTURE §6, v2): nil and "sent".
function Store:setLink(book_id, link)
  local link_id, err
  self:transaction(function()
    local old = self:activeLink(book_id)
    if old and old.has_sent == 1 then
      err = "sent"
      return
    end
    run("UPDATE link SET active = 0 WHERE book_id = ? AND active = 1", book_id)
    run([[
      INSERT INTO link(book_id, hc_book_id, hc_edition_id, edition_pages, method, confirmed, user_book_id,
        created_shelf, created_at, title, edition_label) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    ]], book_id, link.hc_book_id, link.hc_edition_id, link.edition_pages, link.method, bool(link.confirmed),
      link.user_book_id, bool(link.created_shelf), os.time(), link.title, link.edition_label)
    link_id = Store.lastInsertId()
    if old then
      run([[
        INSERT INTO action(book_id, link_id, read_no, type, key, payload, occurred_at, source)
        SELECT book_id, ?, read_no, type, key, payload, occurred_at, source
        FROM action WHERE link_id = ? AND state IN ('pending', 'failed')
      ]], link_id, old.id)
      run("UPDATE action SET state = 'superseded' WHERE link_id = ? AND state IN ('pending', 'failed')", old.id)
    end
  end)
  return link_id, err
end

-- Changing the edition keeps the link: a new link would send every sent day again.
function Store:updateLink(link_id, link)
  run([[
    UPDATE link SET hc_edition_id = ?, edition_pages = ?, method = ?, confirmed = ?,
      title = coalesce(?, title), edition_label = ? WHERE id = ?
  ]], link.hc_edition_id, link.edition_pages, link.method, bool(link.confirmed), link.title, link.edition_label, link_id)
end

-- remote_before keeps the shelf as it was before the plugin touched it; {} means the book was not there.
-- user_book_id follows the shelf: a book removed on the website is inserted again, not updated by a dead id.
function Store:saveRemote(link_id, user_book, created_shelf)
  run([[
    UPDATE link SET remote_seen = ?, remote_before = coalesce(remote_before, ?),
      user_book_id = ?, created_shelf = max(created_shelf, ?)
    WHERE id = ?
  ]], encode(user_book), encode(user_book or {}), user_book and user_book.id, bool(created_shelf), link_id)
end

-- Day actions of the link before a date, oldest first: what deriveDays does not read from statistics again.
function Store:recordedDays(link_id, before_date)
  return queryRows([[
    SELECT key, payload, occurred_at FROM action
    WHERE link_id = ? AND key >= 'day:1:' AND key < ? AND state != 'superseded' ORDER BY key
  ]], link_id, "day:1:" .. before_date)
end

function Store:setDerivedDay(link_id, date)
  run("UPDATE link SET derived_day = ? WHERE id = ?", date, link_id)
end

-- Actions, plan items, the queue and runs: same connection and helpers, split for size.
Store.queryRow, Store.queryRows, Store.run, Store.prepared, Store.encode, Store.bool, Store.JSON_FIELDS =
  queryRow, queryRows, run, prepared, encode, bool, JSON_FIELDS
for _, part in ipairs({ "actions", "plan", "volumes" }) do
  for name, fn in pairs(require("hardcoveroffline/lib/store/" .. part)) do
    Store[name] = fn
  end
end

return Store
