local TableUtil = {}

function TableUtil.dig(t, ...)
  local result = t

  for _, k in ipairs({ ... }) do
    result = result[k]
    if result == nil then
      return nil
    end
  end

  return result
end

function TableUtil.map(t, cb)
  local result = {}
  for i, v in ipairs(t) do
    result[i] = cb(v, i)
  end
  return result
end

-- The smaller and the larger of two values; nil is no value.
function TableUtil.least(a, b)
  return a and (not b or a < b) and a or b
end

function TableUtil.greatest(a, b)
  return a and (not b or a > b) and a or b
end

return TableUtil
