-- Stand-in for KOReader's ffi/util: only template(), the T() of the plugin's strings.
local util = {}

function util.template(str, ...)
  local params = { ... }
  return (str:gsub("%%([1-9][0-9]?)", function(i) return tostring(params[tonumber(i)]) end))
end

return util
