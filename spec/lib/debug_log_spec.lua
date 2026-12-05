local dir = os.tmpname()
os.remove(dir)
os.execute("mkdir -p " .. dir)
local values = {}
package.loaded["datastorage"] = { getSettingsDir = function() return dir end }

local Log = require("hardcoveroffline/lib/debug_log")
Log.settings = { readSetting = function(_, key) return values[key] end }

local function read(path)
  local file = io.open(path)
  if not file then return nil end
  local text = file:read("*a")
  file:close()
  return text
end

describe("debug_log", function()
  before_each(function()
    values = {}
    os.remove(Log.path())
    os.remove(Log.path() .. ".1")
    Log.MAX_BYTES = 1024 * 1024
  end)

  it("appends one line per event with sorted key=value fields", function()
    Log.event("send", { action_id = 7, type = "day", result = "sent" })
    Log.event("sync_done", { sent = 3 })
    local text = read(Log.path())
    assert.truthy(text:match("^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%d send action_id=7 result=sent type=day\n"))
    assert.truthy(text:match("sync_done sent=3\n$"))
  end)

  it("never writes titles, tokens, quotes or paths", function()
    Log.event("error", { where = "engine", title = "The Wise Man's Fear", entry = "a quote",
      message = "invalid-jwt eyJhbGciOiJIUzI1NiJ9.abc.def at /mnt/ext1/books/x.epub, Bearer abc123" })
    local text = read(Log.path())
    assert.is_nil(text:find("Wise", 1, true))
    assert.is_nil(text:find("quote", 1, true))
    assert.is_nil(text:find("eyJ", 1, true))
    assert.is_nil(text:find("/mnt", 1, true))
    assert.is_nil(text:find("abc123", 1, true))
    assert.truthy(text:find("<token>", 1, true))
    assert.truthy(text:find("<path>", 1, true))
  end)

  it("cuts a path with spaces or another script to the end of the line, keeps a Lua file and line", function()
    Log.event("error", { message = "/mnt/ext1/Books/Rothfuss/Wise Man's Fear.epub: bad\n"
      .. "open failed: /mnt/ext1/Книги/Ротфусс/Имя ветра.fb2 not found\nfile:///mnt/ext1/Books/Dune.epub\n"
      .. "C:\\Books\\Name of the Wind.epub gone\n"
      .. "/mnt/ext1/applications/koreader/plugins/hardcoveroffline.koplugin/main.lua:42: attempt to index nil" })
    local text = read(Log.path())
    for _, leak in ipairs({ "Man", "Fear", "Книги", "ветра", "found", "Dune", "Wind", "gone", "koplugin" }) do
      assert.is_nil(text:find(leak, 1, true), leak)
    end
    assert.truthy(text:find("open failed: <path>", 1, true))
    assert.truthy(text:find("main.lua:42: attempt to index nil", 1, true))
  end)

  it("cuts a message to 200 characters on one line", function()
    Log.event("error", { message = ("x "):rep(300) .. "\nsecond line" })
    local text = read(Log.path())
    assert.are.equal(1, select(2, text:gsub("\n", "")))
    assert.is_true(#text < 260)
  end)

  it("rotates at the size limit and keeps one old file", function()
    Log.MAX_BYTES = 100
    for i = 1, 10 do
      Log.event("send", { action_id = i })
    end
    assert.truthy(read(Log.path() .. ".1"))
    assert.is_nil(read(Log.path() .. ".2"))
    assert.is_true(#read(Log.path()) < 200)
    assert.truthy(read(Log.path()):find("action_id=10", 1, true))
  end)

  it("is on by default and off only when switched off", function()
    assert.is_true(Log.enabled())
    values.debug_log = true
    assert.is_true(Log.enabled())
    values.debug_log = false
    assert.is_false(Log.enabled())
  end)

  it("writes nothing when the journal is off", function()
    values.debug_log = false
    Log.event("send", { action_id = 1 })
    assert.is_nil(read(Log.path()))
  end)

  it("timed returns the function's results and logs ms", function()
    local a, b = Log.timed("close_book", function(x) return x, x + 1 end, 1)
    assert.are.same({ 1, 2 }, { a, b })
    assert.truthy(read(Log.path()):find("close_book ms=%d+"))
  end)
end)
