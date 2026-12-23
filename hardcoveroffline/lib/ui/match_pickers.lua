local ConfirmBox = require("ui/widget/confirmbox")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local T = require("ffi/util").template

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
      UIManager:close(menu, "full")
      on_pick(value)
    end
  end
  return items
end

local function answerVolumes(card, volume_of, done)
  card.draft.volume_of = volume_of
  CardDraft.save(card.store, card.draft)
  done()
end

-- Another local book already on this Hardcover book is either a volume of the same book or a wrong match:
-- only the user can tell. «Yes» joins its volume group, «No» stays on the card, where another book can be picked.
-- The match is saved with the answer: a card opened with a saved match does not ask again.
local function askVolumes(card, done)
  local others = {}
  for _i, other in ipairs(card.store:booksLinkedTo(card.draft.link.hc_book_id)) do
    if other.book_id ~= card.book.id then
      table.insert(others, other)
    end
  end
  if #others == 0 then
    CardDraft.save(card.store, card.draft)
    return done()
  end
  UIManager:show(ConfirmBox:new {
    text = _("These are volumes of one book?") .. "\n\n"
      .. T(_("%1 is also linked to this Hardcover book. Volumes go out as one read."), others[1].title or ""),
    ok_text = _("Yes"), cancel_text = _("No"),
    ok_callback = function() answerVolumes(card, others[1].book_id, done) end,
    cancel_callback = function() answerVolumes(card, false, function() card:rebuild() end) end,
  })
end

-- «Yes, this book» on a match by title: straight on, or to the status when the card still lacks it.
function MatchPickers.confirm(card)
  card.draft.link.confirmed = true
  askVolumes(card, function()
    if not CardDraft.canProceed(card.draft) then
      card:rebuild()
    end
    card:next()
  end)
end

function MatchPickers.pickBook(card)
  local function pick(candidate)
    CardDraft.setMatch(card.draft, candidate, "manual")
    askVolumes(card, function() card:rebuild() end)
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
      list.item_table[1].callback() -- nothing found: open the search field right away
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
      CardDraft.save(card.store, card.draft)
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
