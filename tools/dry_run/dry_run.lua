-- Dry run of the sync plan on a real device backup and the real Hardcover account, read-only by construction
-- (see read_only_api.lua). Usage from the repo root:
--   luajit tools/dry_run/dry_run.lua <backup_dir> <helper_dir> > report.txt
-- backup_dir: copy of the device's koreader dir (settings/statistics.sqlite3, settings/hardcoversync_settings.lua,
-- *.sdr sidecars anywhere below). helper_dir: holds hc.py, see README.md.
package.path = table.concat({ "./?.lua", "spec/e2e/vendor/?.lua", "spec/e2e/support/shims/?.lua", package.path }, ";")

local Env = require("spec/e2e/support/env")
local Api = require("tools/dry_run/read_only_api")

local CardDraft = require("hardcoveroffline/lib/ui/card_draft")
local Engine = require("hardcoveroffline/lib/sync/engine")
local HardcoverSettings = require("hardcoveroffline/lib/hardcover_settings")
local KoreaderSource = require("hardcoveroffline/lib/sources/koreader")
local Limiter = require("hardcoveroffline/lib/sync/limiter")
local Matcher = require("hardcoveroffline/lib/matcher")
local Planner = require("hardcoveroffline/lib/sync/planner")
local StatisticsDb = require("hardcoveroffline/lib/sources/statistics_db")
local Store = require("hardcoveroffline/lib/store")

local STATUS_NAME = { [1] = "Want", [2] = "Reading", [3] = "Read", [5] = "DNF" }
local LEGACY_SETTINGS = "hardcoversync_settings.lua"

local backup_dir, helper_dir = arg[1], arg[2] or os.getenv("HC_HELPER_DIR")
if not (backup_dir and helper_dir) then
  io.stderr:write("usage: luajit tools/dry_run/dry_run.lua <backup_dir> <helper_dir>\n")
  os.exit(2)
end

local function sh(cmd)
  local pipe = io.popen(cmd)
  local out = pipe:read("*a")
  pipe:close()
  return out
end

local function q(s)
  return "'" .. s:gsub("'", "'\\''") .. "'"
end

-- Compact JSON-like dump with sorted keys, so payloads read the same in every run.
local function dump(v)
  if type(v) ~= "table" then
    return type(v) == "string" and ("%q"):format(v) or tostring(v)
  end
  local keys = {}
  for k in pairs(v) do
    table.insert(keys, k)
  end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  local parts = {}
  for _, k in ipairs(keys) do
    table.insert(parts, (type(k) == "number" and "" or k .. "=") .. dump(v[k]))
  end
  return "{" .. table.concat(parts, ", ") .. "}"
end

-- The device: statistics copied into the temp settings dir, sidecars by their device path, old plugin settings.
local function loadDevice()
  Env.reset()
  os.execute(("cp %s/settings/statistics.sqlite3* %s/"):format(q(backup_dir), q(Env.dir)))
  -- A WAL database without its -shm file cannot be opened read-only, as statistics_db.lua does; the copy is ours.
  os.execute(("sqlite3 %s/statistics.sqlite3 'PRAGMA journal_mode=DELETE' >/dev/null"):format(q(Env.dir)))
  -- An installed plugin's own journal and settings, when the backup has them: the run then starts from what the
  -- device already sent (and runs its migrations) instead of a first install.
  os.execute(("cp %s/settings/hardcoveroffline.sqlite3* %s/ 2>/dev/null"):format(q(backup_dir), q(Env.dir)))
  os.execute(("cp %s/settings/hardcoveroffline_settings.lua %s/ 2>/dev/null"):format(q(backup_dir), q(Env.dir)))
  for path in sh(("find %s -path '*.sdr/metadata.*.lua'"):format(q(backup_dir))):gmatch("[^\n]+") do
    local sidecar = dofile(path)
    local file = sidecar.doc_path or path:gsub("%.sdr/metadata%.(%w+)%.lua$", ".%1")
    Env.sidecars[file] = sidecar
    table.insert(require("readhistory").hist, { file = file })
  end
  local legacy = dofile(backup_dir .. "/settings/" .. LEGACY_SETTINGS)
  Env.lua_settings[Env.dir .. "/" .. LEGACY_SETTINGS] = legacy
  HardcoverSettings:new(Env.dir .. "/" .. LEGACY_SETTINGS):store()
  return legacy.user_id
