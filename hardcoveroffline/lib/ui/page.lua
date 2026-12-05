local Blitbuffer = require("ffi/blitbuffer")
local ButtonTable = require("ui/widget/buttontable")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local InputContainer = require("ui/widget/container/inputcontainer")
local InputDialog = require("ui/widget/inputdialog")
local Menu = require("ui/widget/menu")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TitleBar = require("ui/widget/titlebar")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")

local _ = require("hardcoveroffline/lib/l10n")

local Screen = Device.screen

-- Black text with a face, grey small text without one.
local function paragraph(text, width, face, bold)
  return TextBoxWidget:new { text = text, width = width, bold = bold, face = Font:getFace(face or "x_smallinfofont"),
    fgcolor = face and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_DARK_GRAY }
end

-- Fullscreen frame shared by every screen of the wizard and the sync: title bar, body, buttons pinned to the bottom.
local Page = InputContainer:extend { covers_fullscreen = true }

function Page.contentWidth()
  return Screen:getWidth() - 2 * Size.padding.large
end

function Page:init()
  local width, height = Screen:getWidth(), Screen:getHeight()
  self.dimen = Geom:new { x = 0, y = 0, w = width, h = height }
  if Device:hasKeys() then
    self.key_events.Close = { { Device.input.group.Back } }
  end
  local title_bar = TitleBar:new { width = width, fullscreen = true, with_bottom_line = true, title = self.title,
    subtitle = self.subtitle, close_callback = function() self:onClose() end, show_parent = self }
  local body = VerticalGroup:new { align = "left" }
  for _i, widget in ipairs(self.body) do
    table.insert(body, widget)
    table.insert(body, VerticalSpan:new { width = Size.padding.large })
  end
  local padded = FrameContainer:new { bordersize = 0, padding = Size.padding.large, body }
  self.button_table = ButtonTable:new { width = width, buttons = self.buttons, zero_sep = true, show_parent = self }
  local filler = height - title_bar:getSize().h - padded:getSize().h - self.button_table:getSize().h
  self[1] = FrameContainer:new { bordersize = 0, padding = 0, background = Blitbuffer.COLOR_WHITE,
    VerticalGroup:new { title_bar, padded, VerticalSpan:new { width = math.max(0, filler) }, self.button_table } }
end

function Page:onClose()
  if self.close_callback then
    self.close_callback()
  else
    UIManager:close(self)
  end
  return true
end

function Page:onCloseWidget()
  self:free()
end

-- Changes text, enabled state or checkmark of a button in place and refreshes only its rectangle.
function Page:redrawButton(button, text, enabled)
  local region = button.dimen and button.dimen:copy()
  if text then
    button:setText(text, button.width)
  end
  if enabled ~= nil then
    button:enableDisable(enabled)
  end
  if button.checked_func then
    button.label_widget:setText(button:getDisplayText())
  end
  UIManager:setDirty(self, "ui", region)
end

local function askQuery(menu, query, on_search)
  local dialog
  dialog = InputDialog:new { title = _("Search on Hardcover"), input = query, buttons = { {
    { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
    { text = _("Search"), is_enter_default = true, callback = function()
      UIManager:close(dialog)
      -- on_search asks Hardcover: Trapper runs the request in a dismissable subprocess.
      Trapper:wrap(function() menu:switchItemTable(nil, on_search(dialog:getInputText())) end)
    end },
  } } }
  UIManager:show(dialog)
  dialog:onShowKeyboard()
end

-- Fullscreen list: a tap runs the item's callback with the menu; on_search adds a search button to the title bar.
function Page.list(o)
  local menu
  menu = Menu:new { title = o.title, subtitle = o.subtitle, item_table = o.items, is_borderless = true,
    is_popout = false, covers_fullscreen = true, width = Screen:getWidth(), height = Screen:getHeight(),
    title_bar_left_icon = o.on_search and "appbar.search", close_callback = o.close_callback,
    onLeftButtonTap = function() askQuery(menu, o.query, o.on_search) end,
    onMenuSelect = function(_, item)
      item.callback(menu)
      return true
    end }
  return menu
end

Page.paragraph = paragraph

return Page
