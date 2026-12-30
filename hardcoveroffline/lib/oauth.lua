-- Hardcover OAuth device flow (ARCHITECTURE §8a): a public client, so no secret. Pure request/response handling;
-- the transport and the clock are fields so tests can swap them.
local Log = require("hardcoveroffline/lib/debug_log")

local OAuth = {
  CLIENT_ID = "54d2a606-2ded-4977-a76d-3527ccda1f16",
  SCOPES = "read:me:content read:catalog read:library write:library write:reviews",
  URL = "https://api.hardcover.app/oauth2/",
  REFRESH_MARGIN = 3600,
  now = os.time,
}

local DEVICE_GRANT = "urn:ietf:params:oauth:grant-type:device_code"
local WEEK = 7 * 24 * 3600

local function encodeForm(form)
  local parts = {}
  for key, value in pairs(form) do
    table.insert(parts, key .. "=" .. tostring(value):gsub("[^%w%-%._~]", function(c)
      return ("%%%02X"):format(c:byte())
    end))
  end
  return table.concat(parts, "&")
end

-- Status code and decoded body; nil code when the request never completed.
function OAuth.transport(path, form, blocking)
  local Client = require("hardcoveroffline/lib/api/client")
  local json = require("json")
  local code, body = Client.send(OAuth.URL .. path, "application/x-www-form-urlencoded", encodeForm(form), nil,
    blocking)
  local ok, data = pcall(json.decode, body or "", json.decode.simple)
  return code, ok and type(data) == "table" and data or nil
end

-- The response, or nil and the OAuth error code; "network" covers everything that may pass on a retry.
local function request(path, form, blocking)
  form.client_id = OAuth.CLIENT_ID
  local code, data = OAuth.transport(path, form, blocking)
  if data and data.error then
    return nil, data.error
  end
  if not (code and code >= 200 and code < 300 and data) then
    return nil, "network"
  end
  return data
end

-- Every grant and refresh brings a new refresh token: its 6 months start again (refresh_issued_at).
local function tokensFrom(data)
  if not (data.access_token and data.refresh_token) then
    return nil, "network"
  end
  return { access = data.access_token, refresh = data.refresh_token,
    expires_at = OAuth.now() + (tonumber(data.expires_in) or WEEK), refresh_issued_at = OAuth.now() }
end

-- { user_code, verification_uri_complete, device_code, interval, deadline } or nil, err.
function OAuth.startDevice()
  local device, err = request("device", { scope = OAuth.SCOPES })
  Log.event("auth", { step = "device_code", code = err })
  if not device then
    return nil, err
  end
  device.interval = tonumber(device.interval) or 5
  device.deadline = OAuth.now() + (tonumber(device.expires_in) or 900)
  return device
end

-- One poll: tokens, or nil and "wait", "expired", "denied" or Hardcover's own error code.
function OAuth.poll(device)
  if OAuth.now() >= device.deadline then
    return nil, "expired"
  end
  local data, err = request("token", { grant_type = DEVICE_GRANT, device_code = device.device_code })
  if data then
    Log.event("auth", { step = "granted" })
    return tokensFrom(data)
  end
  if err == "slow_down" then
    device.interval = device.interval + 5
  end
  if err == "authorization_pending" or err == "slow_down" or err == "network" then
    return nil, "wait"
  end
  if err == "expired_token" then
    return nil, "expired"
  end
  if err == "access_denied" then
    return nil, "denied"
  end
  return nil, err
end

function OAuth.needsRefresh(tokens)
  return tokens.refresh ~= nil and tokens.expires_at - OAuth.now() < OAuth.REFRESH_MARGIN
end

-- New tokens, or nil and "invalid_grant" (chain dead, sign in again) or a transient error.
-- Blocking: the server rotates the refresh token on receipt, so a dismissed request would lose the new pair
-- and the next refresh with the old token would revoke the whole chain.
function OAuth.refresh(refresh_token)
  local data, err = request("token", { grant_type = "refresh_token", refresh_token = refresh_token }, true)
  Log.event("auth", { step = data and "refresh" or "refresh_failed", code = err })
  if not data then
    return nil, err
  end
  return tokensFrom(data)
end

-- Revoking the refresh token ends the whole chain on Hardcover's side.
function OAuth.revoke(refresh_token)
  return request("revoke", { token = refresh_token, token_type_hint = "refresh_token" })
end

return OAuth
