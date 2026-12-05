-- Self-contained test runner for the e2e suite under LuaJIT (busted here is installed for Lua 5.5 and
-- cannot load the ljsqlite3 FFI). Usage from the repo root: luajit spec/e2e/runner.lua [file_e2e.lua ...]
package.path = table.concat({ "./?.lua", "spec/e2e/vendor/?.lua", "spec/e2e/support/shims/?.lua", package.path }, ";")

local Env = require("spec/e2e/support/env")

local tests, current = {}, nil

function describe(name, fn)
  local outer = current
  current = { name = (outer and outer.name .. " › " or "") .. name, before = outer and outer.before }
  fn()
  current = outer
end

function before_each(fn)
  current.before = fn
end

local function add(name, fn, bug)
  table.insert(tests, { name = current.name .. " › " .. name, fn = fn, before = current.before, bug = bug })
end

function it(name, fn)
  add(name, fn)
end

-- A test that documents a real bug in product code: it fails until the bug is fixed.
function it_bug(name, fn)
  add(name, fn, true)
end

-- Assertions -----------------------------------------------------------------------------------------------
local function show(v)
  if type(v) == "string" then
    return string.format("%q", v)
  end
  return tostring(v)
end

local function deepEqual(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then
    return a == b
  end
  for k, v in pairs(a) do
    if not deepEqual(v, b[k]) then return false end
  end
  for k in pairs(b) do
    if a[k] == nil then return false end
  end
  return true
end

expect = {}

function expect.eq(actual, expected, message)
  if actual ~= expected then
    error(string.format("%s: expected %s, got %s", message or "eq", show(expected), show(actual)), 2)
  end
end

function expect.same(actual, expected, message)
  if not deepEqual(actual, expected) then
    error((message or "same") .. ": tables differ", 2)
  end
end

function expect.ok(value, message)
  if not value then
    error(message or "expected a true value", 2)
  end
end

function expect.le(actual, limit, message)
  if not (actual <= limit) then
    error(string.format("%s: %s > %s", message or "le", show(actual), show(limit)), 2)
  end
end

-- Report lines printed after the run (measurements).
local notes = {}
function note(text)
  table.insert(notes, text)
end

-- Run -----------------------------------------------------------------------------------------------------
local files = { ... }
if #files == 0 then
  local handle = io.popen("ls spec/e2e/*_e2e.lua")
  for line in handle:lines() do
    table.insert(files, line)
  end
  handle:close()
end
for _, file in ipairs(files) do
  current = nil
  dofile(file)
end

local passed, failed, bugs_open, bugs_fixed = 0, 0, 0, 0
for _, test in ipairs(tests) do
  local ok, err = xpcall(function()
    if test.before then test.before() end
    test.fn()
  end, debug.traceback)
  if test.bug then
    if ok then
      bugs_fixed = bugs_fixed + 1
      print("FIXED? " .. test.name .. " (known-bug test passes now: turn it into it())")
    else
      bugs_open = bugs_open + 1
      print("BUG    " .. test.name .. "\n       " .. err:match("[^\n]*"))
    end
  elseif ok then
    passed = passed + 1
    print("ok     " .. test.name)
  else
    failed = failed + 1
    print("FAIL   " .. test.name .. "\n" .. err)
  end
end
Env.cleanup()

if #notes > 0 then
  print("\nMeasurements:")
  for _, line in ipairs(notes) do
    print("  " .. line)
  end
end
print(string.format("\n%d passed, %d failed, %d known bugs open, %d known-bug tests passing", passed, failed,
  bugs_open, bugs_fixed))
os.exit((failed > 0 or bugs_open > 0) and 1 or 0)
