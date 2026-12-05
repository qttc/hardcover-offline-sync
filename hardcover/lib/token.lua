local SETTING = require("hardcover/lib/constants/settings")

local KEY = "token"
local LEGACY_CHECKED = "token_legacy_checked"
local FILE_NAME = "hardcover_token.txt"

-- Sign-in without OAuth. Sources in order: the token saved in the plugin settings (settings dir, survives updates),
-- hardcover_token.txt dropped over USB (picked up once and deleted), the legacy hardcover_config.lua (moved once).
local Token = {}

function Token.clean(raw)
  if type(raw) ~= "string" then
    return nil
  end
  local token = raw:gsub("^%s+", ""):gsub("%s+$", ""):gsub("^[Bb]earer%s+", "")
  return token ~= "" and token or nil
end

function Token.pickupPaths()
  local DataStorage = require("datastorage")
  return { DataStorage:getSettingsDir() .. "/" .. FILE_NAME, DataStorage:getDataDir() .. "/" .. FILE_NAME }
end

local function readFile(path)
  local file = io.open(path, "r")
  if not file then
    return nil
  end
  local text = file:read("*a")
  file:close()
  return text
end

local function legacyToken()
  local ok, config = pcall(require, "hardcover_config")
  local token = ok and type(config) == "table" and Token.clean(config.token)
  return token ~= "your token here" and token or nil
end

function Token:pickup()
  for _, path in ipairs(self.pickupPaths()) do
    local token = Token.clean(readFile(path))
    if token then
      os.remove(path)
      return token
    end
  end
  if not self.settings:readSetting(LEGACY_CHECKED) then
    self.settings:updateSetting(LEGACY_CHECKED, true)
    return legacyToken()
  end
end

function Token:get()
  local token = self.settings:readSetting(KEY)
  if token then
    return token
  end
  token = self:pickup()
  if token then
    self:save(token)
  end
  return token
end

-- Only what is already saved: no file pickup, cheap enough for a menu label.
function Token:saved()
  return self.settings:readSetting(KEY)
end

function Token:save(token)
  self.settings:updateSetting(KEY, Token.clean(token))
end

-- The local journal stays: only the account goes.
function Token:forget()
  for _, key in ipairs({ KEY, SETTING.USER_ID, SETTING.USERNAME }) do
    self.settings:updateSetting(key, nil)
  end
end

return Token
