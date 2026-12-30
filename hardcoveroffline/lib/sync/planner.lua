local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")
local FlatDays = require("hardcoveroffline/lib/sync/flat_days")
local KoreaderSource = require("hardcoveroffline/lib/sources/koreader")
local Log = require("hardcoveroffline/lib/debug_log")
local Reconcile = require("hardcoveroffline/lib/sync/reconcile")
local Suggest = require("hardcoveroffline/lib/suggest")

local STATUS = HARDCOVER.STATUS
local UNDECIDED = Reconcile.UNDECIDED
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

for name, fn in pairs(Reconcile) do
  if type(fn) == "function" then
    Planner[name] = fn
  end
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

-- Days already recorded may be flat too (an edition changed, an older plugin version): each linked book is settled.
-- Settling decodes every day of the book, so a book with nothing to settle is left alone.
function Planner:collect()
  local books = KoreaderSource:scanBooks()
  self.items, self.links, self.flat = {}, {}, 0
  self.store:transaction(function()
    for _, book in ipairs(books) do
      local days, flat = KoreaderSource:deriveDays(book.md5)
      local item = self:suggestFor(book, days)
      local link = self.store:activeLink(book.id)
      self:followSidecar(book, item, link, days)
      self.items[book.id] = item
      if link then
        self.flat = self.flat
          + (flat or self.store:hasDaysToSettle(book.id) and FlatDays.settle(self.store, book.id) or 0)
        table.insert(self.links, { book = book, link = link })
      end
    end
  end)
  return books
end

-- The plan summary, or nil and the error of the shelf request: a plan without the shelf must not be sent.
function Planner:build()
  local start = Log.now()
  local summary, err = self:buildPlan()
  Log.event("plan_build", { books = summary and summary.books, actions = summary and summary.actions,
    review = summary and summary.review, attention = summary and summary.attention, flat = self.flat,
    ms = Log.since(start), err = err and (type(err) == "table" and "request" or tostring(err)) })
  return summary, err
end

function Planner:buildPlan()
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
  self.store:transaction(function()
    for _, action in ipairs(self.store:pendingActions(book_id)) do
      if action.type == "day" then
        self.store:setActionState(action.id, "skipped")
      end
    end
  end)
end

-- link.volume_of: the book is a volume of another local book; the link takes that book's edition. Returns the
-- other book's active link, nil when it is on another Hardcover book (an answer kept on the card from an earlier
-- pick).
function Planner:takeVolumeEdition(link)
  local other = link.volume_of and self.store:activeLink(link.volume_of)
  if not other or other.hc_book_id ~= link.hc_book_id then
    return nil
  end
  if other.hc_edition_id then
    link.hc_edition_id, link.edition_pages = other.hc_edition_id, other.edition_pages
  end
  return other
end

local function logDecision(book_id, decision)
  local link = decision.link or {}
  Log.event("decide", { book_id = book_id, status = decision.status, hc_book_id = link.hc_book_id,
    edition_id = link.hc_edition_id, volume_of = link.volume_of, add_dates = decision.add_dates,
    daily = decision.daily })
end

-- true, or nil and "sent" when the decision would relink a book something was already sent for.
-- On a conflict card the user overrides the shelf they saw; an empty one ({}) is a book removed on the website,
-- and the changed payload puts its already sent status back in the queue.
-- A volume joins the other book's group; link.volume_of = false (the user said the books are not volumes) leaves it.
function Planner:decide(book_id, decision)
  Planner.decisions = Planner.decisions + 1
  local item = self.store:planItem(book_id) or { book_id = book_id }
  local over = item.state == "conflict" and (item.remote or {}) or nil
  local other = decision.link and self:takeVolumeEdition(decision.link)
  logDecision(book_id, decision)
  local link, err
  self.store:transaction(function()
    link, err = self:applyLink(book_id, decision.link)
    if err then
      return
    end
    if link and other then
      self.store:joinVolumeGroup(book_id, decision.link.volume_of)
    elseif link and decision.link and decision.link.volume_of == false then
      self.store:leaveVolumeGroup(book_id)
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
