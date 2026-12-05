local Token = require("hardcoveroffline/lib/token")

local function fakeSettings(values)
  local settings = { values = values or {} }
  function settings:readSetting(key) return self.values[key] end
  function settings:updateSetting(key, value) self.values[key] = value end
  return settings
end

local function writeFile(text)
  local path = os.tmpname()
  local file = io.open(path, "w")
  file:write(text)
  file:close()
  return path
end

local function exists(path)
  local file = io.open(path, "r")
  if file then file:close() end
  return file ~= nil
end

local function tokenWith(settings, paths)
  local token = setmetatable({ settings = settings }, { __index = Token })
  token.pickupPaths = function() return paths or {} end
  return token
end

describe("Token.clean", function()
  it("trims whitespace and a Bearer prefix", function()
    assert.are.equal("abc.def", Token.clean("  Bearer abc.def\n"))
    assert.are.equal("abc", Token.clean("bearer abc"))
  end)

  it("gives nil for empty or missing text", function()
    assert.is_nil(Token.clean("  \n"))
    assert.is_nil(Token.clean(nil))
  end)
end)

describe("Token:get", function()
  after_each(function()
    package.loaded["hardcover_config"] = nil
  end)

  it("prefers the saved token over a dropped file", function()
    local path = writeFile("from-file")
    local token = tokenWith(fakeSettings({ token = "saved" }), { path })
    assert.are.equal("saved", token:get())
    assert.is_true(exists(path))
    os.remove(path)
  end)

  it("picks up a dropped file once: saves it and deletes the file", function()
    local settings = fakeSettings()
    local path = writeFile("Bearer from-file\n")
    local token = tokenWith(settings, { "/nonexistent/hardcover_token.txt", path })
    assert.are.equal("from-file", token:get())
    assert.are.equal("from-file", settings.values.token)
    assert.is_false(exists(path))
  end)

  it("moves the legacy config once and ignores the example placeholder", function()
    package.loaded["hardcover_config"] = { token = "your token here" }
    local settings = fakeSettings()
    assert.is_nil(tokenWith(settings):get())
    package.loaded["hardcover_config"] = { token = "legacy" }
    assert.is_nil(tokenWith(settings):get())

    settings = fakeSettings()
    assert.are.equal("legacy", tokenWith(settings):get())
    assert.are.equal("legacy", settings.values.token)
  end)

  it("forgets the account but nothing else", function()
    local settings = fakeSettings({ token = "t", user_id = 1, username = "me", books = {} })
    tokenWith(settings):forget()
    assert.is_nil(settings.values.token)
    assert.is_nil(settings.values.user_id)
    assert.is_not_nil(settings.values.books)
  end)
end)

describe("Token:tryRefreshOnce", function()
  local OAUTH_MODULE = "hardcoveroffline/lib/oauth"
  local refresh_result

  before_each(function()
    package.loaded[OAUTH_MODULE] = { refresh = function() return refresh_result[1], refresh_result[2] end }
  end)

  after_each(function()
    package.loaded[OAUTH_MODULE] = nil
  end)

  it("saves the new pair after a refresh", function()
    local settings = fakeSettings({ oauth = { access = "old", refresh = "r1", expires_at = 0 } })
    refresh_result = { { access = "new", refresh = "r2", expires_at = 1 } }
    assert.is_true(tokenWith(settings):tryRefreshOnce())
    assert.are.equal("r2", settings.values.oauth.refresh)
  end)

  it("forgets the account only when the chain is dead", function()
    local settings = fakeSettings({ oauth = { access = "a", refresh = "r" }, user_id = 1 })
    refresh_result = { nil, "network" }
    assert.is_nil(tokenWith(settings):tryRefreshOnce())
    assert.is_not_nil(settings.values.oauth)

    refresh_result = { nil, "invalid_grant" }
    local ok, err = tokenWith(settings):tryRefreshOnce()
    assert.is_nil(ok)
    assert.are.equal("invalid_grant", err)
    assert.is_nil(settings.values.oauth)
    assert.is_nil(settings.values.user_id)
  end)

  it("forgets a rejected personal token: it has nothing to refresh with", function()
    local settings = fakeSettings({ token = "personal" })
    local ok, err = tokenWith(settings):tryRefreshOnce()
    assert.is_nil(ok)
    assert.are.equal("invalid_grant", err)
    assert.is_nil(settings.values.token)
  end)
end)
