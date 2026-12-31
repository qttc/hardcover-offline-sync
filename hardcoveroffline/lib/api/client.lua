local http = require("socket.http")
local json = require("json")
local logger = require("logger")
local ltn12 = require("ltn12")
local socketutil = require("socketutil")
local NetworkManager = require("ui/network/manager")
local Trapper = require("ui/trapper")

local HARDCOVER = require("hardcoveroffline/lib/constants/hardcover")
local Log = require("hardcoveroffline/lib/debug_log")
local Token = require("hardcoveroffline/lib/token")
local VERSION = require("hardcoveroffline/lib/version")

local API_URL = "https://api.hardcover.app/v1/graphql"
local TRANSIENT = { [429] = true, [502] = true, [503] = true, [504] = true }
local USER_AGENT = ("hardcoveroffline.koplugin/%s"):format(table.concat(VERSION, "."))

-- Transport shared by every request; the token is read on the first request, not when the plugin loads.
local Client = {}

local function post(url, content_type, body, token)
  local sink = {}
  socketutil:set_timeout(6, 12)
  local _, code = http.request {
    url = url,
    method = "POST",
    headers = { ["Content-Type"] = content_type, ["User-Agent"] = USER_AGENT,
      Authorization = token and "Bearer " .. token },
    source = ltn12.source.string(body),
    sink = socketutil.table_sink(sink),
  }
  socketutil:reset_timeout()
  if code == socketutil.TIMEOUT_CODE or code == socketutil.SSL_HANDSHAKE_CODE
    or code == socketutil.SINK_TIMEOUT_CODE then
    logger.dbg("Hardcover: request interrupted", code) -- expected offline, the engine retries
    return code .. ":"
  end
  if type(code) ~= "number" or code < 200 or code > 299 then
    logger.dbg("Hardcover: request error", code)
  end
  return code .. ":" .. table.concat(sink)
end

function Client:errors(err)
  if self.on_error then
    for _, e in ipairs(err) do
      self.on_error(e)
    end
  end
  return nil, { errors = err }
end

-- One POST in a subprocess: status code and body, or nil and { completed } when it did not finish.
-- `blocking` runs it in-process: a tap cannot kill it (needed where losing the response is unrecoverable).
function Client.send(url, content_type, body, token, blocking)
  local completed, content
  if blocking then
    completed, content = true, post(url, content_type, body, token)
  else
    completed, content = Trapper:dismissableRunInSubprocess(function()
      return post(url, content_type, body, token)
    end, true, true)
  end
  if not (completed and content) then
    return nil, { completed = completed }
  end
  local code, response = content:match("^([^:]*):(.*)")
  if not code:find("^%d%d%d") then
    return nil, { completed = false }
  end
  return tonumber(code), response
end

-- nil without an error when offline, { completed = ... } when the subprocess failed, { errors } from the server.
function Client:query(query, variables)
  if not Token:get() then
    return nil, { errors = { { message = HARDCOVER.ERROR.NO_TOKEN } } }
  end
  if not NetworkManager:isConnected() then
    return
  end
  local token, token_err = Token:fresh()
  if token_err == "invalid_grant" then
    -- Reported as an invalid token so the plugin tells the user; forgotten here too in case nobody listens.
    local result, err = self:errors({ { message = HARDCOVER.ERROR.TOKEN } })
    Token:forget()
    return result, err
  elseif not token then
    return nil, { completed = false }
  end
  local code, response = Client.send(API_URL, "application/json",
    json.encode({ query = query, variables = variables }), token)
  if not code then
    return nil, response
  end
  local ok, data = pcall(json.decode, response, json.decode.simple)
  -- A gateway's error page, a Wi-Fi login page or a throttled request: the record is not at fault, it goes next time.
  if not ok or type(data) ~= "table" or TRANSIENT[code] then
    logger.dbg("Hardcover: no answer from the API", code)
    Log.event("api", { result = "no_answer", code = code })
    return nil, { completed = false }
  end
  if data.data then
    return data.data
  end
  return self:errors(data.errors or { data.error or data })
end

-- Mutations report validation failures in their own `error` field, not in GraphQL errors.
function Client:mutate(query, variables, field)
  local result, err = self:query(query, variables)
  if not result then
    return nil, err
  end
  local response = result[field]
  if response and response.error then
    return nil, { errors = { { message = response.error } } }
  end
  return response
end

return Client
