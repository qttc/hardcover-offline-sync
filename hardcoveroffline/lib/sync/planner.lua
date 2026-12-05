local _ = require("hardcoveroffline/lib/l10n")
local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")
local KoreaderSource = require("hardcoveroffline/lib/sources/koreader")
local PageMapper = require("hardcoveroffline/lib/page_mapper")
local Suggest = require("hardcoveroffline/lib/suggest")

local STATUS = HARDCOVER.STATUS
-- Want → Reading → Read/DNF: a status further down the chain wins over a server change.
local STATUS_RANK = { [STATUS.TO_READ] = 1, [STATUS.READING] = 2, [STATUS.FINISHED] = 3, [STATUS.DNF] = 3 }
local UNDECIDED = { new = true, matched = true, unlinked = true, needs_confirm = true }
local REVIEW = { new = true, matched = true, needs_confirm = true }

local Planner = {
  DUPLICATE_REASON = _("Two books are linked to the same Hardcover book"),
}
Planner.__index = Planner

function Planner:new(o)
  return setmetatable(o or {}, self)
end

function Planner.isoDate(ts)
  return ts and os.date("%Y-%m-%d", ts)
end

-- user_book_reads come ordered by id, the last one is the current read.
function Planner.lastRead(user_book)
  local reads = user_book and user_book.user_book_reads
  return reads and reads[#reads]
end

-- Whether the server already holds what the action would send, and the remote id it lives under.
-- Progress goes out in ascending order, so a server page at or past the day's page means the day arrived.
function Planner.onServer(action, user_book, edition_pages)
  if not user_book then
    return false
  end
  local payload = action.payload or {}
  local read = Planner.lastRead(user_book)
  if action.type == "status" then
    return user_book.status_id == payload.status_id, user_book.id
  elseif action.type == "rating" then
    return user_book.rating == payload.rating, user_book.id
  elseif action.type == "day" then
    return read ~= nil and edition_pages ~= nil
      and (read.progress_pages or 0) >= PageMapper.mapPct(payload.pct, edition_pages), read and read.id
  elseif action.type == "read" then
    for _, remote_read in ipairs(user_book.user_book_reads or {}) do
      if remote_read.started_at == Planner.isoDate(payload.started_at) then
        return true, remote_read.id
      end
    end
  end
  return false
end

local function isConflict(action, seen, user_book)
  if not user_book then
    return false
  end
  local changed_on_server = not seen or seen.status_id ~= user_book.status_id
  if action.type == "rating" then
    return user_book.rating ~= nil and (not seen or seen.rating ~= user_book.rating)
  end
  return action.type == "status" and changed_on_server
    and (STATUS_RANK[action.payload.status_id] or 0) <= (STATUS_RANK[user_book.status_id] or 0)
end

-- A conflict waits for the user's choice in decide, a later plan does not clear it.
local function nextState(item, user_book, conflict, waiting_pages)
  if conflict or item.state == "conflict" then
    return "conflict"
  end
  if UNDECIDED[item.state] and user_book and user_book.status_id == item.suggest_status then
    return "in_sync"
  end
  return waiting_pages and "no_pages" or item.state
end

function Planner:suggestFor(book, days)
  local item = self.store:planItem(book.id) or { book_id = book.id, state = "new" }
  if not UNDECIDED[item.state] then
    return item
  end
  local stats = #days > 0 and { pct = days[#days].pct, first_at = days[1].last_at, last_at = days[#days].last_at }
  local suggestion = Suggest:status(book, stats or nil, { stale_days = tonumber(self.store:meta("stale_days")) })
  item.suggest_status, item.suggest_reason = suggestion.status, suggestion.reason
  item.started_at = item.started_at or suggestion.started_at
  item.finished_at = item.finished_at or suggestion.finished_at
  self.store:savePlanItem(item)
  return item
end

function Planner:reconcileBook(book, link, user_book)
  local conflict, waiting_pages = false, false
  for _, action in ipairs(self.store:pendingActions(book.id)) do
    if action.type ~= "read" and Planner.onServer(action, user_book, link.edition_pages) then
      self.store:setActionState(action.id, "skipped")
    elseif isConflict(action, link.remote_seen, user_book) then
      conflict = true
    end
    waiting_pages = waiting_pages or (action.type == "day" and not link.edition_pages)
  end
  self.store:saveRemote(link.id, user_book)
  local item = self.items[book.id] or self.store:planItem(book.id) or { book_id = book.id, state = "new" }
  item.state = nextState(item, user_book, conflict, waiting_pages)
  self.store:savePlanItem(item)
  self.items[book.id] = item
end

-- remote_user_books: answer of findUserBooks for the linked books collected by build.
function Planner:reconcile(remote_user_books)
  local by_book = {}
  for _, user_book in ipairs(remote_user_books) do
    by_book[user_book.book_id] = user_book
  end
  self.store:transaction(function()
    for _, entry in ipairs(self.links) do
      self:reconcileBook(entry.book, entry.link, by_book[entry.link.hc_book_id])
    end
  end)
end

function Planner:collect()
  local books = KoreaderSource:scanBooks()
  self.items, self.links = {}, {}
  self.store:transaction(function()
    for _, book in ipairs(books) do
      self.items[book.id] = self:suggestFor(book, KoreaderSource:deriveDays(book.md5))
      local link = self.store:activeLink(book.id)
      if link then
        table.insert(self.links, { book = book, link = link })
      end
    end
  end)
  return books
end

-- Two local books on one Hardcover book are how wrong old auto-links surface (ARCHITECTURE §7).
-- A book the user already decided keeps its decision.
function Planner:flagDuplicates()
  local count = {}
  for _, entry in ipairs(self.links) do
    count[entry.link.hc_book_id] = (count[entry.link.hc_book_id] or 0) + 1
  end
  self.store:transaction(function()
    for _, entry in ipairs(self.links) do
      local item = self.items[entry.book.id]
      if count[entry.link.hc_book_id] > 1 and (UNDECIDED[item.state] or item.state == "in_sync") then
        item.state, item.suggest_reason = "needs_confirm", Planner.DUPLICATE_REASON
        self.store:savePlanItem(item)
      end
    end
  end)
end

function Planner:build()
  local books = self:collect()
  local summary = { books = #books, review = 0 }
  if #self.links > 0 then
    local hc_book_ids = {}
    for _, entry in ipairs(self.links) do
      table.insert(hc_book_ids, entry.link.hc_book_id)
    end
    -- One request for the whole shelf; nil is a failed request, not an empty shelf.
    local remote, err = self.api:findUserBooks(hc_book_ids, self.user_id)
    if remote then
      self:reconcile(remote)
    else
      summary.error = err
    end
    self:flagDuplicates()
  end
  for _, item in pairs(self.items) do
    if REVIEW[item.state] and item.suggest_status then
      summary.review = summary.review + 1
    end
  end
  summary.actions = self.store:pendingCount()
  summary.attention = #self.store:attention()
  return summary
end

-- Keeps the link when only the edition changes: a new link would send the history again.
function Planner:applyLink(book_id, link)
  local active = self.store:activeLink(book_id)
  if not link then
    return active
  end
  if active and active.hc_book_id == link.hc_book_id then
    self.store:updateLink(active.id, link)
    return active
  end
  return { id = self.store:setLink(book_id, link) }
end

function Planner:queueDecision(book_id, link_id, decision)
  local function queue(type, key, payload)
    self.store:upsertAction({ book_id = book_id, link_id = link_id, type = type, key = key, payload = payload,
      occurred_at = decision.finished_at or decision.started_at or os.time(), source = "user" })
  end
  local status_key = "status:1:" .. decision.status
  for _, action in ipairs(self.store:pendingActions(book_id)) do
    if action.type == "status" and action.key ~= status_key then
      self.store:setActionState(action.id, "superseded")
    end
  end
  queue("status", status_key, { status_id = decision.status })
  if decision.status ~= STATUS.TO_READ then
    queue("read", "read:1", { started_at = decision.started_at, finished_at = decision.finished_at })
  end
  if decision.rating then
    queue("rating", "rating", { rating = decision.rating })
  end
end

function Planner:decide(book_id, decision)
  local item = self.store:planItem(book_id) or { book_id = book_id }
  local link
  self.store:transaction(function()
    link = self:applyLink(book_id, decision.link)
    item.status, item.rating, item.daily = decision.status, decision.rating, decision.daily
    item.started_at, item.finished_at = decision.started_at, decision.finished_at
    item.state = decision.status and "decided" or "skipped"
    item.decided_at = os.time()
    self.store:savePlanItem(item)
    if link and decision.status then
      self:queueDecision(book_id, link.id, decision)
    end
  end)
  local book = self.store:book(book_id)
  if link and decision.status and book.md5 then
    KoreaderSource:deriveDays(book.md5)
  end
end

return Planner
