local http = require("socket.http")
local json = require("json")
local logger = require("logger")
local ltn12 = require("ltn12")
local socketutil = require("socketutil")
local NetworkManager = require("ui/network/manager")
local Trapper = require("ui/trapper")

local HARDCOVER = require("hardcover/lib/constants/hardcover")
local Token = require("hardcover/lib/token")
local VERSION = require("hardcover_version")

local API_URL = "https://api.hardcover.app/v1/graphql"
local USER_AGENT = ("hardcoveroffline.koplugin/%s"):format(table.concat(VERSION, "."))

-- Transport shared by every request; the token is read on the first request, not when the plugin loads.
local Client = {}

local function post(body, token)
  local sink = {}
  socketutil:set_timeout(6, 12)
  local _, code = http.request {
    url = API_URL,
    method = "POST",
    headers = { ["Content-Type"] = "application/json", ["User-Agent"] = USER_AGENT,
      Authorization = "Bearer " .. token },
    source = ltn12.source.string(body),
    sink = socketutil.table_sink(sink),
  }
  socketutil:reset_timeout()
  if code == socketutil.TIMEOUT_CODE or code == socketutil.SSL_HANDSHAKE_CODE or code == socketutil.SINK_TIMEOUT_CODE then
    logger.warn("Hardcover: request interrupted", code)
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

-- nil without an error when offline, { completed = ... } when the subprocess failed, { errors } from the server.
function Client:query(query, variables)
  local token = Token:get()
  if not token then
    return nil, { errors = { { message = HARDCOVER.ERROR.NO_TOKEN } } }
  end
  if not NetworkManager:isConnected() then
    return
  end
  local body = json.encode({ query = query, variables = variables })
  local completed, content = Trapper:dismissableRunInSubprocess(function()
    return post(body, token)
  end, true, true)
  if not (completed and content) then
    return nil, { completed = completed }
  end
  local code, response = content:match("^([^:]*):(.*)")
  if not code:find("^%d%d%d") then
    return nil, { completed = false }
  end
  local data = json.decode(response, json.decode.simple)
  if data.data then
    return data.data
  end
  return self:errors(data.errors or { data.error })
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
