-- Msgids are found by pattern in the sources, so a call counts only when written as
--   _("literal")  or  _.plural(n, "singular", "plural"[, more arguments])
-- with a double-quoted literal and no `"` inside it; concatenated, [[long]] or variable msgids are not seen.
local MODULE = "hardcoveroffline/lib/l10n"
local SOURCES = "find hardcoveroffline main.lua _meta.lua -name '*.lua' -not -path 'hardcoveroffline/l10n/*'"

local function withLanguage(language)
  _G.G_reader_settings = { readSetting = function() return language end }
  package.loaded[MODULE] = nil
  return require(MODULE)
end

-- Source text keeps escapes like \n; the ru.lua keys are already unescaped.
local function unescape(literal)
  return load('return "' .. literal .. '"')()
end

local function usedMsgids()
  local used, plurals = {}, {}
  for path in io.popen(SOURCES):lines() do
    local file = assert(io.open(path))
    local source = file:read("*a")
    file:close()
    for msgid in source:gmatch('%f[%w_]_%(%s*"([^"]*)"%s*%)') do
      used[unescape(msgid)] = path
    end
    for msgid in source:gmatch('_%.plural%(.-,%s*"([^"]*)",%s*"[^"]*"%s*[,)]') do
      used[unescape(msgid)], plurals[unescape(msgid)] = path, true
    end
  end
  return used, plurals
end

describe("l10n", function()
  after_each(function()
    _G.G_reader_settings = nil
    package.loaded[MODULE] = nil
  end)

  it("retries a translation that failed to load instead of staying English", function()
    local _ = withLanguage("ru")
    local real = package.loaded["hardcoveroffline/l10n/ru"]
    package.loaded["hardcoveroffline/l10n/ru"] = nil
    package.preload["hardcoveroffline/l10n/ru"] = function() error("storage not mounted") end
    assert.are.equal("Wizard", _("Wizard"))
    package.preload["hardcoveroffline/l10n/ru"] = nil
    package.loaded["hardcoveroffline/l10n/ru"] = real
    assert.are.equal("Мастер", _("Wizard"))
  end)

  describe("ru.lua", function()
    local ru = dofile("hardcoveroffline/l10n/ru.lua")
    local used, plurals = usedMsgids()

    it("finds the msgids in the sources", function()
      assert.truthy(next(used))
    end)

    it("translates every msgid of the code", function()
      for msgid, path in pairs(used) do
        assert(ru[msgid], path .. ": no translation for " .. msgid)
        assert.are.equal(plurals[msgid] and "table" or "string", type(ru[msgid]), msgid)
      end
    end)

    it("has no keys the code does not use", function()
      for msgid in pairs(ru) do
        assert(used[msgid], "unused key: " .. msgid)
      end
    end)

    it("gives every plural all three forms", function()
      for msgid in pairs(plurals) do
        for _, form in ipairs({ "one", "few", "many" }) do
          assert(ru[msgid][form], msgid .. ": no " .. form)
        end
      end
    end)
  end)

  describe("Russian plural", function()
    it("picks one, few and many", function()
      local _ = withLanguage("ru_RU")
      local expected = { [0] = "0 дней", [1] = "1 день", [2] = "2 дня", [5] = "5 дней", [11] = "11 дней",
        [21] = "21 день", [22] = "22 дня", [25] = "25 дней", [111] = "111 дней" }
      for n, text in pairs(expected) do
        assert.are.equal(text, _.plural(n, "%1 day", "%1 days"))
      end
    end)

    it("translates a plain string", function()
      local _ = withLanguage("ru")
      assert.are.equal("Синхронизировать", _("Sync now"))
    end)
  end)

  describe("dates and numbers", function()
    local year = os.date("*t").year
    local this_year = os.time { year = year, month = 11, day = 3, hour = 12 }

    it("formats English dates, with the year only outside the current one", function()
      local _ = withLanguage("en")
      assert.are.equal("Nov 3", _.date(this_year))
      assert.are.equal("Nov 3, 2025", _.date("2025-11-03"))
      assert.are.equal("Jan 15, 2024", _.date("2024-01-15T10:00:00Z"))
      assert.are.equal("–", _.date(nil))
    end)

    it("formats Russian dates", function()
      local _ = withLanguage("ru_RU")
      assert.are.equal("03.11", _.date(this_year))
      assert.are.equal("03.11.2025", _.date("2025-11-03"))
    end)

    it("uses the decimal separator of the language", function()
      assert.are.equal("4.5", withLanguage("en").number(4.5))
      assert.are.equal("5", withLanguage("en").number(5))
      local _ = withLanguage("ru")
      assert.are.equal("4,5", _.number(4.5))
      assert.are.equal("5", _.number(5.0))
      assert.are.equal("–", _.number(nil))
    end)
  end)

  describe("unknown language", function()
    it("shows English", function()
      local _ = withLanguage("xx")
      assert.are.equal("Sync now", _("Sync now"))
      assert.are.equal("1 day", _.plural(1, "%1 day", "%1 days"))
      assert.are.equal("21 days", _.plural(21, "%1 day", "%1 days"))
    end)

    it("shows English without a language setting", function()
      local _ = withLanguage(nil)
      assert.are.equal("Sync now", _("Sync now"))
    end)
  end)
end)
