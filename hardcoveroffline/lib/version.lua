-- The plugin version as numbers, read from this plugin's own _meta.lua: require("_meta") could resolve to
-- another plugin's file, since every plugin directory is on package.path.
local dir = debug.getinfo(1, "S").source:match("^@(.-)/?hardcoveroffline/lib/version%.lua$")
dir = (dir == nil or dir == "") and "." or dir
local version = {}
for str in string.gmatch(dofile(dir .. "/_meta.lua").version, "[^.]+") do
  table.insert(version, tonumber(str))
end
return version
