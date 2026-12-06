local OAuth = require("hardcoveroffline/lib/oauth")
local Token = require("hardcoveroffline/lib/token")

local clock = 1000000
local calls, responses

-- Each request takes the next scripted { code, data } and records the form it was sent.
local function script(...)
  responses, calls = { ... }, {}
end

OAuth.now = function() return clock end
OAuth.transport = function(path, form, blocking)
  table.insert(calls, { path = path, form = form, blocking = blocking })
  local response = table.remove(responses, 1)
  return response[1], response[2]
end

local function fakeSettings(values)
  local settings = { values = values or {}, writes = {} }
  function settings:readSetting(key) return self.values[key] end
  function settings:updateSetting(key, value)
    table.insert(self.writes, key)
    self.values[key] = value
  end
  return settings
end

local function tokenWith(settings)
  return setmetatable({ settings = settings }, { __index = Token })
end

local GRANTED = { 200, { access_token = "a2", refresh_token = "r2", expires_in = 604800 } }

describe("OAuth.poll", function()
  local function device()
    return { device_code = "d", interval = 5, deadline = clock + 900 }
  end

  it("waits on authorization_pending and keeps the interval", function()
    script({ 400, { error = "authorization_pending" } })
    local d = device()
    assert.are.same({ nil, "wait" }, { OAuth.poll(d) })
    assert.are.equal(5, d.interval)
    assert.are.equal("urn:ietf:params:oauth:grant-type:device_code", calls[1].form.grant_type)
    assert.are.equal(OAuth.CLIENT_ID, calls[1].form.client_id)
  end)

  it("adds 5 seconds on slow_down", function()
    script({ 400, { error = "slow_down" } }, { 400, { error = "slow_down" } })
    local d = device()
    OAuth.poll(d)
    OAuth.poll(d)
    assert.are.equal(15, d.interval)
  end)

  it("keeps waiting when a poll does not get through", function()
    script({ nil, nil })
    assert.are.same({ nil, "wait" }, { OAuth.poll(device()) })
  end)

  it("stops on expired_token, access_denied and an unknown error", function()
    script({ 400, { error = "expired_token" } }, { 400, { error = "access_denied" } },
      { 400, { error = "invalid_client" } })
    assert.are.same({ nil, "expired" }, { OAuth.poll(device()) })
    assert.are.same({ nil, "denied" }, { OAuth.poll(device()) })
    assert.are.same({ nil, "invalid_client" }, { OAuth.poll(device()) })
  end)

  it("gives up after the deadline without asking Hardcover", function()
    script()
    local d = device()
    d.deadline = clock
    assert.are.same({ nil, "expired" }, { OAuth.poll(d) })
    assert.are.equal(0, #calls)
  end)

  it("returns the tokens with an absolute expiry and the refresh token's issue date", function()
    script(GRANTED)
    assert.are.same({ access = "a2", refresh = "r2", expires_at = clock + 604800, refresh_issued_at = clock },
      OAuth.poll(device()))
  end)
end)

describe("OAuth.startDevice", function()
  it("asks for every scope and sets the deadline", function()
    script({ 200, { device_code = "d", user_code = "ABCD", expires_in = 900, interval = 5 } })
    local d = OAuth.startDevice()
    assert.are.equal(OAuth.SCOPES, calls[1].form.scope)
    assert.are.equal(clock + 900, d.deadline)
  end)
end)

describe("Token:fresh", function()
  it("uses a token with more than an hour left as is", function()
    script()
    local settings = fakeSettings({ oauth = { access = "a1", refresh = "r1", expires_at = clock + 3601 } })
    assert.are.equal("a1", tokenWith(settings):fresh())
    assert.are.equal(0, #calls)
  end)

  it("refreshes within the hour and saves the rotated pair in one write before returning access", function()
    local settings = fakeSettings({ oauth = { access = "a1", refresh = "r1", expires_at = clock + 3599 } })
    script(GRANTED)
    assert.are.equal("a2", tokenWith(settings):fresh())
    assert.are.equal("refresh_token", calls[1].form.grant_type)
    assert.are.equal("r1", calls[1].form.refresh_token)
    assert.is_true(calls[1].blocking) -- a tap must not kill the request that rotates the refresh token
    assert.are.same({ "oauth" }, settings.writes)
    assert.are.equal("r2", settings.values.oauth.refresh)

    clock = clock + 604800
    script({ 200, { access_token = "a3", refresh_token = "r3", expires_in = 604800 } })
    assert.are.equal("a3", tokenWith(settings):fresh())
    assert.are.equal("r2", calls[1].form.refresh_token)
    assert.are.equal(clock, settings.values.oauth.refresh_issued_at, "the rotation restarts the 6 months")
  end)

  it("reports invalid_grant without touching the stored tokens", function()
    local settings = fakeSettings({ oauth = { access = "a1", refresh = "r1", expires_at = clock - 1 } })
    script({ 400, { error = "invalid_grant" } })
    assert.are.same({ nil, "invalid_grant" }, { tokenWith(settings):fresh() })
    assert.are.same({}, settings.writes)
  end)

  it("keeps a still valid access token when the refresh does not get through", function()
    local settings = fakeSettings({ oauth = { access = "a1", refresh = "r1", expires_at = clock + 60 } })
    script({ nil, nil })
    assert.are.equal("a1", tokenWith(settings):fresh())
    settings.values.oauth.expires_at = clock - 1
    script({ nil, nil })
    assert.are.same({ nil, "network" }, { tokenWith(settings):fresh() })
  end)

  it("never refreshes twice with the same token at once", function()
    local settings = fakeSettings({ oauth = { access = "a1", refresh = "r1", expires_at = clock } })
    local token = tokenWith(settings)
    token.refreshing = true
    script()
    assert.are.same({ nil, "busy" }, { token:fresh() })
    assert.are.equal(0, #calls)
  end)

  it("keeps a legacy personal token working without refresh", function()
    script()
    assert.are.equal("personal", tokenWith(fakeSettings({ token = "personal" })):fresh())
  end)

  it("warns about the sign-in expiry from day 150 of the refresh token, never for a personal token", function()
    local day = 24 * 3600
    local token = tokenWith(fakeSettings({ oauth = { access = "a", refresh = "r", refresh_issued_at = clock } }))
    assert.is_nil(token:signInExpiry(clock + 149 * day))
    assert.are.equal(clock + 182 * day, token:signInExpiry(clock + 150 * day))
    assert.is_nil(tokenWith(fakeSettings({ oauth = { access = "a", refresh = "r" } })):signInExpiry(clock + 200 * day))
    assert.is_nil(tokenWith(fakeSettings({ token = "personal" })):signInExpiry(clock + 200 * day))
  end)

  it("forgets OAuth tokens with the account", function()
    local settings = fakeSettings({ oauth = { access = "a" }, user_id = 1 })
    tokenWith(settings):forget()
    assert.is_nil(settings.values.oauth)
    assert.is_nil(settings.values.user_id)
  end)
end)
