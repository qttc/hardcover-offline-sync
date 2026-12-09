-- The plugin's flows as main.lua and the ui/ screens drive them, without widgets:
-- wizard = planner:build → matcher:matchAll(new) → a card decision per book (wizard.lua);
-- sync = planner:build → confirm → engine:run (sync_progress.lua confirmAndRun). The wizard's "Send" is
-- App.wizard followed by App.sync: decisions are queued after the wizard's build, so the plan is built again.
local Env = require("spec/e2e/support/env")
local Gen = require("spec/e2e/support/stats_gen")

local CardDraft = require("hardcoveroffline/lib/ui/card_draft")
local Engine = require("hardcoveroffline/lib/sync/engine")
local Limiter = require("hardcoveroffline/lib/sync/limiter")
local Matcher = require("hardcoveroffline/lib/matcher")
local Planner = require("hardcoveroffline/lib/sync/planner")
local Store = require("hardcoveroffline/lib/store")

local App = {}

App.USER_ID = 1

-- Fresh device: temp settings dir, statistics with `books`, sidecars for each, store opened.
-- book.status / book.isbn go to the sidecar.
function App.device(books)
  Env.reset()
  Gen.write(Env.dir, books)
  for _, book in ipairs(books) do
    Env.addSidecar("/books/" .. book.md5 .. ".epub", book.md5, book.status,
      { title = book.title, authors = book.authors, identifiers = book.isbn and ("isbn:" .. book.isbn) or nil })
  end
  Store:open()
  return Store
end

function App.services(api)
  return {
    store = Store,
    planner = Planner:new({ store = Store, api = api, user_id = App.USER_ID }),
    matcher = Matcher:new({ store = Store, api = api, user_id = App.USER_ID }),
    engine = Engine:new({ store = Store, api = api, limiter = Limiter:new({}) }),
  }
end

-- decide(book, draft) may edit the draft (confirm the match, set status) and returns false to leave the card.
-- Default: accept the suggestion only where the card would let "Next" through.
function App.wizard(api, decide)
  local services = App.services(api)
  services.planner:build()
  local new_ids = {}
  for _, item in ipairs(Store:reviewItems()) do
    if item.state == "new" then
      table.insert(new_ids, item.book_id)
    end
  end
  local summary = { accepted = 0 }
  if #new_ids > 0 then
    summary = services.matcher:matchAll(new_ids)
  end
  local shown = {}
  for _, item in ipairs(Store:reviewItems()) do
    local book = Store:book(item.book_id)
    table.insert(shown, book)
    local draft = CardDraft.load(Store, book)
    local go = decide and decide(book, draft)
    if go ~= false and CardDraft.canProceed(draft) then
      services.planner:decide(book.id, CardDraft.decision(draft))
    end
  end
  summary.shown = shown
  return summary, services
end

-- Build, confirm screen, sending, as sync_progress does. Returns the engine result (nil when the run was killed);
-- with nothing to send the confirm step shows a message and the engine does not run: { nothing = true }.
function App.sync(api)
  local services = App.services(api)
  local ok, plan = pcall(services.planner.build, services.planner)
  if not ok then
    if plan == require("spec/e2e/support/fake_hardcover").KILLED then
      return nil
    end
    error(plan, 0)
  end
  if Store:pendingCount() == 0 then
    return { nothing = true, sent = 0, skipped = 0, failed = 0, errors = {} }, plan, services
  end
  return App.run(services), plan, services
end

-- The engine run alone, on whatever plan the planner built last.
function App.run(services)
  local result
  services.engine:run(function() end, function(r) result = r end)
  Env.drain()
  return result
end

-- The old plugin's hardcoversync_settings.lua: books[path] = { book_id, edition_id, pages, title }.
-- Opens the store the way main.lua does (HardcoverSettings:store), which runs the one-time migration.
-- The settings module caches the store, so it is reloaded to behave like a fresh plugin start.
App.LEGACY_SETTINGS = "hardcoversync_settings.lua"

function App.legacyStart(books_by_path)
  local path = Env.dir .. "/" .. App.LEGACY_SETTINGS
  if books_by_path then
    Env.lua_settings[path] = { books = books_by_path }
  end
  package.loaded["hardcoveroffline/lib/hardcover_settings"] = nil
  local HardcoverSettings = require("hardcoveroffline/lib/hardcover_settings")
  return HardcoverSettings:new(path):store()
end

function App.bookPath(book)
  return "/books/" .. book.md5 .. ".epub"
end

-- Rows of the plugin database for checks the store has no function for (read-only, test side).
function App.query(sql)
  local SQ3 = require("lua-ljsqlite3/init")
  local db = SQ3.open(Env.dir .. "/hardcoveroffline.sqlite3", "ro")
  local rows = Store.collectRows(db:prepare(sql))
  db:close()
  return rows
end

-- The last line of the debug journal for an event, its fields as a table of strings; nil when not logged.
function App.journal(name)
  local file = io.open(Env.dir .. "/hardcoveroffline.log")
  local found
  for line in file and file:lines() or function() end do
    if line:match("^%S+ (%S+)") == name then
      found = {}
      for key, value in line:gmatch("([%w_]+)=(%S+)") do
        found[key] = value
      end
    end
  end
  if file then
    file:close()
  end
  return found
end

-- Rows changed through the plugin's own connection so far: a step that writes nothing leaves it as it was.
function App.changes()
  return Store.queryRow("SELECT total_changes() AS n").n
end

-- Actions of the store in a state, optionally of one type.
function App.actions(state, type)
  local result = {}
  for _, action in ipairs(Store:actionsInState(state)) do
    if not type or action.type == type then
      table.insert(result, action)
    end
  end
  return result
end

-- Mutating calls only: reads of the shelf and the catalog do not change Hardcover.
local WRITES = { insertUserBook = true, updateUserBook = true, updateRating = true, insertRead = true,
  updateRead = true, deleteRead = true, deleteJournal = true, createJournalEntry = true }

function App.writes(api, filter)
  local result = {}
  for _, call in ipairs(api.calls) do
    if WRITES[call.method] and (not filter or filter(call)) then
      table.insert(result, call)
    end
  end
  return result
end

-- Calls that target one Hardcover book, by user_book id or read id.
function App.writesFor(api, hc_book_id)
  local user_book = api:userBookByBook(hc_book_id)
  if not user_book then
    return App.writes(api, function(call)
      return type(call.args[1]) == "table" and call.args[1].book_id == hc_book_id
    end)
  end
  local read_ids = {}
  for _, read in ipairs(api:readsOf(hc_book_id)) do
    read_ids[read.id] = true
  end
  return App.writes(api, function(call)
    local first = call.args[1]
    if type(first) == "table" then
      return first.book_id == hc_book_id
    end
    if call.method == "updateRead" or call.method == "deleteRead" then
      return read_ids[first] == true
    end
    return first == user_book.id
  end)
end

return App
