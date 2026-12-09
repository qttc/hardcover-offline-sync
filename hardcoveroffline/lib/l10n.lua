-- Plugin strings: the English text is the msgid, hardcoveroffline/l10n/<language>.lua holds the translation.
-- KOReader's gettext catalog does not know these strings, so the plugin translates them itself.
local T = require("ffi/util").template

-- A language without a rule here gets the English split: one for 1, plural for the rest.
local PLURAL_RULES = {
  ru = function(n)
    local mod10, mod100 = n % 10, n % 100
    if mod10 == 1 and mod100 ~= 11 then
      return "one"
    elseif mod10 >= 2 and mod10 <= 4 and (mod100 < 12 or mod100 > 14) then
      return "few"
    end
    return "many"
  end,
}

local language, messages

-- KOReader stores "ru" or "ru_RU"; an unset language or one without a table shows English.
-- A failed load is not remembered: with the storage briefly unavailable (USB mode) the next string retries,
-- instead of the whole session falling back to English.
local function load()
  local setting = G_reader_settings and G_reader_settings:readSetting("language")
  language = (setting and setting:match("^%a+") or "en"):lower()
  if language == "en" then
    messages = {}
    return
  end
  local ok, loaded = pcall(require, "hardcoveroffline/l10n/" .. language)
  if ok and type(loaded) == "table" then
    messages = loaded
  else
    package.loaded["hardcoveroffline/l10n/" .. language] = nil
  end
end

local function ensureLoaded()
  if not messages then
    load()
  end
  return messages or {}
end

local L10n = setmetatable({}, {
  __call = function(_, msgid)
    return ensureLoaded()[msgid] or msgid
  end,
})

-- "%1" in the chosen form becomes n, "%2" and on the extra arguments. A translation gives a plural as
-- { one = ..., few = ..., many = ... }.
function L10n.plural(n, singular, plural, ...)
  local forms, rule = ensureLoaded()[singular], PLURAL_RULES[language]
  local form = type(forms) == "table" and rule and forms[rule(n)]
  return T(form or (n == 1 and singular or plural), n, ...)
end

-- Dates and decimals follow the UI language; os.date("%b") would follow the C locale instead.
local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
local DECIMAL_COMMA = { ru = true }
local DATE_FORMATS = {
  ru = function(t, this_year)
    return this_year and ("%02d.%02d"):format(t.day, t.month) or ("%02d.%02d.%d"):format(t.day, t.month, t.year)
  end,
}

local function englishDate(t, this_year)
  return MONTHS[t.month] .. " " .. t.day .. (this_year and "" or ", " .. t.year)
end

-- A unix time or an ISO date ("2025-11-03", Hardcover's format); the current year is left out. nil gives "–".
function L10n.date(value)
  ensureLoaded()
  if type(value) == "string" then
    local year, month, day = value:match("^(%d+)-(%d+)-(%d+)")
    value = year and os.time { year = tonumber(year), month = tonumber(month), day = tonumber(day), hour = 12 }
  end
  if not value then
    return "–"
  end
  local t = os.date("*t", value)
  return (DATE_FORMATS[language] or englishDate)(t, t.year == os.date("*t").year)
end

-- 4.5 → "4.5" or "4,5"; whole numbers without ".0". nil gives "–".
function L10n.number(x)
  ensureLoaded()
  if not x then
    return "–"
  end
  local text = (x % 1 == 0 and ("%d"):format(x) or tostring(x))
  return DECIMAL_COMMA[language] and (text:gsub("%.", ",")) or text
end

return L10n
