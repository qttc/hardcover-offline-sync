local Blitbuffer = require("ffi/blitbuffer")
local CheckMark = require("ui/widget/checkmark")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local OverlapGroup = require("ui/widget/overlapgroup")
local RightContainer = require("ui/widget/container/rightcontainer")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")

-- A row of KOReader's settings look: label left, value right, then › for a chooser or a check box for a toggle,
-- a full-width line under it. detail puts a second line under the label (the summary's and the pending books).
-- Fields: width, label, value, detail, mark ("chooser", "toggle" or nil), checked, enabled, bold, compact (a lower
-- row for read-only facts), callback.
local SettingRow = InputContainer:extend { enabled = true }

function SettingRow:init()
  self.ges_events = { Tap = { GestureRange:new { ges = "tap", range = function() return self.dimen end } } }
  self:build()
end

function SettingRow:markWidget(face, color)
  if self.mark == "toggle" then
    return CheckMark:new { checkable = true, checked = self.checked, enabled = self.enabled }
  elseif self.mark == "chooser" then
    return TextWidget:new { text = "›", face = face, fgcolor = color }
  end
end

function SettingRow:build()
  local face = Font:getFace("smallinfofont")
  local color = self.enabled and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_DARK_GRAY
  local inner = self.width - 2 * Size.padding.large
  local mark = self:markWidget(face, color)
  local mark_w = mark and mark:getSize().w + Size.padding.default or 0
  -- Beside a detail the value gets a fixed share; alone it takes what the label leaves.
  local value_w = self.detail and self.value and math.floor(inner * 0.3) or 0
  local label = TextWidget:new { text = self.label, face = face, bold = self.bold, fgcolor = color,
    max_width = self.detail and inner - mark_w - value_w or math.floor(inner * 0.6) }
  local left, right = label, HorizontalGroup:new { align = "center" }
  if self.detail then
    left = VerticalGroup:new { align = "left", label,
      TextWidget:new { text = self.detail, face = face, fgcolor = color, max_width = inner - mark_w - value_w } }
  end
  if self.value then
    table.insert(right, TextWidget:new { text = self.value, face = face, fgcolor = color,
      max_width = self.detail and value_w or inner - label:getSize().w - mark_w - Size.padding.large })
  end
  if mark then
    table.insert(right, HorizontalSpan:new { width = Size.padding.default })
    table.insert(right, mark)
  end
  local dimen = Geom:new { w = inner,
    h = math.max(self.compact and Size.item.height_default or Size.item.height_large,
      left:getSize().h + 2 * Size.padding.small) }
  self[1] = VerticalGroup:new {
    FrameContainer:new { bordersize = 0, padding = 0, padding_left = Size.padding.large,
      padding_right = Size.padding.large, OverlapGroup:new { dimen = dimen,
        LeftContainer:new { dimen = dimen, left }, RightContainer:new { dimen = dimen, right } } },
    LineWidget:new { dimen = Geom:new { w = self.width, h = Size.line.medium },
      background = Blitbuffer.COLOR_DARK_GRAY },
  }
end

-- Redraws the row in place when its value, check or enabled state changed.
function SettingRow:update(value, enabled, checked)
  if value == self.value and enabled == self.enabled and checked == self.checked then
    return
  end
  self.value, self.enabled, self.checked = value, enabled, checked
  self[1]:free()
  self:build()
  UIManager:setDirty(self.show_parent, "ui", self.dimen)
end

function SettingRow:onTap()
  if self.enabled and self.callback then
    self.callback(self)
    return true
  end
end

return SettingRow
