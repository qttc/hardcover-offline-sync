local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")
local Compare = require("hardcoveroffline/lib/sync/compare")
local KoreaderSource = require("hardcoveroffline/lib/sources/koreader")
local Suggest = require("hardcoveroffline/lib/suggest")

local STATUS = HARDCOVER.STATUS
local UNDECIDED = { new = true, matched = true, unlinked = true, needs_confirm = true }
local REVIEW = { new = true, matched = true, needs_confirm = true }
-- KOReader's summary.status → Hardcover status.
local SIDECAR_STATUS = { reading = STATUS.READING, complete = STATUS.FINISHED, abandoned = STATUS.DNF }

-- A plan older than this is built again before sending: the user may have changed the shelf on the website.
local FRESH_SECONDS = 600

local Planner = {
  DUPLICATE_REASON = "duplicate", -- Suggest.reasonText keys
  REMOVED_REASON = "removed_from_shelf",
  -- decisions counts planner:decide calls; fresh is what the last build that read the shelf saw of it. A run takes
  -- the build only if no decision came after it: a decision queues actions the build did not compare with the shelf.
  decisions = 0,
  fresh = nil,
}
Planner.__index = Planner

function Planner:new(o)
  return setmetatable(o or {}, self)
end

-- A conflict waits for the user's choice in decide, a later plan does not clear it.
-- A legacy link never skips its card: the old plugin may have put the book on a wrong Hardcover book.
local function nextState(item, link, user_book, conflict, waiting_pages)
  if conflict or item.state == "conflict" then
    return "conflict"
  end
  if UNDECIDED[item.state] and link.method ~= "legacy" and user_book and user_book.status_id == item.suggest_status then
    return "in_sync"
  end
  return waiting_pages and "no_pages" or item.state
end

function Planner.shelfFresh(now)
  local fresh = Planner.fresh
  return fresh ~= nil and fresh.decisions == Planner.decisions and (now or os.time()) - fresh.at <= FRESH_SECONDS
end

