local DataStorage = require("datastorage")
local SQ3 = require("lua-ljsqlite3/init")
local json = require("json")

local Store = {}

local MIGRATIONS = {
  [[
    CREATE TABLE book (
      id INTEGER PRIMARY KEY, md5 TEXT UNIQUE, pb_book_id INTEGER, source TEXT NOT NULL,
      title TEXT, authors TEXT, isbn TEXT, file_path TEXT, last_open INTEGER
    );
    CREATE TABLE link (
      id INTEGER PRIMARY KEY, book_id INTEGER NOT NULL REFERENCES book(id),
      hc_book_id INTEGER NOT NULL, hc_edition_id INTEGER, edition_pages INTEGER, method TEXT NOT NULL,
      confirmed INTEGER NOT NULL DEFAULT 0, active INTEGER NOT NULL DEFAULT 1, user_book_id INTEGER,
      created_shelf INTEGER NOT NULL DEFAULT 0, remote_before TEXT, remote_seen TEXT, created_at INTEGER NOT NULL
    );
    CREATE INDEX link_book_active ON link(book_id, active);
    CREATE TABLE action (
      id INTEGER PRIMARY KEY, book_id INTEGER NOT NULL REFERENCES book(id),
      link_id INTEGER NOT NULL REFERENCES link(id), read_no INTEGER NOT NULL DEFAULT 1,
      type TEXT NOT NULL, key TEXT NOT NULL, payload TEXT, occurred_at INTEGER, source TEXT,
      state TEXT NOT NULL DEFAULT 'pending', sent_payload TEXT, remote_id INTEGER,
      attempts INTEGER NOT NULL DEFAULT 0, last_error TEXT, sent_at INTEGER, run_id INTEGER,
      UNIQUE(link_id, key)
    );
    CREATE INDEX action_book_state ON action(book_id, state);
    CREATE INDEX action_state ON action(state);
    CREATE TABLE plan_item (
      book_id INTEGER PRIMARY KEY REFERENCES book(id), state TEXT NOT NULL DEFAULT 'new',
      candidates TEXT, suggest_status TEXT, suggest_reason TEXT, status TEXT,
      started_at INTEGER, finished_at INTEGER, rating REAL, daily INTEGER, decided_at INTEGER
    );
    CREATE INDEX plan_item_state ON plan_item(state);
    CREATE TABLE sync_run (
      id INTEGER PRIMARY KEY, started_at INTEGER NOT NULL, finished_at INTEGER, result TEXT,
      sent INTEGER NOT NULL DEFAULT 0, failed INTEGER NOT NULL DEFAULT 0
    );
  ]],
}

local ATTENTION_STATES = "'unlinked', 'needs_confirm', 'no_pages', 'conflict', 'error'"
local JSON_FIELDS = { payload = true, sent_payload = true, remote_before = true, remote_seen = true, candidates = true }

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

local function collectRows(stmt)
  local rows = {}
  local row, header = stmt:step({}, {})
  while row do
    table.insert(rows, rowToTable(row, header))
    row = stmt:step({})
  end
  return rows
end

local function queryRows(sql, ...)
  return collectRows(prepared(sql):bind(...))
end

local function queryRow(sql, ...)
  return queryRows(sql, ...)[1]
end

local function run(sql, ...)
  prepared(sql):bind(...):step()
end

local function encode(value)
  return value ~= nil and json.encode(value) or nil
end

local function bool(value)
  return value and 1 or 0
end

local function migrate()
  conn:exec("CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT);")
  local version = tonumber(Store:meta("schema_version")) or 0
  for i = version + 1, #MIGRATIONS do
    Store:transaction(function()
      conn:exec(MIGRATIONS[i])
      Store:meta("schema_version", i)
    end)
  end
end

