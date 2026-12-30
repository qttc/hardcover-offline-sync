-- Fake KOReader runtime for the e2e suite: only the modules the store, sources, planner and engine touch.
-- Must be required before any product module.
local ffi = require("ffi")

-- KOReader's ffi extension; on macOS ffi.load("sqlite3") resolves to the system /usr/lib/libsqlite3.dylib.
ffi.loadlib = ffi.loadlib or function(name)
  return ffi.load(name)
end

local Env = {
  connected = true,
  sidecars = {},
  lua_settings = {},
  clock = { now = 0, queue = {}, seq = 0 },
  dirs = {},
}

-- os.time() without arguments follows the manual clock, so the limiter paces requests in virtual seconds.
local real_time = os.time
local base_time = real_time()
os.time = function(t)
  if t then
    return real_time(t)
  end
  return base_time + math.floor(Env.clock.now)
end

-- UIManager: scheduleIn puts the task on a manual clock; drain() advances it until the queue is empty.
local UIManager = {}

function UIManager:scheduleIn(seconds, fn)
  local clock = Env.clock
  clock.seq = clock.seq + 1
  table.insert(clock.queue, { at = clock.now + seconds, seq = clock.seq, fn = fn })
end

function UIManager:unschedule(fn)
  local queue = Env.clock.queue
  for i = #queue, 1, -1 do
    if queue[i].fn == fn then
      table.remove(queue, i)
    end
  end
end

for _, name in ipairs({ "show", "close", "setDirty", "forceRePaint", "nextTick" }) do
  UIManager[name] = function() end
end

function Env.drain()
  local clock = Env.clock
  while #clock.queue > 0 do
    table.sort(clock.queue, function(a, b)
      if a.at ~= b.at then return a.at < b.at end
      return a.seq < b.seq
    end)
    local task = table.remove(clock.queue, 1)
    clock.now = math.max(clock.now, task.at)
    task.fn()
  end
end

-- Trapper: wrap runs the function as a coroutine (the engine yields while it waits for the limiter);
-- the subprocess helper calls the function in-process.
local Trapper = {}

function Trapper:wrap(fn)
  local co = coroutine.create(fn)
  local ok, err = coroutine.resume(co)
  if not ok then
    error(err, 0)
  end
end

function Trapper:dismissableRunInSubprocess(fn)
  return true, fn()
end

local NetworkMgr = {}

function NetworkMgr:isConnected()
  return Env.connected
end

function NetworkMgr:isOnline()
  return Env.connected
end

-- What KOReader believes, true after sleep dropped a connection that was on.
function NetworkMgr:getWifiState()
  return Env.wifi_state or Env.connected
end

function NetworkMgr:disableWifi()
  Env.connected = false
end

-- A tap on Sync with Wi-Fi off: the device connects, then the action runs.
function NetworkMgr:turnOnWifiAndWaitForConnection(callback)
  Env.connected = true
  callback()
end

local DataStorage = {}

function DataStorage:getSettingsDir()
  return Env.dir
end

function DataStorage:getDataDir()
  return Env.dir
end

local function noop() end
local logger = { dbg = noop, info = noop, warn = noop, err = noop }

local ReadHistory = { hist = {} }

-- Sidecars are kept in memory, keyed by the book file path.
local DocSettings = {}

function DocSettings:hasSidecarFile(file)
  return Env.sidecars[file] ~= nil
end

function DocSettings:open(file)
  local settings = Env.sidecars[file] or {}
  return { readSetting = function(_, key) return settings[key] end }
end

local Device = {
  isPocketBook = function() return false end,
  hasWifiRestore = function() return false end,
  screen = { scaleBySize = function(_, n) return n end, getWidth = function() return 1072 end,
    getHeight = function() return 1448 end },
}

-- LuaSettings over Env.lua_settings[path]: the old plugin's hardcoversync_settings.lua.
local LuaSettings = {}

function LuaSettings:open(path)
  Env.lua_settings[path] = Env.lua_settings[path] or {}
  local data = Env.lua_settings[path]
  return {
    readSetting = function(_, key) return data[key] end,
    saveSetting = function(_, key, value) data[key] = value end,
    flush = function() end,
  }
end

package.loaded["luasettings"] = LuaSettings
package.loaded["ui/uimanager"] = UIManager
package.loaded["ui/trapper"] = Trapper
package.loaded["ui/network/manager"] = NetworkMgr
package.loaded["datastorage"] = DataStorage
package.loaded["logger"] = logger
package.loaded["readhistory"] = ReadHistory
package.loaded["docsettings"] = DocSettings
package.loaded["device"] = Device
package.loaded["gettext"] = function(text) return text end

ffi.cdef([[
  struct e2e_timespec { long tv_sec; long tv_nsec; };
  int clock_gettime(int clock_id, struct e2e_timespec *tp);
]])
local CLOCK_MONOTONIC = ffi.os == "OSX" and 6 or 1
local ts = ffi.new("struct e2e_timespec")

-- Wall time of fn in ms: SQLite commits wait on the disk, CPU time alone would hide that.
function Env.timed(fn)
  ffi.C.clock_gettime(CLOCK_MONOTONIC, ts)
  local start = tonumber(ts.tv_sec) * 1000 + tonumber(ts.tv_nsec) / 1e6
  fn()
  ffi.C.clock_gettime(CLOCK_MONOTONIC, ts)
  return tonumber(ts.tv_sec) * 1000 + tonumber(ts.tv_nsec) / 1e6 - start
end

-- A fresh device: empty temp settings dir, no history, network on, clock at zero, store connection closed.
function Env.reset()
  local Store = package.loaded["hardcoveroffline/lib/store"]
  if Store then
    Store:close()
  end
  local handle = io.popen("mktemp -d -t hcsync-e2e")
  Env.dir = handle:read("*l")
  handle:close()
  table.insert(Env.dirs, Env.dir)
  Env.connected, Env.wifi_state = true, nil
  Env.sidecars = {}
  Env.lua_settings = {}
  ReadHistory.hist = {}
  Env.clock.now, Env.clock.queue, Env.clock.seq = 0, {}, 0
end

-- A sidecar as KOReader writes it: partial md5, summary.status, doc_props (identifiers, title, authors).
function Env.addSidecar(file, md5, status, doc_props)
  Env.sidecars[file] = { partial_md5_checksum = md5, summary = { status = status }, doc_props = doc_props or {} }
  table.insert(ReadHistory.hist, { file = file })
end

-- Simulates a device restart: the store connection and every prepared statement are gone.
function Env.restart()
  package.loaded["hardcoveroffline/lib/store"]:close()
  Env.clock.queue = {}
end

function Env.cleanup()
  local Store = package.loaded["hardcoveroffline/lib/store"]
  if Store then
    Store:close()
  end
  for _, dir in ipairs(Env.dirs) do
    os.execute("rm -rf '" .. dir .. "'")
  end
  Env.dirs = {}
end

return Env
