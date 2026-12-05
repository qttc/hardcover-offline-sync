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
