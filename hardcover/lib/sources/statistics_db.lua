local DataStorage = require("datastorage")
local SQ3 = require("lua-ljsqlite3/init")

local Store = require("hardcover/lib/store")

-- statistics.sqlite3 belongs to KOReader: opened read-only and only for the duration of one query.
local StatisticsDb = {}

local function read(sql, ...)
  local stats = SQ3.open(DataStorage:getSettingsDir() .. "/statistics.sqlite3", "ro")
  local ok, rows = pcall(function(...)
    return Store.collectRows(stats:prepare(sql):bind(...))
  end, ...)
  stats:close()
  if not ok then
    error(rows, 0)
  end
  return rows
end

function StatisticsDb:books()
  return read([[
    SELECT md5, title, authors, max(last_open) AS last_open FROM book WHERE md5 IS NOT NULL GROUP BY md5
  ]])
end

-- For the menu label before the first sync; a missing or locked database counts as no history.
function StatisticsDb:bookCount()
  local ok, rows = pcall(read, "SELECT count(DISTINCT md5) AS count FROM book WHERE md5 IS NOT NULL")
  return ok and rows[1].count or 0
end

function StatisticsDb:pageRows(md5)
  return read([[
    SELECT date(start_time, 'unixepoch', 'localtime') AS day, page, total_pages, duration, start_time
    FROM page_stat_data WHERE id_book IN (SELECT id FROM book WHERE md5 = ?)
    ORDER BY start_time
  ]], md5)
end

return StatisticsDb