function Store:open()
  if not conn then
    conn = SQ3.open(DataStorage:getSettingsDir() .. "/hardcover_sync.sqlite3")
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
    INSERT INTO book(md5, source, title, authors, isbn, file_path, last_open) VALUES(?, ?, ?, ?, ?, ?, ?)
    ON CONFLICT(md5) DO UPDATE SET title = excluded.title, authors = excluded.authors,
      isbn = coalesce(excluded.isbn, isbn), file_path = coalesce(excluded.file_path, file_path),
      last_open = max(coalesce(last_open, 0), coalesce(excluded.last_open, 0))
  ]], book.md5, book.source or "ko", book.title, book.authors, book.isbn, book.file_path, book.last_open)
  return queryRow("SELECT id FROM book WHERE md5 = ?", book.md5).id
end

function Store:book(book_id)
  return queryRow("SELECT * FROM book WHERE id = ?", book_id)
end

function Store:bookByMd5(md5)
  return queryRow("SELECT * FROM book WHERE md5 = ?", md5)
end

function Store:activeLink(book_id)
  return queryRow("SELECT * FROM link WHERE book_id = ? AND active = 1", book_id)
end

-- Relinking before anything was sent is local only: unsent actions move to the new link, the old ones are superseded.
function Store:setLink(book_id, link)
  local link_id
  self:transaction(function()
    local old = self:activeLink(book_id)
    run("UPDATE link SET active = 0 WHERE book_id = ? AND active = 1", book_id)
    run([[
      INSERT INTO link(book_id, hc_book_id, hc_edition_id, edition_pages, method, confirmed, user_book_id,
        created_shelf, created_at) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)
    ]], book_id, link.hc_book_id, link.hc_edition_id, link.edition_pages, link.method, bool(link.confirmed),
      link.user_book_id, bool(link.created_shelf), os.time())
    link_id = toLua(conn:rowexec("SELECT last_insert_rowid()"))
    if old then
      run([[
        INSERT INTO action(book_id, link_id, read_no, type, key, payload, occurred_at, source)
        SELECT book_id, ?, read_no, type, key, payload, occurred_at, source
        FROM action WHERE link_id = ? AND state IN ('pending', 'failed')
      ]], link_id, old.id)
      run("UPDATE action SET state = 'superseded' WHERE link_id = ? AND state IN ('pending', 'failed')", old.id)
    end
  end)
  return link_id
end

-- Changing the edition keeps the link: a new link would send every sent day again.
function Store:updateLink(link_id, link)
  run("UPDATE link SET hc_edition_id = ?, edition_pages = ?, method = ?, confirmed = ? WHERE id = ?",
    link.hc_edition_id, link.edition_pages, link.method, bool(link.confirmed), link_id)
end

-- remote_before keeps the shelf as it was before the plugin touched it; {} means the book was not there.
function Store:saveRemote(link_id, user_book, created_shelf)
  run([[
    UPDATE link SET remote_seen = ?, remote_before = coalesce(remote_before, ?),
      user_book_id = coalesce(?, user_book_id), created_shelf = max(created_shelf, ?)
    WHERE id = ?
  ]], encode(user_book), encode(user_book or {}), user_book and user_book.id, bool(created_shelf), link_id)
end

-- A changed payload of an already sent or skipped action (a day read further) goes back to the queue.
function Store:upsertAction(action)
  run([[
    INSERT INTO action(book_id, link_id, read_no, type, key, payload, occurred_at, source)
    VALUES(?, ?, ?, ?, ?, ?, ?, ?)
    ON CONFLICT(link_id, key) DO UPDATE SET payload = excluded.payload, occurred_at = excluded.occurred_at,
      state = CASE WHEN state IN ('sent', 'skipped', 'failed') THEN 'pending' ELSE state END
    WHERE payload IS NOT excluded.payload AND state NOT IN ('sending', 'superseded')
  ]], action.book_id, action.link_id, action.read_no or 1, action.type, action.key, encode(action.payload),
    action.occurred_at, action.source)
end

function Store:pendingActions(book_id)
  return queryRows([[
    SELECT action.* FROM action JOIN link ON link.id = action.link_id
    WHERE action.book_id = ? AND action.state = 'pending' AND link.active = 1 AND link.confirmed = 1
    ORDER BY action.occurred_at, action.id
  ]], book_id)
end

function Store:markSending(action_id, run_id)
  run("UPDATE action SET state = 'sending', attempts = attempts + 1, run_id = ? WHERE id = ?", run_id, action_id)
