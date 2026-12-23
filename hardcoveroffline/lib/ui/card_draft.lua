local T = require("ffi/util").template

local _ = require("hardcoveroffline/lib/l10n")
local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")

local STATUS = HARDCOVER.STATUS
-- plan_item.volume_of for «No» in the volumes dialog: the book leaves any volume group (draft.volume_of = false).
local NOT_VOLUME = 0

-- What the user chose on a book card so far: read from plan_item and the active link, written back on every tap.
local CardDraft = {
  STATUSES = { { STATUS.TO_READ, _("To read") }, { STATUS.READING, _("Reading") }, { STATUS.FINISHED, _("Read") },
    { STATUS.PAUSED, _("Paused") }, { STATUS.DNF, _("Abandoned") } },
  STATUS_NAME = {},
}
for _i, s in ipairs(CardDraft.STATUSES) do
  CardDraft.STATUS_NAME[s[1]] = s[2]
end

function CardDraft.formatPages(pages)
  return _.plural(pages, "%1 page", "%1 pages")
end

-- Rows of the book and edition pickers on the card; candidates come ranked, so the first is the best match.
-- A linked book lists its link first instead, and no candidate is called the best match then.
function CardDraft.candidateItem(candidate, index, has_link)
  local pages = candidate.edition_pages and CardDraft.formatPages(candidate.edition_pages)
  local label = candidate.is_linked and _("Linked") or (index == 1 and not has_link and _("best match"))
  return { text = (candidate.title or "Hardcover #" .. candidate.hc_book_id)
    .. (candidate.release_year and " (" .. candidate.release_year .. ")" or "")
    .. (candidate.authors and candidate.authors ~= "" and " – " .. candidate.authors or ""),
    mandatory = label and label .. (pages and " · " .. pages or "") or pages }
end

function CardDraft.editionItem(edition)
  local language = edition.language and edition.language.language
  return { text = (edition.edition_format or edition.filetype or _("Edition")) .. (language and ", " .. language or "")
    .. (edition.release_year and " · " .. edition.release_year or ""),
    mandatory = edition.pages and CardDraft.formatPages(edition.pages) or _("no pages") }
end

-- «KOReader page N of M → edition page n of m» for the furthest page read; nil without both counts.
function CardDraft.pageMapping(last_day, edition_pages)
  if not (last_day and last_day.page and (last_day.total_pages or 0) > 0 and edition_pages) then
    return nil
  end
  local mapped = math.floor(last_day.page / last_day.total_pages * edition_pages + 0.5)
  return T(_("page %1 of %2"), last_day.page, last_day.total_pages) .. " → " .. T(_("page %1 of %2"), mapped,
    edition_pages)
end

-- What Hardcover already has, from the plan's shelf read: «Read, rated 5, no dates»; nil when not on the shelf.
function CardDraft.shelfLine(remote)
  if not (remote and remote.status_id) then
    return nil
  end
  local parts = { CardDraft.STATUS_NAME[remote.status_id] }
  if remote.rating then
    table.insert(parts, T(_("rated %1"), _.number(remote.rating)))
  end
  if not remote.has_dates then
    table.insert(parts, _("no dates"))
  end
  return table.concat(parts, ", ")
end

-- A book already Read on Hardcover without dates gets them from the journal unless the user opts out.
function CardDraft.offersDates(draft)
  local remote = draft.item.remote
  return remote ~= nil and remote.status_id == STATUS.FINISHED and not remote.has_dates
end

function CardDraft.rateable(status)
  return status == STATUS.FINISHED or status == STATUS.DNF
end

-- A title match needs the user's confirmation («Yes, this book» or a pick in the chooser); ISBN, Hardcover id and
-- a manual pick do not.
local function matchOf(candidate, method)
  return { hc_book_id = candidate.hc_book_id, hc_edition_id = candidate.hc_edition_id,
    edition_pages = candidate.edition_pages, method = method,
    confirmed = candidate.confirmed or method ~= "title", title = candidate.title, year = candidate.release_year,
    edition = candidate.edition }
end

-- Links made before the title column show the title of the candidate with the same book id.
local function currentMatch(store, book_id, item)
  local candidates = item.candidates or {}
  local link = store:activeLink(book_id)
  if not link then
    return candidates[1] and matchOf(candidates[1], candidates[1].method or "title")
  end
  local shown = {}
  for _i, candidate in ipairs(candidates) do
    if candidate.hc_book_id == link.hc_book_id then
      shown = candidate
      break
    end
  end
  local match = matchOf(shown, link.method)
  match.hc_book_id, match.hc_edition_id = link.hc_book_id, link.hc_edition_id
  match.title, match.edition = link.title or shown.title, link.edition_label
  match.edition_pages = link.edition_pages or shown.edition_pages
  match.confirmed = link.confirmed == 1 and item.state ~= "needs_confirm"
  return match
end

