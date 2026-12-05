local _ = require("hardcoveroffline/lib/l10n")
local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")

local STATUS = HARDCOVER.STATUS

-- What the user chose on a book card so far: read from plan_item and the active link, written back on every tap.
local CardDraft = {
  STATUSES = { { STATUS.TO_READ, _("To read") }, { STATUS.READING, _("Reading") }, { STATUS.FINISHED, _("Read") },
    { STATUS.DNF, _("Abandoned") } },
  STATUS_NAME = {},
}
for _i, s in ipairs(CardDraft.STATUSES) do
  CardDraft.STATUS_NAME[s[1]] = s[2]
end

function CardDraft.formatDate(ts)
  if not ts then
    return "–"
  end
  return os.date(os.date("%Y", ts) == os.date("%Y") and "%d.%m" or "%d.%m.%Y", ts)
end

function CardDraft.formatRating(rating)
  return rating and (tostring(rating):gsub("%.0$", ""):gsub("%.", ",")) or "–"
end

function CardDraft.formatPages(pages)
  return _.plural(pages, "%1 page", "%1 pages")
end

-- Rows of the book and edition pickers on the card.
function CardDraft.candidateItem(candidate)
  return { text = candidate.title .. (candidate.release_year and " (" .. candidate.release_year .. ")" or "")
    .. (candidate.authors and candidate.authors ~= "" and " – " .. candidate.authors or ""),
    mandatory = candidate.edition_pages and CardDraft.formatPages(candidate.edition_pages) }
end

function CardDraft.editionItem(edition)
  local language = edition.language and edition.language.language
  return { text = (edition.edition_format or edition.filetype or _("Edition")) .. (language and ", " .. language or "")
    .. (edition.release_year and " · " .. edition.release_year or ""),
    mandatory = edition.pages and CardDraft.formatPages(edition.pages) or _("no pages") }
end

function CardDraft.rateable(status)
  return status == STATUS.FINISHED or status == STATUS.DNF
end

-- A title match needs the user's «This is it»; ISBN, Hardcover id and a manual pick do not.
local function matchOf(candidate, method)
  return { hc_book_id = candidate.hc_book_id, hc_edition_id = candidate.hc_edition_id,
    edition_pages = candidate.edition_pages, method = method, confirmed = method ~= "title",
    title = candidate.title, year = candidate.release_year }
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

function CardDraft.load(store, book)
  local item = store:planItem(book.id) or { book_id = book.id }
  return { item = item, status = item.status or item.suggest_status, started_at = item.started_at,
    finished_at = item.finished_at, rating = item.rating, link = currentMatch(store, book.id, item),
    daily = (item.daily == nil and book.md5 ~= nil) or item.daily == 1 }
end

function CardDraft.save(store, draft)
  local item = draft.item
  item.status, item.started_at, item.finished_at = draft.status, draft.started_at, draft.finished_at
  item.rating, item.daily = draft.rating, draft.daily
  store:savePlanItem(item)
end

function CardDraft.canProceed(draft)
  local link = draft.link
  return draft.status ~= nil and not (link and not link.confirmed)
end

function CardDraft.setMatch(draft, candidate, method)
  draft.link = matchOf(candidate, method)
end

-- SpinWidget limits the value already; this keeps a stored value on the 0.5 grid. Zero means no rating.
function CardDraft.setRating(draft, rating)
  if not rating or rating <= 0 then
    draft.rating = nil
    return
  end
  draft.rating = math.min(5, math.max(0.5, math.floor(rating * 2 + 0.5) / 2))
end

function CardDraft.decision(draft)
  local status, link = draft.status, draft.link
  return { status = status, started_at = draft.started_at, daily = draft.daily,
    finished_at = status == STATUS.FINISHED and draft.finished_at or nil,
    rating = CardDraft.rateable(status) and draft.rating or nil,
    link = link and { hc_book_id = link.hc_book_id, hc_edition_id = link.hc_edition_id,
      edition_pages = link.edition_pages, method = link.method, confirmed = link.confirmed, title = link.title,
      edition_label = link.edition } }
end

return CardDraft
