-- Every request to Hardcover lives in hardcoveroffline/lib/api/; this table is the one surface callers use.
local HardcoverApi = {}

for _, part in ipairs({ "client", "books", "shelf" }) do
  for name, fn in pairs(require("hardcoveroffline/lib/api/" .. part)) do
    HardcoverApi[name] = fn
  end
end

return HardcoverApi
