local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")
local CardDraft = require("hardcoveroffline/lib/ui/card_draft")

local STATUS = HARDCOVER.STATUS

local function fakeStore(item, link)
  return {
    saved = nil,
    planItem = function() return item end,
    activeLink = function() return link end,
    savePlanItem = function(self, saved) self.saved = saved end,
  }
end

local TITLE_MATCH = { hc_book_id = 7, title = "Имя ветра", method = "title" }
local ISBN_MATCH = { hc_book_id = 8, hc_edition_id = 80, edition_pages = 704, title = "Страхи мудреца", method = "isbn" }

local function load(item, link)
  return CardDraft.load(fakeStore(item, link), { id = 1, md5 = "abc" })
end

describe("CardDraft", function()
  describe("Дальше", function()
    it("is disabled without a status", function()
      local draft = load({ book_id = 1, candidates = { ISBN_MATCH } })

      assert.is_false(CardDraft.canProceed(draft))
    end)

    it("is disabled while a title match is unconfirmed", function()
      local draft = load({ book_id = 1, suggest_status = STATUS.FINISHED, candidates = { TITLE_MATCH } })

      assert.is_false(CardDraft.canProceed(draft))
      draft.link.confirmed = true
      assert.is_true(CardDraft.canProceed(draft))
    end)

    it("is enabled for an ISBN match with a suggested status", function()
      local draft = load({ book_id = 1, suggest_status = STATUS.FINISHED, candidates = { ISBN_MATCH } })

      assert.is_true(CardDraft.canProceed(draft))
    end)

    it("is disabled for a confirmed link flagged as a duplicate", function()
      local draft = load({ book_id = 1, state = "needs_confirm", status = STATUS.READING, candidates = { ISBN_MATCH } },
        { hc_book_id = 8, method = "legacy", confirmed = 1 })

      assert.is_false(CardDraft.canProceed(draft))
      assert.are.equal("Страхи мудреца", draft.link.title)
    end)
  end)

  it("resets confirmation when the match switches to a title candidate", function()
    local draft = load({ book_id = 1, status = STATUS.FINISHED, candidates = { TITLE_MATCH } })
    draft.link.confirmed = true

    CardDraft.setMatch(draft, { hc_book_id = 9, title = "Другая" }, "title")

    assert.is_false(draft.link.confirmed)
    assert.are.equal(9, draft.link.hc_book_id)
    assert.is_false(CardDraft.canProceed(draft))
  end)

  it("keeps a manual pick confirmed", function()
    local draft = load({ book_id = 1, status = STATUS.FINISHED, candidates = { TITLE_MATCH } })

    CardDraft.setMatch(draft, { hc_book_id = 9 }, "manual")

    assert.is_true(CardDraft.canProceed(draft))
  end)

  it("keeps a picked book and edition for the next opening, ahead of the other candidates", function()
    local item = { book_id = 1, status = STATUS.READING, candidates = { TITLE_MATCH, ISBN_MATCH } }
    local store = fakeStore(item)
    local draft = CardDraft.load(store, { id = 1, md5 = "abc" })
    CardDraft.setMatch(draft, { hc_book_id = 9, title = "Другая" }, "manual")
    draft.link.hc_edition_id, draft.link.edition_pages = 90, 320

    CardDraft.save(store, draft)

    local again = load(store.saved)
    assert.is_true(CardDraft.canProceed(again))
    assert.are.same({ 9, 90, 320, "manual" },
      { again.link.hc_book_id, again.link.hc_edition_id, again.link.edition_pages, again.link.method })
    assert.are.equal(3, #store.saved.candidates)
  end)

  it("keeps an edition picked before the match is confirmed, still unconfirmed", function()
    local store = fakeStore({ book_id = 1, status = STATUS.READING, candidates = { TITLE_MATCH } })
    local draft = CardDraft.load(store, { id = 1, md5 = "abc" })
    draft.link.hc_edition_id, draft.link.edition_pages = 70, 320

    CardDraft.save(store, draft)

    local again = load(store.saved)
    assert.are.equal(70, again.link.hc_edition_id)
    assert.is_false(CardDraft.canProceed(again))
  end)

  it("a pick for a book Hardcover had no match for puts it back among the cards", function()
    local store = fakeStore({ book_id = 1, state = "unlinked", candidates = {} })
    local draft = CardDraft.load(store, { id = 1, md5 = "abc" })
    CardDraft.setMatch(draft, { hc_book_id = 9, title = "Другая" }, "manual")

    CardDraft.save(store, draft)

    assert.are.equal("matched", store.saved.state)
  end)

  describe("rating", function()
    local function rated(value)
      local draft = load({ book_id = 1 })
      CardDraft.setRating(draft, value)
      return draft.rating
    end

    it("keeps values on the 0.5 grid between 0.5 and 5", function()
      assert.are.equal(4.5, rated(4.5))
      assert.are.equal(4.5, rated(4.3))
      assert.are.equal(0.5, rated(0.2))
      assert.are.equal(5, rated(7))
    end)

    it("treats zero and nil as no rating", function()
      assert.is_nil(rated(0))
      assert.is_nil(rated(nil))
    end)
  end)

  describe("decision", function()
    local function decided(status)
      local draft = load({ book_id = 1, status = status, started_at = 100, finished_at = 200, rating = 4,
        candidates = { ISBN_MATCH } })
      return CardDraft.decision(draft)
    end

    it("sends the finish date only for Read", function()
      assert.are.equal(200, decided(STATUS.FINISHED).finished_at)
      assert.is_nil(decided(STATUS.READING).finished_at)
      assert.is_nil(decided(STATUS.DNF).finished_at)
    end)

    it("sends the rating only for Read and DNF", function()
      assert.are.equal(4, decided(STATUS.DNF).rating)
      assert.is_nil(decided(STATUS.READING).rating)
    end)

    it("adds reading dates only for a book Read on Hardcover without them", function()
      local draft = load({ book_id = 1, status = STATUS.FINISHED, candidates = { ISBN_MATCH },
        remote = { status_id = STATUS.FINISHED, has_dates = false } })
      assert.is_true(CardDraft.decision(draft).add_dates)
      draft.add_dates = false
      assert.is_false(CardDraft.decision(draft).add_dates)
      draft.item.remote.has_dates = true
      assert.is_nil(CardDraft.decision(draft).add_dates)
      assert.is_nil(decided(STATUS.FINISHED).add_dates)
    end)

    it("carries the link of the match", function()
      local link = decided(STATUS.FINISHED).link

      assert.are.same({ hc_book_id = 8, hc_edition_id = 80, edition_pages = 704, method = "isbn", confirmed = true,
        title = "Страхи мудреца" }, link)
    end)
  end)

  describe("card lines", function()
    it("tells what is already on the shelf", function()
      assert.are.equal("Read, rated 5, no dates",
        CardDraft.shelfLine({ status_id = STATUS.FINISHED, rating = 5, has_dates = false }))
      assert.are.equal("Reading", CardDraft.shelfLine({ status_id = STATUS.READING, has_dates = true }))
      assert.is_nil(CardDraft.shelfLine(nil))
    end)

    it("maps the furthest KOReader page onto the edition", function()
      assert.are.equal("page 1000 of 1520 → page 463 of 704",
        CardDraft.pageMapping({ page = 1000, total_pages = 1520 }, 704))
      assert.is_nil(CardDraft.pageMapping({ page = 10, total_pages = 100 }, nil))
      assert.is_nil(CardDraft.pageMapping(nil, 704))
    end)

    it("marks the first candidate as the best match", function()
      assert.are.equal("best match · 704 pages", CardDraft.candidateItem(ISBN_MATCH, 1).mandatory)
      assert.are.equal("704 pages", CardDraft.candidateItem(ISBN_MATCH, 2).mandatory)
      assert.are.equal("best match", CardDraft.candidateItem(TITLE_MATCH, 1).mandatory)
    end)

    it("lists the active link first as Linked, with no best match", function()
      local draft = load({ book_id = 1, candidates = { TITLE_MATCH, ISBN_MATCH } },
        { hc_book_id = 8, hc_edition_id = 80, method = "legacy", confirmed = 1 })

      local list = CardDraft.pickerCandidates(draft)

      assert.are.equal(2, #list)
      assert.are.equal(8, list[1].hc_book_id)
      assert.are.equal("Linked · 704 pages", CardDraft.candidateItem(list[1], 1, true).mandatory)
      assert.is_nil(CardDraft.candidateItem(list[2], 2, true).mandatory)
      assert.are.equal(7, list[2].hc_book_id)
    end)

    it("restores the link when the Linked row is picked back", function()
      local draft = load({ book_id = 1, candidates = { TITLE_MATCH, ISBN_MATCH } },
        { hc_book_id = 8, hc_edition_id = 80, method = "legacy", confirmed = 1 })
      CardDraft.setMatch(draft, TITLE_MATCH, "manual")

      CardDraft.setMatch(draft, CardDraft.pickerCandidates(draft)[1], "manual")

      assert.are.equal(8, draft.link.hc_book_id)
      assert.are.equal(80, draft.link.hc_edition_id)
      assert.are.equal("legacy", draft.link.method)
    end)

    it("confirms the shown title match when it is picked, keeping method and edition", function()
      local draft = load({ book_id = 1, suggest_status = STATUS.FINISHED,
        candidates = { { hc_book_id = 7, hc_edition_id = 70, title = "Имя ветра", method = "title" } } })

      CardDraft.setMatch(draft, { hc_book_id = 7, hc_edition_id = 71 }, "manual")

      assert.is_true(draft.link.confirmed)
      assert.are.equal("title", draft.link.method)
      assert.are.equal(70, draft.link.hc_edition_id)
    end)

    it("names the chooser «Next» opens: the book first, then the status", function()
      local draft = load({ book_id = 1, candidates = { TITLE_MATCH } })

      assert.are.equal("book", CardDraft.missingStep(draft))
      draft.link.confirmed = true
      assert.are.equal("status", CardDraft.missingStep(draft))
      draft.status = STATUS.READING
      assert.is_nil(CardDraft.missingStep(draft))
    end)

    it("sends volume_of with the link and drops it on another pick", function()
      local draft = load({ book_id = 1, suggest_status = STATUS.FINISHED, candidates = { ISBN_MATCH } })
      draft.volume_of = 2

      assert.are.equal(2, CardDraft.decision(draft).link.volume_of)
      CardDraft.setMatch(draft, TITLE_MATCH, "manual")
      assert.is_nil(CardDraft.decision(draft).link.volume_of)
    end)

    it("keeps the candidate list as is for an unlinked book", function()
      local draft = load({ book_id = 1, candidates = { TITLE_MATCH, ISBN_MATCH } })

      assert.are.equal(TITLE_MATCH, CardDraft.pickerCandidates(draft)[1])
    end)
  end)

  it("saves the draft into the plan item with daily as a boolean", function()
    local store = fakeStore({ book_id = 1, daily = 1 })
    local draft = CardDraft.load(store, { id = 1 })
    draft.status = STATUS.READING

    CardDraft.save(store, draft)

    assert.are.equal(STATUS.READING, store.saved.status)
    assert.is_true(store.saved.daily)
  end)
  describe("volumes dialog answer", function()
    it("is kept by save and load: a book, or «No» as false", function()
      local store = fakeStore({ book_id = 1, status = STATUS.READING, candidates = { ISBN_MATCH } })
      local draft = CardDraft.load(store, { id = 1 })
      draft.volume_of = false
      CardDraft.save(store, draft)
      assert.are.equal(false, CardDraft.load(fakeStore(store.saved), { id = 1 }).volume_of)
      assert.are.equal(false, CardDraft.decision(CardDraft.load(fakeStore(store.saved), { id = 1 })).link.volume_of)
      draft.volume_of = 2
      CardDraft.save(store, draft)
      assert.are.equal(2, CardDraft.load(fakeStore(store.saved), { id = 1 }).volume_of)
    end)
  end)

  describe("setDate", function()
    local START, FINISH = os.time { year = 2020, month = 3, day = 10, hour = 12 },
      os.time { year = 2020, month = 3, day = 20, hour = 12 }

    it("refuses a finish before the start and keeps the dates", function()
      local draft = { status = STATUS.FINISHED, started_at = START, finished_at = FINISH }
      assert.is_false(CardDraft.setDate(draft, "finished_at", START - 86400))
      assert.is_false(CardDraft.setDate(draft, "started_at", FINISH + 86400))
      assert.are.same({ START, FINISH }, { draft.started_at, draft.finished_at })
    end)

    it("takes a valid date, and any start for a book that is not Read", function()
      local draft = { status = STATUS.FINISHED, started_at = START, finished_at = FINISH }
      assert.is_true(CardDraft.setDate(draft, "finished_at", FINISH + 86400))
      draft.status = STATUS.READING
      assert.is_true(CardDraft.setDate(draft, "started_at", FINISH + 5 * 86400))
    end)
  end)
end)
