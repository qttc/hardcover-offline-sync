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
local function load()
  local setting = G_reader_settings and G_reader_settings:readSetting("language")
  language = (setting and setting:match("^%a+") or "en"):lower()
  local ok, loaded = pcall(require, "hardcoveroffline/l10n/" .. language)
  messages = ok and type(loaded) == "table" and loaded or {}
end

local L10n = setmetatable({}, {
  __call = function(_, msgid)
    if not messages then
      load()
    end
    return messages[msgid] or msgid
  end,
})

-- "%1" in the chosen form becomes n. A translation gives a plural as { one = ..., few = ..., many = ... }.
function L10n.plural(n, singular, plural)
  if not messages then
    load()
  end
  local forms, rule = messages[singular], PLURAL_RULES[language]
  local form = type(forms) == "table" and rule and forms[rule(n)]
  return T(form or (n == 1 and singular or plural), n)
end

return L10n
