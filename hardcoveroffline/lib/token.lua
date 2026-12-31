local Log = require("hardcoveroffline/lib/debug_log")
local SETTING = require("hardcoveroffline/lib/constants/settings")

local KEY = "token"
local OAUTH = "oauth"
local LEGACY_CHECKED = "token_legacy_checked"
local FILE_NAME = "hardcover_token.txt"
local DAY = 24 * 3600
-- Hardcover: a refresh token lives 6 months; the warning starts a month before.
local REFRESH_LIFETIME, EXPIRY_WARNING = 182 * DAY, 150 * DAY

-- OAuth tokens { access, refresh, expires_at } come first. The fallback personal token, in order: saved in the plugin
-- settings (settings dir, survives updates), hardcover_token.txt dropped over USB (picked up once and deleted),
-- the legacy hardcover_config.lua (moved once).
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

-- The access token as stored, without a network call: enough to tell whether the user is signed in.
function Token:get()
  local oauth = self.settings:readSetting(OAUTH)
  if oauth then
    return oauth.access
  end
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
  return self.settings:readSetting(OAUTH) or self.settings:readSetting(KEY)
end

function Token:save(token)
  self.settings:updateSetting(KEY, Token.clean(token))
end

-- Hardcover rotates the refresh token on every use and revokes the whole chain when an old one comes back,
-- so access and refresh are written together, in one flush.
function Token:saveOAuth(tokens)
  self.settings:updateSetting(OAUTH, tokens)
end

-- When the OAuth sign-in dies without a sync, once that is less than a month away; nil otherwise and for a
-- personal token or tokens saved before the issue date was kept.
function Token:signInExpiry(now)
  local oauth = self.settings:readSetting(OAUTH)
  local issued = oauth and oauth.refresh_issued_at
  if issued and (now or os.time()) - issued >= EXPIRY_WARNING then
    return issued + REFRESH_LIFETIME
  end
end

-- Asks for a new pair and saves it. A second refresh with the same token would revoke the chain: while one is
-- out, another request gets nil and "busy" and waits for the next run.
local function refresh(self, oauth)
  if self.refreshing then
    return nil, "busy"
  end
  self.refreshing = true
  local tokens, err = require("hardcoveroffline/lib/oauth").refresh(oauth.refresh)
  self.refreshing = nil
  if tokens then
    self:saveOAuth(tokens)
  end
  return tokens, err
end

-- The token for a request, refreshed first when it expires within the hour. nil and "invalid_grant" means the
-- chain is dead and the user signs in again; nil and anything else, the refresh did not get through.
function Token:fresh()
  local oauth = self.settings:readSetting(OAUTH)
  if not oauth then
    return self:get()
  end
  local OAuth = require("hardcoveroffline/lib/oauth")
  if not OAuth.needsRefresh(oauth) then
    return oauth.access
  end
  local tokens, err = refresh(self, oauth)
  if tokens then
    return tokens.access
  end
  -- A refresh that did not get through leaves the access token good until it expires.
  local unreached = err ~= "invalid_grant" and err ~= "busy"
  if unreached and OAuth.now() < oauth.expires_at then
    return oauth.access
  end
  return nil, err
end

-- For a request the server answered with invalid-jwt: one refresh. true when a new pair is saved. A dead chain
-- (invalid_grant), like a rejected personal token that has nothing to refresh with, signs the user out:
-- nil and "invalid_grant". Offline or busy keeps the tokens for the next try: nil and that error.
function Token:tryRefreshOnce()
  local oauth = self.settings:readSetting(OAUTH)
  if not (oauth and oauth.refresh) then
    self:forget()
    return nil, "invalid_grant"
  end
  local tokens, err = refresh(self, oauth)
  if tokens then
    return true
  end
  if err == "invalid_grant" then
    self:forget()
  end
  return nil, err
end

-- The local journal stays: only the account goes.
function Token:forget()
  Log.event("auth", { step = "signed_out" })
  for _, key in ipairs({ OAUTH, KEY, SETTING.USER_ID, SETTING.USERNAME }) do
    self.settings:updateSetting(key, nil)
  end
end

-- Revoking is best effort: offline the refresh token is only forgotten and dies on its own in 6 months.
function Token:signOut()
  local oauth = self.settings:readSetting(OAUTH)
  self:forget()
  if oauth and require("ui/network/manager"):isConnected() then
    require("ui/trapper"):wrap(function()
      require("hardcoveroffline/lib/oauth").revoke(oauth.refresh)
    end)
  end
end

return Token
