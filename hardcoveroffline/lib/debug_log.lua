-- The debug journal: one line per event in settings/hardcoveroffline.log for a user to send with a bug report.
-- Only ids, counts, dates, durations, states and error codes go in; titles, tokens, quotes and paths never do.
-- The flag lives in the plugin settings main.lua already holds (Log.settings), not in SQLite: init calls enabled()
-- on every book opening. DataStorage is required on the first event.
local Log = {
  MAX_BYTES = 1024 * 1024,
  NAME = "hardcoveroffline.log",
}

local DROPPED_KEYS = { title = true, authors = true, token = true, access = true, refresh = true, entry = true,
  text = true, quote = true, path = true, file = true, file_path = true }

-- KOReader's monotonic clock; os.clock (CPU time) where it is missing, as under busted.
local function now()
  local ok, time = pcall(require, "ui/time")
  local ms = ok and type(time) == "table" and time.to_ms and time.now and time.to_ms(time.now())
  return ms or os.clock() * 1000
end

-- Strings are error texts at most: whatever may hide a token or a file path is replaced. A path may hold spaces
-- and any script, so everything from its start to the end of the line goes; a Lua source reference keeps its
-- file name and line, which say where the error is and nothing about the books.
local function sanitize(value)
  if type(value) == "number" or type(value) == "boolean" then
    return tostring(value)
  end
  local text = tostring(value):gsub("eyJ[%w%-_%.]+", "<token>"):gsub("[Bb]earer%s+%S+", "Bearer <token>")
    :gsub("%S*[/\\]([%w%-_%.]+%.lua:%d+)", "%1"):gsub("%S*/[^\n]*", "<path>"):gsub("%a:\\[^\n]*", "<path>")
    :gsub("[%c]", " "):gsub("[%w%-_]+", function(word)
      return #word >= 32 and "<secret>" or word
    end)
  text = text:sub(1, 200)
  return text:find("[%s=\"]") and ("%q"):format(text) or text
end

function Log.format(name, fields)
  local keys = {}
  for key in pairs(fields or {}) do
    if type(key) == "string" and key:find("^[%w_]+$") and not DROPPED_KEYS[key] then
      table.insert(keys, key)
    end
  end
  table.sort(keys)
  local parts = { os.date("%Y-%m-%dT%H:%M:%S"), name }
  for _, key in ipairs(keys) do
    table.insert(parts, key .. "=" .. sanitize(fields[key]))
  end
  return table.concat(parts, " ")
end

-- On unless the user switched it off (0.x builds).
function Log.enabled()
  return not (Log.settings and Log.settings:readSetting("debug_log") == false)
end

function Log.path()
  return require("datastorage"):getSettingsDir() .. "/" .. Log.NAME
end

local function write(line)
  local path = Log.path()
  local file = assert(io.open(path, "a"))
  if file:seek("end") >= Log.MAX_BYTES then
    file:close()
    os.remove(path .. ".1")
    os.rename(path, path .. ".1")
    file = assert(io.open(path, "a"))
  end
  file:write(line, "\n")
  file:close()
end

-- A journal that cannot be written (no store yet, full disk) never breaks the work it describes.
function Log.event(name, fields)
  pcall(function()
    if Log.enabled() then
      write(Log.format(name, fields))
    end
  end)
end

local function finish(name, start, ...)
  Log.event(name, { ms = math.floor(now() - start) })
  return ...
end

function Log.timed(name, fn, ...)
  return finish(name, now(), fn(...))
end

-- For callers that log ms together with their own fields: start = Log.now(), then ms = Log.since(start).
Log.now = now

function Log.since(start)
  return math.floor(now() - start)
end

return Log
