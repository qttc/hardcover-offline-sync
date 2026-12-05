local Compare = require("hardcoveroffline/lib/sync/compare")
local Log = require("hardcoveroffline/lib/debug_log")
local Volumes = require("hardcoveroffline/lib/sync/volumes")

-- The plan against the shelf: what already arrived, what conflicts, which state each book ends in. Mixed into the
-- planner, which owns store, items and links.
local Reconcile = {
  UNDECIDED = { new = true, matched = true, unlinked = true, needs_confirm = true },
}
local UNDECIDED = Reconcile.UNDECIDED

-- A conflict waits for the user's choice in decide, a later plan does not clear it.
-- A legacy link never skips its card: the old plugin may have put the book on a wrong Hardcover book.
-- Pages arriving (an edition adopted from the shelf) end no_pages: the book's days can go out as decided.
local function nextState(item, link, user_book, conflict, waiting_pages)
  if conflict or item.state == "conflict" then
    return "conflict"
  end
  if UNDECIDED[item.state] and link.method ~= "legacy" and user_book and user_book.status_id == item.suggest_status then
    return "in_sync"
  end
  if waiting_pages then
    return "no_pages"
  end
  return item.state == "no_pages" and link.edition_pages and "decided" or item.state
end

-- A book off the shelf with no status of its own on the way: what is left (days, rating) would wait for a shelf
-- entry forever, and putting the book back is the user's call, so it goes to attention until decided again. That
-- holds whether the plugin or the website put it there (in_sync, skipped). A book still to decide gets its card
-- instead, one without edition pages is in attention already. A status in flight or due for a retry puts it there.
-- A volume group's status is its lead's: the lead is judged, the other volumes never send one.
local STATUS_ON_THE_WAY = { pending = true, sending = true, failed = true }

function Reconcile:removedFromShelf(item, link, user_book, actions, view)
  if user_book or UNDECIDED[item.state] or item.state == "no_pages" or #actions == 0
    or view and view.lead ~= item.book_id then
    return false
  end
  for _, action in ipairs(self.store:bookActions(item.book_id)) do
    if action.type == "status" and action.link_id == link.id and STATUS_ON_THE_WAY[action.state] then
      return false
    end
  end
  return true
end

-- A title match has no edition, so its days would wait forever; Hardcover itself puts one on the user_book.
function Reconcile:adoptShelfEdition(book, link, user_book)
  local edition = user_book and user_book.edition
  if link.edition_pages or not (edition and edition.pages and user_book.edition_id) then
    return
  end
  link.hc_edition_id, link.edition_pages = user_book.edition_id, edition.pages
  self.store:updateLink(link.id, { hc_edition_id = link.hc_edition_id, edition_pages = link.edition_pages,
    method = link.method, confirmed = link.confirmed == 1, title = link.title, edition_label = link.edition_label })
  Log.event("decide", { book_id = book.id, edition_id = link.hc_edition_id, pages = link.edition_pages,
    source = "shelf" })
end

local CONFLICT_FIELD = { status = "status_id", rating = "rating", read = "finished_at" }

local function logConflict(action, user_book)
  local field = CONFLICT_FIELD[action.type]
  local remote = field == "finished_at" and (Compare.lastRead(user_book) or {}).finished_at or user_book[field]
  local value = action.payload[field]
  Log.event("conflict", { book_id = action.book_id, field = field, remote = remote,
    ["local"] = field == "finished_at" and Compare.isoDate(value) or value })
end

-- A volume's day and read are compared as the group sends them: the share of the whole, the group's dates. A
-- member's status and rating never go out (Volumes.overruled), so they cannot conflict either.
function Reconcile:reconcileBook(book, link, user_book)
  local conflict, waiting_pages = false, false
  local actions = self.store:pendingActions(book.id)
  local view = Volumes.of(self.store, book.id)
  self:adoptShelfEdition(book, link, user_book)
  for _, action in ipairs(actions) do
    local compared = Volumes.scale(view, action)
    local covered = Volumes.overruled(view, action)
      or action.type == "read" and Compare.readCovered(compared, user_book)
      or action.type ~= "read" and Compare.onServer(compared, user_book, link.edition_pages)
    if covered then
      self.store:setActionState(action.id, "skipped")
    elseif Compare.isConflict(compared, link, user_book) then
      conflict = true
      logConflict(compared, user_book)
    end
    waiting_pages = waiting_pages or (action.type == "day" and not link.edition_pages)
  end
  self.store:saveRemote(link.id, user_book)
  local item = self.items[book.id] or self.store:planItem(book.id) or { book_id = book.id, state = "new" }
  item.state = nextState(item, link, user_book, conflict, waiting_pages)
  if self:removedFromShelf(item, link, user_book, actions, view) then
    item.state, item.suggest_reason = "conflict", self.REMOVED_REASON
  end
  item.remote = Compare.remoteSummary(user_book)
  self.store:savePlanItem(item)
  self.items[book.id] = item
end

-- remote_user_books: answer of findUserBooks for the linked books collected by build.
function Reconcile:reconcile(remote_user_books)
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

-- Two local books on one Hardcover book are how wrong old auto-links surface (ARCHITECTURE §7); the volumes of
-- one group count as one book. A book the user already decided keeps its decision.
function Reconcile:flagDuplicates()
  local owners, count = {}, {}
  for _, entry in ipairs(self.links) do
    local hc_book_id, owner = entry.link.hc_book_id, entry.link.volume_group or -entry.book.id
    owners[hc_book_id] = owners[hc_book_id] or {}
    if not owners[hc_book_id][owner] then
      owners[hc_book_id][owner] = true
      count[hc_book_id] = (count[hc_book_id] or 0) + 1
    end
  end
  self.store:transaction(function()
    for _, entry in ipairs(self.links) do
      local item = self.items[entry.book.id]
      if count[entry.link.hc_book_id] > 1 and (UNDECIDED[item.state] or item.state == "in_sync") then
        item.state, item.suggest_reason = "needs_confirm", self.DUPLICATE_REASON
        self.store:savePlanItem(item)
      end
    end
  end)
end

return Reconcile
