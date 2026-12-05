-- Stand-in for KOReader's luajson on top of dkjson: the calls the plugin makes (encode, decode, util.null, util.InitArray).
local dkjson = require("dkjson")

local Json = { util = { null = dkjson.null } }

function Json.util.InitArray(t)
  return setmetatable(t, { __jsontype = "array" })
end

function Json.encode(value)
  return dkjson.encode(value)
end

-- A callable table: api/client.lua reads json.decode.simple.
Json.decode = setmetatable({ simple = {} }, {
  __call = function(_, text) return (dkjson.decode(text)) end,
})

return Json