local function copy(t)
  local result = {}
  for k, v in pairs(t) do
    result[k] = v
  end
  return result
end

-- draft.linked keeps the active link as loaded, so the picker can offer it back after another pick.
function CardDraft.load(store, book)
  local item = store:planItem(book.id) or { book_id = book.id }
  local link = currentMatch(store, book.id, item)
  local volume_of = item.volume_of
  if volume_of == NOT_VOLUME then
    volume_of = false
  end
  return { item = item, status = item.status or item.suggest_status, started_at = item.started_at,
    finished_at = item.finished_at, rating = item.rating, link = link,
    linked = store:activeLink(book.id) and link and copy(link) or nil,
    daily = (item.daily == nil and book.md5 ~= nil) or item.daily == 1, add_dates = true,
    volume_of = volume_of }
end

-- The «Another book» list: the active link first, then the other candidates.
function CardDraft.pickerCandidates(draft)
  local candidates, linked = draft.item.candidates or {}, draft.linked
  if not linked then
    return candidates
  end
  local list = { { hc_book_id = linked.hc_book_id, title = linked.title, release_year = linked.year,
    edition_pages = linked.edition_pages, is_linked = true } }
  for _i, candidate in ipairs(candidates) do
    if candidate.hc_book_id ~= linked.hc_book_id then
      table.insert(list, candidate)
    end
  end
  return list
end

-- Until «Next» there is no link: the book and the edition on the card are kept as the first candidate, so a closed
-- wizard opens with them. A book not matched before is «matched» now: the next sync shows its card, not a new search.
local function keepPick(item, link)
  local pick, candidates = {}, {}
  for _i, candidate in ipairs(item.candidates or {}) do
    if candidate.hc_book_id == link.hc_book_id then
      pick = copy(candidate)
    else
      table.insert(candidates, candidate)
    end
  end
  pick.hc_book_id, pick.hc_edition_id, pick.edition_pages = link.hc_book_id, link.hc_edition_id, link.edition_pages
  pick.title, pick.release_year, pick.edition = link.title, link.year, link.edition
  pick.method, pick.confirmed = link.method, link.confirmed
  table.insert(candidates, 1, pick)
  item.candidates = candidates
  if item.state == "new" or item.state == "unlinked" then
    item.state = "matched"
  end
end

function CardDraft.save(store, draft)
  local item = draft.item
  if draft.link and not draft.linked then
    keepPick(item, draft.link)
  end
  item.status, item.started_at, item.finished_at = draft.status, draft.started_at, draft.finished_at
  item.rating, item.daily = draft.rating, draft.daily
  item.volume_of = draft.volume_of == false and NOT_VOLUME or draft.volume_of
  store:savePlanItem(item)
end

-- What the card still lacks: the yes to an unconfirmed match first, then a status.
function CardDraft.missingStep(draft)
  local link = draft.link
  if link and not link.confirmed then
    return "book"
  elseif draft.status == nil then
    return "status"
  end
end

function CardDraft.canProceed(draft)
  return CardDraft.missingStep(draft) == nil
end

-- Picking the match the card already shows confirms it and keeps its edition.
function CardDraft.setMatch(draft, candidate, method)
  draft.volume_of = nil
  local link = draft.link
  if link and not link.confirmed and not candidate.is_linked and candidate.hc_book_id == link.hc_book_id then
    link.confirmed = true
    return
  end
  draft.link = candidate.is_linked and draft.linked and copy(draft.linked) or matchOf(candidate, method)
end

-- A finish before the start is refused: false, and the draft keeps its dates.
function CardDraft.setDate(draft, field, ts)
  local started_at = field == "started_at" and ts or draft.started_at
  local finished_at = field == "finished_at" and ts or draft.finished_at
  if draft.status == STATUS.FINISHED and started_at and finished_at and finished_at < started_at then
    return false
  end
  draft[field] = ts
  return true
end

-- Keeps a stored value on the 0.5 grid. Zero means no rating.
function CardDraft.setRating(draft, rating)
  if not rating or rating <= 0 then
    draft.rating = nil
    return
  end
  draft.rating = math.min(5, math.max(0.5, math.floor(rating * 2 + 0.5) / 2))
end

function CardDraft.decision(draft)
  local status, link = draft.status, draft.link
  local add_dates
  if CardDraft.offersDates(draft) then
    add_dates = draft.add_dates
  end
  return { status = status, started_at = draft.started_at, daily = draft.daily, add_dates = add_dates,
    finished_at = status == STATUS.FINISHED and draft.finished_at or nil,
    rating = CardDraft.rateable(status) and draft.rating or nil,
    link = link and { hc_book_id = link.hc_book_id, hc_edition_id = link.hc_edition_id,
      edition_pages = link.edition_pages, method = link.method, confirmed = link.confirmed, title = link.title,
      edition_label = link.edition, volume_of = draft.volume_of } }
end

return CardDraft