end

local function snapshot(name)
  Store:close()
  os.execute(("cp %s/hardcoveroffline.sqlite3 %s/%s"):format(q(Env.dir), q(Env.dir), name))
end

local function restore(name)
  Store:close()
  os.execute(("cp %s/%s %s/hardcoveroffline.sqlite3"):format(q(Env.dir), name, q(Env.dir)))
end

local function services(api, user_id)
  local engine = Engine:new({ store = Store, api = api, limiter = Limiter:new({}) })
  local send_book = engine.sendBook
  engine.sendBook = function(self, book)
    api.book = book
    return send_book(self, book)
  end
  return {
    planner = Planner:new({ store = Store, api = api, user_id = user_id }),
    matcher = Matcher:new({ store = Store, api = api, user_id = user_id }),
    engine = engine,
  }
end

-- What the sync screen does: build, then the engine. Returns the recorded writes by store book id.
local function syncWrites(api, s)
  local plan, plan_err = s.planner:build()
  plan = plan or { books = 0, error = plan_err }
  api.calls = {}
  local result
  s.engine:run(function() end, function(r) result = r end)
  Env.drain()
  local by_book = {}
  for _, call in ipairs(api.calls) do
    local id = call.book and call.book.id or 0
    by_book[id] = by_book[id] or {}
    table.insert(by_book[id], call)
  end
  return { plan = plan, result = result, by_book = by_book, count = #api.calls }
end

-- The wizard's default for a user who presses "Next" on every card that lets it through (no «This is it»).
local function acceptSuggestions(s)
  for _, item in ipairs(Store:reviewItems()) do
    local draft = CardDraft.load(Store, Store:book(item.book_id))
    if CardDraft.canProceed(draft) then
      s.planner:decide(item.book_id, CardDraft.decision(draft))
    end
  end
end

-- Catalog facts for the linked books: title, pages, and the linked edition (reads only).
local function catalog(api, user_id)
  local ids, edition_ids = {}, {}
  for _, book in ipairs(Store.collectRows(Store:open():prepare("SELECT hc_book_id, hc_edition_id FROM link"))) do
    table.insert(ids, book.hc_book_id)
    if book.hc_edition_id then
      table.insert(edition_ids, book.hc_edition_id)
    end
  end
  local books = {}
  for _, book in ipairs(api:hydrateBooks(ids, user_id) or {}) do
    books[book.book_id] = book
  end
  local result = api:query([[query ($ids: [Int!]) { editions(where: { id: { _in: $ids }}) {
    id title pages edition_format language { code2 } } }]], { ids = edition_ids }) or {}
  local editions = {}
  for _, edition in ipairs(result.editions or {}) do
    editions[edition.id] = edition
  end
  return books, editions
end

local function out(fmt, ...)
  io.write(fmt:format(...), "\n")
end

local function printWrites(label, run, book_id)
  local calls = run.by_book[book_id] or {}
  out("  %s: %d write(s)", label, #calls)
  for _, call in ipairs(calls) do
    local args = {}
    for i, a in ipairs(call.args) do
      args[i] = dump(a)
    end
    out("    %s(%s)", call.method, table.concat(args, ", "))
  end
end

local function printRemote(user_book)
  if not user_book or not user_book.id then
    out("  shelf: %s", user_book and "not on shelf" or "unknown (not linked or request failed)")
    return
  end
  out("  shelf: user_book %s, %s, edition %s, rating %s", user_book.id, STATUS_NAME[user_book.status_id] or
    tostring(user_book.status_id), tostring(user_book.edition_id), tostring(user_book.rating))
  for _, read in ipairs(user_book.user_book_reads or {}) do
    out("    read %s: %s → %s, %s pages, edition %s", read.id, tostring(read.started_at), tostring(read.finished_at),
      tostring(read.progress_pages), tostring(read.edition_id))
  end
end

local function printBook(book, ctx)
  local days = KoreaderSource.aggregateDays(StatisticsDb:pageRows(book.md5))
  local last = days[#days]
  out("\n== %s  [%s]", book.title, book.md5)
  out("  local: sidecar %s, %d reading days %s → %s, max %.0f%%", tostring(ctx.sidecar_status[book.md5]), #days,
    days[1] and days[1].date or "-", last and last.date or "-", (last and last.pct or 0) * 100)
  local link = ctx.links[book.id]
  if link then
    local hc, edition = ctx.books[link.hc_book_id] or {}, ctx.editions[link.hc_edition_id] or {}
    out("  link: %s confirmed=%d → book %d «%s» (%s pages); edition %s «%s» %s, %s pages (link pages %s)",
      link.method, link.confirmed, link.hc_book_id, tostring(hc.title), tostring(hc.pages),
      tostring(link.hc_edition_id), tostring(edition.title), tostring(edition.edition_format),
      tostring(edition.pages), tostring(link.edition_pages))
    printRemote(link.remote_seen)
  else
    out("  link: none")
  end
  local item = ctx.items[book.id] or {}
  out("  plan: %s, suggest %s – %s", tostring(item.state), STATUS_NAME[tonumber(item.suggest_status)] or "skip",
    tostring(item.suggest_reason))
  for i, c in ipairs(item.candidates or {}) do
    if i > 3 then break end
    out("    candidate %d: %s book %s «%s» %s, edition %s, %s pages", i, c.method, c.hc_book_id, tostring(c.title),
      tostring(c.release_year or ""), tostring(c.hc_edition_id), tostring(c.edition_pages))
  end
  printWrites("A. sync before the wizard", ctx.a, book.id)
  printWrites("B. wizard with every suggestion accepted, then sync", ctx.b, book.id)
end

local function main()
  local user_id = loadDevice()
  local api = Api.Recorder.new(Api.ReadOnlyApi.new(helper_dir, Env.dir))
  local s = services(api, user_id)

  -- Wizard:show: plan, then match the books it has not seen.
  local plan, plan_err = s.planner:build()
  plan = plan or { books = 0, error = plan_err }
  local new_ids = {}
  for _, item in ipairs(Store:reviewItems()) do
    if item.state == "new" then
      table.insert(new_ids, item.book_id)
    end
  end
  local matched = #new_ids > 0 and s.matcher:matchAll(new_ids) or {}

  local ctx = { items = {}, links = {}, sidecar_status = {} }
  for _, sidecar in pairs(Env.sidecars) do
    ctx.sidecar_status[sidecar.partial_md5_checksum or ""] = sidecar.summary and sidecar.summary.status
  end
  local books = Store.collectRows(Store:open():prepare("SELECT * FROM book ORDER BY last_open"))
  local counts = {}
  for _, book in ipairs(books) do
    local item = Store:planItem(book.id) or {}
    ctx.items[book.id] = item
    ctx.links[book.id] = Store:activeLink(book.id)
    counts[item.state or "none"] = (counts[item.state or "none"] or 0) + 1
  end
  ctx.books, ctx.editions = catalog(api, user_id)

  snapshot("after_wizard_start.sqlite3")
  ctx.a = syncWrites(api, s)
  restore("after_wizard_start.sqlite3")
  acceptSuggestions(s)
  ctx.b = syncWrites(api, s)

  out("Hardcover dry run %s, user %s. Read requests: %d. Writes sent: 0 (recorded only).", os.date("%Y-%m-%d %H:%M"),
    tostring(user_id), api.requests)
  out("Plan: %d books, matched %s, unlinked %s, auto-accepted %s, plan error %s", plan.books,
    tostring(matched.matched), tostring(matched.unlinked), tostring(matched.accepted), dump(plan.error))
  local states = {}
  for state, n in pairs(counts) do
    table.insert(states, state .. "=" .. n)
  end
  table.sort(states)
  out("States after the wizard start: %s", table.concat(states, ", "))
  out("A. sync before the wizard: %d pending records, %d write calls", ctx.a.plan.actions, ctx.a.count)
  out("B. accept all suggestions, then sync: %d pending records, %d write calls", ctx.b.plan.actions, ctx.b.count)
  for _, book in ipairs(books) do
    printBook(book, ctx)
  end
  Env.cleanup()
end

local ok, err = pcall(main)
if not ok then
  io.stderr:write(tostring(err), "\n")
  Env.cleanup()
  os.exit(1)
end
