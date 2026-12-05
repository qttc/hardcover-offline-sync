local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")
local Log = require("hardcoveroffline/lib/debug_log")

local Matcher = {
  max_candidates = 5,
}
Matcher.__index = Matcher

function Matcher:new(o)
  return setmetatable(o or {}, self)
end

local function authorNames(contributions)
  local names = {}
  for _, contribution in ipairs(contributions or {}) do
    local author = contribution.author
    if author and author.name then
      table.insert(names, author.name)
    end
  end
  return table.concat(names, ", ")
end

local function fromEdition(edition)
  return {
    hc_book_id = edition.book.id,
    hc_edition_id = edition.id,
    edition_pages = edition.pages,
    title = edition.book.title,
    authors = authorNames(edition.book.contributions),
    method = "isbn",
  }
end

local function fromBook(book, method)
  return {
    hc_book_id = book.book_id,
    title = book.title,
    authors = authorNames(book.contributions),
    release_year = book.release_year,
    users_read_count = book.users_read_count,
    method = method,
  }
end

-- KOReader statistics keep several authors in one field, one per line; the search wants one.
local function firstAuthor(authors)
  return authors and authors:match("^[^\n]+")
end

function Matcher:searchCandidates(query, author, method)
  local books, err = self.api:findBooks(query, author, self.user_id)
  if not books then
    return nil, err
  end
  local candidates = {}
  for i = 1, math.min(#books, self.max_candidates) do
    table.insert(candidates, fromBook(books[i], method))
  end
  return candidates
end

function Matcher:isbnCandidates(books)
  local isbns = {}
  for _, book in ipairs(books) do
    if book.isbn then
      table.insert(isbns, book.isbn)
    end
  end
  if #isbns == 0 then
    return {}
  end
  local by_isbn = {}
  for _, edition in ipairs(self.api:findEditionsByIsbn(isbns) or {}) do
    local candidate = fromEdition(edition)
    for _, key in ipairs({ "isbn_13", "isbn_10" }) do
      local isbn = edition[key]
      if isbn then
        by_isbn[isbn] = by_isbn[isbn] or { candidate }
      end
    end
  end
  return by_isbn
end

-- Two local books on one Hardcover book are how wrong old auto-links surface (ARCHITECTURE §7): a candidate is
-- checked against the active links only. A guess for another unlinked book is not a link and proves nothing.
function Matcher:markDuplicates(items)
  local linked = {}
  for _, link in ipairs(self.store:activeHcBookIds()) do
    linked[link.hc_book_id] = link.book_id
  end
  for _, item in ipairs(items) do
    local first = item.candidates[1]
    local other = first and linked[first.hc_book_id]
    if other and other ~= item.book_id then
      item.state = "needs_confirm"
    end
  end
end

-- An ISBN link needs no confirmation, but only a suggested Read skips the card: an unseen DNF spoils the shelf.
function Matcher:autoAccept(items)
  if self.store:meta("isbn_auto_accept") ~= "1" then
    return 0
  end
  local planner = require("hardcoveroffline/lib/sync/planner"):new({ store = self.store, api = self.api })
  local accepted = 0
  for _, item in ipairs(items) do
    local candidate = item.candidates[1]
    if item.state == "matched" and candidate.method == "isbn" and item.suggest_status == HARDCOVER.STATUS.FINISHED
      and not self.store:activeLink(item.book_id) then
      planner:decide(item.book_id, { status = item.suggest_status, started_at = item.started_at,
        finished_at = item.finished_at, link = { hc_book_id = candidate.hc_book_id,
        hc_edition_id = candidate.hc_edition_id, edition_pages = candidate.edition_pages, method = "isbn",
        confirmed = true, title = candidate.title } })
      accepted = accepted + 1
    end
  end
  return accepted
end

-- A book with an active link (legacy or confirmed) keeps it and its plan state: its card checks the link.
function Matcher:matchAll(book_ids)
  local books = {}
  for _, book_id in ipairs(book_ids) do
    if not self.store:activeLink(book_id) then
      table.insert(books, self.store:book(book_id))
    end
  end
  local by_isbn = self:isbnCandidates(books)
  local items = {}
  local summary = { matched = 0, unlinked = 0 }
  for _, book in ipairs(books) do
    local candidates = by_isbn[book.isbn] or self:searchCandidates(book.title, firstAuthor(book.authors), "title")
    if candidates then
      local item = self.store:planItem(book.id) or { book_id = book.id }
      item.candidates = candidates
      item.state = #candidates > 0 and "matched" or "unlinked"
      Log.event("match", { book_id = book.id, method = candidates[1] and candidates[1].method or "none",
        candidates = #candidates })
      summary[item.state] = summary[item.state] + 1
      table.insert(items, item)
    end
  end
  self:markDuplicates(items)
  self.store:transaction(function()
    for _, item in ipairs(items) do
      self.store:savePlanItem(item)
    end
  end)
  summary.accepted = self:autoAccept(items)
  return summary
end

function Matcher:search(book_id, query)
  local book = self.store:book(book_id)
  return self:searchCandidates(query or book.title, query == nil and firstAuthor(book.authors) or nil, "manual")
end

local function isEbook(edition)
  local format = (edition.edition_format or ""):lower()
  return format:find("e%-?book") or format:find("kindle") or format:find("epub")
end

local function editionRank(edition, language)
  local code = edition.language and edition.language.code2
  return (isEbook(edition) and 4 or 0) + ((edition.pages or 0) > 0 and 2 or 0)
    + (language and code == language and 1 or 0)
end

-- language: code2 of the local book when known.
function Matcher:editions(hc_book_id, language)
  local editions = self.api:findEditions(hc_book_id, self.user_id) or {}
  local ranks = {}
  for i, edition in ipairs(editions) do
    ranks[edition] = editionRank(edition, language) * 10000 - i
  end
  table.sort(editions, function(a, b) return ranks[a] > ranks[b] end)
  return editions
end

return Matcher