end

function Store:markSent(action_id, remote_id, sent_payload)
  run([[
    UPDATE action SET state = 'sent', remote_id = ?, sent_payload = ?, sent_at = ?, last_error = NULL
    WHERE id = ?
  ]], remote_id, encode(sent_payload), os.time(), action_id)
end

function Store:markFailed(action_id, err)
  run("UPDATE action SET state = 'failed', last_error = ? WHERE id = ?", tostring(err), action_id)
end

function Store:setActionState(action_id, state)
  run("UPDATE action SET state = ? WHERE id = ?", state, action_id)
end

function Store:actionsInState(state)
  return queryRows("SELECT * FROM action WHERE state = ?", state)
end

-- What the engine may send now: a conflict waits for the user's choice.
local SENDABLE = [[
  FROM action JOIN link ON link.id = action.link_id JOIN book ON book.id = action.book_id
    LEFT JOIN plan_item ON plan_item.book_id = action.book_id
  WHERE action.state = 'pending' AND link.active = 1 AND link.confirmed = 1 AND plan_item.state IS NOT 'conflict'
]]

function Store:pendingBooks()
  return queryRows("SELECT DISTINCT book.id, book.title " .. SENDABLE .. " ORDER BY book.title")
end

function Store:pendingCount()
  return queryRow("SELECT count(*) AS count " .. SENDABLE).count
end

function Store:startRun()
  run("INSERT INTO sync_run(started_at) VALUES(?)", os.time())
  return toLua(conn:rowexec("SELECT last_insert_rowid()"))
end

function Store:finishRun(run_id, result, sent, failed)
  run("UPDATE sync_run SET finished_at = ?, result = ?, sent = ?, failed = ? WHERE id = ?",
    os.time(), result, sent, failed, run_id)
end

function Store:planItem(book_id)
  return queryRow("SELECT * FROM plan_item WHERE book_id = ?", book_id)
end

function Store:savePlanItem(item)
  local stmt = prepared([[
    INSERT OR REPLACE INTO plan_item(book_id, state, candidates, suggest_status, suggest_reason, status,
      started_at, finished_at, rating, daily, decided_at)
    VALUES(:book_id, :state, :candidates, :suggest_status, :suggest_reason, :status,
      :started_at, :finished_at, :rating, :daily, :decided_at)
  ]])
  local values = {}
  for k, v in pairs(item) do
    values[k] = JSON_FIELDS[k] and encode(v) or v
  end
  values.state = values.state or "new"
  values.daily = item.daily ~= nil and bool(item.daily and item.daily ~= 0) or nil -- read back as 0/1
  stmt:bindkv(values):step()
end

function Store:attention()
  return queryRows(([[
    SELECT book.*, plan_item.state AS plan_state,
      EXISTS(SELECT 1 FROM action WHERE action.book_id = book.id AND action.state = 'failed') AS has_failed
    FROM book LEFT JOIN plan_item ON plan_item.book_id = book.id
    WHERE plan_item.state IN (%s) OR has_failed
    ORDER BY book.title
  ]]):format(ATTENTION_STATES))
end

-- statistics.sqlite3 belongs to KOReader: opened read-only and only for the duration of one query.
local function readStatistics(sql, ...)
  local stats = SQ3.open(DataStorage:getSettingsDir() .. "/statistics.sqlite3", "ro")
  local ok, rows = pcall(function(...)
    return collectRows(stats:prepare(sql):bind(...))
  end, ...)
  stats:close()
  if not ok then
    error(rows, 0)
  end
  return rows
end

function Store:statisticsBooks()
  return readStatistics([[
    SELECT md5, title, authors, max(last_open) AS last_open FROM book WHERE md5 IS NOT NULL GROUP BY md5
  ]])
end

function Store:statisticsPageRows(md5)
  return readStatistics([[
    SELECT date(start_time, 'unixepoch', 'localtime') AS day, page, total_pages, duration, start_time
    FROM page_stat_data WHERE id_book IN (SELECT id FROM book WHERE md5 = ?)
    ORDER BY start_time
  ]], md5)
end

return Store
