local Limiter = {
  interval = 1
}
Limiter.__index = Limiter

function Limiter:new(o)
  return setmetatable(o or {}, self)
end

-- Books the next free slot and returns seconds to wait before using it. No burst: slots are `interval` apart.
function Limiter:reserve(now)
  local slot = math.max(now, self.next_at or now)
  self.next_at = slot + self.interval
  return slot - now
end

return Limiter
