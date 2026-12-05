-- End-to-end: real store (SQLite via ljsqlite3) + sources + planner + matcher + engine against a fake Hardcover.
local Env = require("spec/e2e/support/env")
local App = require("spec/e2e/support/app")
local Fake = require("spec/e2e/support/fake_hardcover")
local Fixtures = require("spec/e2e/support/fixtures")

local STATUS = require("hardcoveroffline/lib/constants/hardcover").STATUS

local confirmAll, library, totalDays = Fixtures.confirmAll, Fixtures.library, Fixtures.totalDays

local assertBookOnServer = Fixtures.assertBookOnServer

describe("e2e sync", function()
  before_each(function()
    Env.reset()
  end)

  describe("1. 60 reading days on 4 books, one sync", function()
    it("sends one dated progress event per reading day with correct dates, pages and read dates", function()
      local books = library()
      App.device(books)
      local api = Fake:new(Fixtures.catalog(books))

      local wizard = App.wizard(api, confirmAll)
      expect.eq(#wizard.shown, 4, "every book is shown in the wizard")
      local result, plan = App.sync(api)

      expect.ok(result and not result.interrupted, "run finished")
      expect.eq(result.failed, 0, "no failed actions")
      expect.eq(#App.actions("pending"), 0, "nothing left pending")
      expect.eq(#App.actions("sending"), 0, "nothing left sending")
      expect.eq(#App.actions("sent", "day"), totalDays(books), "every day sent")
      for i, book in ipairs(books) do
        assertBookOnServer(api, book, 400, i == 1 or i == 3)
      end
      expect.eq(api:userBookByBook(101).status_id, STATUS.FINISHED, "book 1 Read")
      expect.eq(api:userBookByBook(102).status_id, STATUS.READING, "book 2 Reading")
      expect.eq(#api:callsOf("insertUserBook"), 4, "one shelf insert per book")
      expect.eq(#api:callsOf("insertRead"), 0, "reads come from insert_user_book")
      note(string.format("scenario 1: 60-day span, %d reading days, %d requests, %d planned actions, ~%d s of limiter time",
        totalDays(books), #api.calls, plan.actions, Env.clock.now))
    end)

    it("sends finished_at only with the last day", function()
      local books = { Fixtures.book(1) }
      App.device(books)
      local api = Fake:new(Fixtures.catalog(books))
      App.wizard(api, confirmAll)
      App.sync(api)

      local days = App.writes(api, function(call) return call.method == "updateRead" and call.args[2].progress_pages end)
      expect.eq(#days, #books[1].expected.days, "one updateRead per day")
      for i, call in ipairs(days) do
        local dates = call.args[2]
        if i < #days then
          expect.eq(dates.finished_at, nil, "day " .. i .. " carries no finished_at")
        else
          expect.eq(dates.finished_at, books[1].expected.days[#days].date, "last day carries finished_at")
        end
        expect.eq(dates.started_at, books[1].expected.days[1].date, "every day carries the real started_at")
      end
    end)

    it("a second sync without new reading sends nothing", function()
      local books = library()
      App.device(books)
      local api = Fake:new(Fixtures.catalog(books))
      App.wizard(api, confirmAll)
      App.sync(api)
      local before = #App.writes(api)

      App.wizard(api, confirmAll)
      local result, plan = App.sync(api)
      expect.eq(plan.actions, 0, "nothing planned")
      expect.eq(#App.writes(api) - before, 0, "no write calls")
      expect.eq(result.sent, 0, "nothing sent")
    end)
  end)
end)
