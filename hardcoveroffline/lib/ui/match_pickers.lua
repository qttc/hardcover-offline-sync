local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")

local _ = require("hardcoveroffline/lib/l10n")
local CardDraft = require("hardcoveroffline/lib/ui/card_draft")
local Page = require("hardcoveroffline/lib/ui/page")

-- The book and edition pickers of a book card; their lists come from Hardcover, so they load inside Trapper.
local MatchPickers = {}

-- A picked value closes the picker and goes to on_pick.
local function toItems(list, toItem, on_pick)
  local items = {}
  for i, value in ipairs(list or {}) do
    items[i] = toItem(value, i)
    items[i].callback = function(menu)
      UIManager:close(menu)
      on_pick(value)
    end
  end
  return items
end

function MatchPickers.pickBook(card)
  local function pick(candidate)
    CardDraft.setMatch(card.draft, candidate, "manual")
    card:rebuild()
  end
  local has_link = card.draft.linked ~= nil
  local function toItem(candidate, index)
    return CardDraft.candidateItem(candidate, index, has_link)
  end
  local function search(query)
    return toItems(card.matcher:search(card.book.id, query), CardDraft.candidateItem, pick)
  end
  local function show(items)
    local list = Page.list { title = _("Pick a book"), subtitle = card.book.title, query = card.book.title,
      items = items, on_search = search }
    UIManager:show(list)
    if #items == 0 then
      list:onLeftButtonTap() -- nothing found: open the search field instead of an empty list
    end
  end
  local candidates = CardDraft.pickerCandidates(card.draft)
  if #candidates > 0 then
    return show(toItems(candidates, toItem, pick))
  end
  -- No candidates from the wizard's match (none found, or that request was cut): search by title now.
  Trapper:wrap(function()
    show(search(card.book.title))
  end)
end

function MatchPickers.pickEdition(card)
  local link = card.draft.link
  Trapper:wrap(function()
    local items = toItems(card.matcher:editions(link.hc_book_id), CardDraft.editionItem, function(edition)
      link.hc_edition_id, link.edition_pages = edition.edition_id, edition.pages
      link.edition = edition.edition_format or edition.filetype
      card:rebuild()
    end)
    local mapping = CardDraft.pageMapping(card.stats and card.stats.last, link.edition_pages)
    if mapping then
      table.insert(items, 1, { text = _("Page mapping"), mandatory = mapping, dim = true, callback = function() end })
    end
    UIManager:show(Page.list { title = _("Edition"), subtitle = card.book.title, items = items })
  end)
end

return MatchPickers
