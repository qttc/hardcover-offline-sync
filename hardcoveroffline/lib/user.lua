local SETTING = require("hardcoveroffline/lib/constants/settings")
local Api = require("hardcoveroffline/lib/hardcover_api")

local User = {}

function User:remember(me)
  self.settings:updateSetting(SETTING.USER_ID, me.id)
  self.settings:updateSetting(SETTING.USERNAME, me.username)
end

function User:getId()
  local user_id = self.settings:readSetting(SETTING.USER_ID)
  if not user_id then
    local me = Api:me()
    if me then
      self:remember(me)
      user_id = me.id
    end
  end
  return user_id
end

function User:name()
  return self.settings:readSetting(SETTING.USERNAME)
end

return User
