-- Synthetic statistics.sqlite3 in KOReader's schema (plugins/statistics.koplugin). Never touches real data.
local SQ3 = require("lua-ljsqlite3/init")

local DAY = 86400

local SCHEMA = [[
  CREATE TABLE book (id integer PRIMARY KEY autoincrement, title text, authors text, notes integer,
    last_open integer, highlights integer, pages integer, series text, language text, md5 text,
    total_read_time integer, total_read_pages integer);
  CREATE TABLE page_stat_data (id_book integer, page integer NOT NULL DEFAULT 0,
    start_time integer NOT NULL DEFAULT 0, duration integer NOT NULL DEFAULT 0,
    total_pages integer NOT NULL DEFAULT 0, UNIQUE (id_book, page, start_time),
    FOREIGN KEY(id_book) REFERENCES book(id));
  CREATE INDEX page_stat_data_start_time ON page_stat_data(start_time);
  CREATE INDEX book_title_authors_md5 ON book(title, authors, md5);
]]

local Gen = {}

-- Local midnight `days_ago` days before today.
function Gen.midnight(days_ago)
  local t = os.date("*t")
  return os.time({ year = t.year, month = t.month, day = t.day - days_ago, hour = 0 })
end

local function localDate(ts)
  return os.date("%Y-%m-%d", ts)
end

-- Deterministic pseudo-random sequence (Park-Miller, exact in doubles) so every run reads the same history.
local function lcg(seed)
  local state = seed % 2147483646 + 1
  return function(n)
    state = state * 16807 % 2147483647
    return math.floor(state / 7) % n
  end
end

-- One session: consecutive pages from `from` to `to` (inclusive, either direction), ~45 s per page.
local function session(rows, start_time, from, to, total_pages)
  local step = from <= to and 1 or -1
  local t = start_time
  for page = from, to, step do
    table.insert(rows, { page = page, start_time = t, duration = 40 + page % 20, total_pages = total_pages })
    t = t + 45
  end
end

-- opts: md5, title, authors, span (calendar days), end_days_ago, pages, final_pct, seed,
--   gap (1 in N days skipped), fb2_change_at (reading-day index where total_pages grows by 40%),
--   back_and_forth (every 7th reading day the evening session pages backwards), rows_per_day
-- Returns the book with rows and `expected` facts computed independently from the generated rows.
function Gen.book(opts)
  local rand = lcg(opts.seed or 7)
  local total = opts.pages or 300
  local first = Gen.midnight((opts.end_days_ago or 2) + (opts.span or 60) - 1)
  local reading_days = {}
  for i = 0, (opts.span or 60) - 1 do
    if i == 0 or i == (opts.span or 60) - 1 or rand(opts.gap or 4) ~= 0 then
      table.insert(reading_days, first + i * DAY)
    end
  end
  local rows, read_so_far = {}, 0
  local final_pct = opts.final_pct or 1
  for n, midnight in ipairs(reading_days) do
    if opts.fb2_change_at and n == opts.fb2_change_at then
      read_so_far = math.floor(read_so_far * 1.4)
      total = math.floor(total * 1.4)
    end
    local target = math.min(total, math.max(read_so_far + 2, math.floor(total * final_pct * n / #reading_days)))
    local mid = math.floor((read_so_far + target) / 2)
    session(rows, midnight + 8 * 3600 + rand(1800), read_so_far + 1, mid, total)
    if opts.back_and_forth and n % 7 == 0 and mid > 30 then
      session(rows, midnight + 21 * 3600, mid, mid - 25, total)
    else
      session(rows, midnight + 21 * 3600 + rand(1800), mid + 1, target, total)
    end
    read_so_far = target
  end
  if opts.rows_per_day then
    rows = Gen.denseRows(reading_days, opts.rows_per_day, total)
  end
  return { md5 = opts.md5, title = opts.title, authors = opts.authors, rows = rows,
    expected = Gen.expected(rows) }
end

-- Many short page turns per day, for the performance canon (20 000 rows on one book).
function Gen.denseRows(reading_days, per_day, total)
  local rows = {}
  local page = 0
  for _, midnight in ipairs(reading_days) do
    for k = 1, per_day do
      page = page % total + 1
      local half = k <= per_day / 2 and 8 or 20
      table.insert(rows, { page = page, start_time = midnight + half * 3600 + k * 7, duration = 5,
        total_pages = total })
    end
  end
  return rows
end

-- What the test expects from the rows alone: reading dates, the running max share per date, first and last time.
function Gen.expected(rows)
  local days, by_date = {}, {}
  local running = 0
  for _, row in ipairs(rows) do
    local date = localDate(row.start_time)
    if not by_date[date] then
      by_date[date] = { date = date, pct = running }
      table.insert(days, by_date[date])
    end
    local pct = math.min(1, row.page / row.total_pages)
    if pct > running then
      running = pct
    end
    by_date[date].pct = running
    by_date[date].last_at = row.start_time
  end
  return { days = days, first_at = rows[1].start_time, last_at = rows[#rows].start_time, max_pct = running }
end

-- Writes statistics.sqlite3 into dir. Rows are inserted in time order, as KOReader does.
function Gen.write(dir, books)
  local db = SQ3.open(dir .. "/statistics.sqlite3")
  db:exec(SCHEMA)
  db:exec("BEGIN;")
  local insert_book = db:prepare([[INSERT INTO book(title, authors, md5, last_open, pages, notes, highlights,
    total_read_time, total_read_pages) VALUES(?, ?, ?, ?, ?, 0, 0, 0, 0)]])
  local insert_row = db:prepare("INSERT INTO page_stat_data(id_book, page, start_time, duration, total_pages) VALUES(?, ?, ?, ?, ?)")
  for _, book in ipairs(books) do
    local last = book.rows[#book.rows]
    insert_book:reset():bind(book.title, book.authors, book.md5, book.last_open or (last and last.start_time),
      last and last.total_pages or 0):step()
    local id = db:rowexec("SELECT last_insert_rowid()")
    for _, row in ipairs(book.rows) do
      insert_row:reset():bind(id, row.page, row.start_time, row.duration, row.total_pages):step()
    end
  end
  db:exec("COMMIT;")
  db:close()
end

-- Appends rows to an existing statistics database (more reading after a sync).
function Gen.append(dir, md5, rows)
  local db = SQ3.open(dir .. "/statistics.sqlite3")
  local id = db:rowexec("SELECT id FROM book WHERE md5 = '" .. md5 .. "'")
  local insert_row = db:prepare("INSERT INTO page_stat_data(id_book, page, start_time, duration, total_pages) VALUES(?, ?, ?, ?, ?)")
  db:exec("BEGIN;")
  for _, row in ipairs(rows) do
    insert_row:reset():bind(id, row.page, row.start_time, row.duration, row.total_pages):step()
  end
  db:exec("UPDATE book SET last_open = " .. rows[#rows].start_time .. " WHERE id = " .. tonumber(id))
  db:exec("COMMIT;")
  db:close()
end

Gen.localDate = localDate
Gen.DAY = DAY

return Gen
