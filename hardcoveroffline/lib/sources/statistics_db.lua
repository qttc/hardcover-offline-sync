local DataStorage = require("datastorage")
local SQ3 = require("lua-ljsqlite3/init")

local Store = require("hardcoveroffline/lib/store")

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

-- Page rows pre-aggregated by 15 minutes from since (a timestamp) on, ordered; aggregateDays folds them into days.
-- Every time zone offset is a multiple of 15 minutes, so a bucket never spans two local dates. A single max()
-- makes SQLite take page and total_pages from the row holding it; the bucket's last page time therefore comes
-- from a second pass, which reads only the index.
function StatisticsDb:pageRows(md5, since)
  since = since or 0
  return read([[
    SELECT date(share.bucket * 900, 'unixepoch', 'localtime') AS day, share.page, share.total_pages,
      share.duration, last.start_time
    FROM (
      SELECT start_time / 900 AS bucket, max(page * 1.0 / total_pages) AS pct, page, total_pages,
        sum(duration) AS duration
      FROM page_stat_data WHERE id_book IN (SELECT id FROM book WHERE md5 = ?) AND start_time >= ?
      GROUP BY bucket
    ) AS share JOIN (
      SELECT start_time / 900 AS bucket, max(start_time) AS start_time
      FROM page_stat_data WHERE id_book IN (SELECT id FROM book WHERE md5 = ?) AND start_time >= ?
      GROUP BY bucket
    ) AS last USING (bucket)
    ORDER BY share.bucket
  ]], md5, since, md5, since)
end

return StatisticsDb