function Planner:suggestFor(book, days)
  local item = self.store:planItem(book.id) or { book_id = book.id, state = "new" }
  if not UNDECIDED[item.state] then
    return item
  end
  local stats = #days > 0 and { pct = days[#days].pct, first_at = days[1].first_at or days[1].last_at,
    last_at = days[#days].last_at }
  local suggestion = Suggest:status(book, stats or nil, { stale_days = tonumber(self.store:meta("stale_days")) })
  item.suggest_status, item.suggest_reason, item.suggest_params = suggestion.status, suggestion.reason,
    suggestion.params
  item.started_at = item.started_at or suggestion.started_at
  item.finished_at = item.finished_at or suggestion.finished_at
  self.store:savePlanItem(item)
  return item
end

-- A book off the shelf with no status of its own on the way: what is left (days, rating) would wait for a shelf
-- entry forever, and putting the book back is the user's call, so it goes to attention until decided again. That
-- holds whether the plugin or the website put it there (in_sync, skipped). A book still to decide gets its card
-- instead, one without edition pages is in attention already. A status in flight or due for a retry puts it there.
local STATUS_ON_THE_WAY = { pending = true, sending = true, failed = true }

function Planner:removedFromShelf(item, link, user_book, actions)
  if user_book or UNDECIDED[item.state] or item.state == "no_pages" or #actions == 0 then
    return false
  end
  for _, action in ipairs(self.store:bookActions(item.book_id)) do
    if action.type == "status" and action.link_id == link.id and STATUS_ON_THE_WAY[action.state] then
      return false
    end
  end
  return true
end

function Planner:reconcileBook(book, link, user_book)
  local conflict, waiting_pages = false, false
  local actions = self.store:pendingActions(book.id)
  for _, action in ipairs(actions) do
    local covered = action.type == "read" and Compare.readCovered(action, user_book)
      or action.type ~= "read" and Compare.onServer(action, user_book, link.edition_pages)
    if covered then
      self.store:setActionState(action.id, "skipped")
    elseif Compare.isConflict(action, link, user_book) then
      conflict = true
    end
    waiting_pages = waiting_pages or (action.type == "day" and not link.edition_pages)
  end
  self.store:saveRemote(link.id, user_book)
  local item = self.items[book.id] or self.store:planItem(book.id) or { book_id = book.id, state = "new" }
  item.state = nextState(item, link, user_book, conflict, waiting_pages)
  if self:removedFromShelf(item, link, user_book, actions) then
    item.state, item.suggest_reason = "conflict", Planner.REMOVED_REASON
  end
  item.remote = Compare.remoteSummary(user_book)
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

-- KOReader v2026.07.1 sends no event when the file browser changes a book's status, so every plan compares the
-- sidecar with the one seen last time. A change on a decided, linked book is the user's: status and dates queue.
function Planner:followSidecar(book, item, link, days)
  local previous = self.store:book(book.id).sidecar_status
  if book.status == previous then
    return
  end
  self.store:setSidecarStatus(book.id, book.status)
  local status = SIDECAR_STATUS[book.status]
  if previous == nil or not status or UNDECIDED[item.state] or not (link and link.confirmed == 1) then
    return
  end
  local first, last = days[1], days[#days]
  item.status = status
  item.started_at = item.started_at or first and (first.first_at or first.last_at)
  item.finished_at = status == STATUS.FINISHED and (last and last.last_at or os.time()) or nil
  self.store:savePlanItem(item)
  self:queueDecision(book.id, link.id, { status = status, started_at = item.started_at,
    finished_at = item.finished_at })
end

function Planner:collect()
  local books = KoreaderSource:scanBooks()
  self.items, self.links = {}, {}
  self.store:transaction(function()
    for _, book in ipairs(books) do
      local days = KoreaderSource:deriveDays(book.md5)
      local item = self:suggestFor(book, days)
      local link = self.store:activeLink(book.id)
      self:followSidecar(book, item, link, days)
      self.items[book.id] = item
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

-- The plan summary, or nil and the error of the shelf request: a plan without the shelf must not be sent.
function Planner:build()
  Planner.fresh = nil
  local books = self:collect()
  local summary = { books = #books, review = 0 }
  if #self.links > 0 then
    local hc_book_ids = {}
    for _, entry in ipairs(self.links) do
      table.insert(hc_book_ids, entry.link.hc_book_id)
    end
    -- One request for the whole shelf; nil is a failed request, not an empty shelf.
    local remote, err = self.api:findUserBooks(hc_book_ids, self.user_id)
    if not remote then
      return nil, err
    end
    self:reconcile(remote)
    self:flagDuplicates()
  end
  for _, item in pairs(self.items) do
    if REVIEW[item.state] and item.suggest_status then
      summary.review = summary.review + 1
    end
  end
  summary.actions = self.store:pendingCount()
  summary.attention = #self.store:attention()
  Planner.fresh = { decisions = Planner.decisions, at = os.time() }
  return summary
end

-- Keeps the link when only the edition changes: a new link would send the history again.
-- nil and "sent" when the book would move to another Hardcover book after something went out (v2).
function Planner:applyLink(book_id, link)
  local active = self.store:activeLink(book_id)
  if not link then
    return active
  end
  if active and active.hc_book_id == link.hc_book_id then
    self.store:updateLink(active.id, link)
    return active
  end
  local link_id, err = self.store:setLink(book_id, link)
  return link_id and { id = link_id }, err
end

-- One status key per read: Reading → Read → Reading leaves the last choice, not two keys of which one was sent.
-- over: the shelf the user saw on a conflict card and chose to override.
function Planner:queueDecision(book_id, link_id, decision, over)
  local function queue(type, key, payload)
    payload.over = over
    self.store:upsertAction({ book_id = book_id, link_id = link_id, type = type, key = key, payload = payload,
      occurred_at = decision.finished_at or decision.started_at or os.time(), source = "user" })
  end
  queue("status", "status:1", { status_id = decision.status })
  if decision.status ~= STATUS.TO_READ and decision.add_dates ~= false then
    queue("read", "read:1", { started_at = decision.started_at, finished_at = decision.finished_at })
  end
  if decision.rating then
    queue("rating", "rating", { rating = decision.rating })
  end
end

-- add_dates = false: a Read book without reads on the shelf stays as it is, its reading days do not go out.
function Planner:skipDays(book_id)
  for _, action in ipairs(self.store:pendingActions(book_id)) do
    if action.type == "day" then
      self.store:setActionState(action.id, "skipped")
    end
  end
end

-- true, or nil and "sent" when the decision would relink a book something was already sent for.
-- On a conflict card the user overrides the shelf they saw; an empty one ({}) is a book removed on the website,
-- and the changed payload puts its already sent status back in the queue.
function Planner:decide(book_id, decision)
  Planner.decisions = Planner.decisions + 1
  local item = self.store:planItem(book_id) or { book_id = book_id }
  local over = item.state == "conflict" and (item.remote or {}) or nil
  local link, err
  self.store:transaction(function()
    link, err = self:applyLink(book_id, decision.link)
    if err then
      return
    end
    item.status, item.rating, item.daily = decision.status, decision.rating, decision.daily
    item.started_at, item.finished_at = decision.started_at, decision.finished_at
    item.state = decision.status and "decided" or "skipped"
    item.decided_at = os.time()
    self.store:savePlanItem(item)
    if link and decision.status then
      self:queueDecision(book_id, link.id, decision, over)
    end
  end)
  if err then
    return nil, err
  end
  local book = self.store:book(book_id)
  if link and decision.status and book.md5 then
    KoreaderSource:deriveDays(book.md5)
  end
  if decision.add_dates == false then
    self:skipDays(book_id)
  end
  return true
end

return Planner
