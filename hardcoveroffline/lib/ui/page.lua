local Blitbuffer = require("ffi/blitbuffer")
local ButtonTable = require("ui/widget/buttontable")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local InputContainer = require("ui/widget/container/inputcontainer")
local InputDialog = require("ui/widget/inputdialog")
local Menu = require("ui/widget/menu")
local ScrollableContainer = require("ui/widget/container/scrollablecontainer")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TitleBar = require("ui/widget/titlebar")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")

local _ = require("hardcoveroffline/lib/l10n")

local Screen = Device.screen

-- Black text in KOReader's menu face: grey small type is unreadable on e-ink.
local function paragraph(text, width, face, bold)
  return TextBoxWidget:new { text = text, width = width, bold = bold, face = Font:getFace(face or "smallinfofont") }
end

-- Fullscreen frame shared by every screen of the wizard and the sync: title bar, body, buttons pinned to the bottom.
-- A body of full-width rows sets padding and spacing to 0.
local Page = InputContainer:extend { covers_fullscreen = true, padding = Size.padding.large,
  spacing = Size.padding.large }

-- Leaves room for the scroll bar, so the same widgets fit whether the body scrolls or not.
function Page.contentWidth()
  return Page.fullWidth() - 2 * Size.padding.large
end

function Page.fullWidth()
  return Screen:getWidth() - ScrollableContainer:getScrollbarWidth()
end

function Page:init()
  local width, height = Screen:getWidth(), Screen:getHeight()
  self.dimen = Geom:new { x = 0, y = 0, w = width, h = height }
  if Device:hasKeys() then
    self.key_events.Close = { { Device.input.group.Back } }
  end
  local title_bar = TitleBar:new { width = width, fullscreen = true, with_bottom_line = true, title = self.title,
    subtitle = self.subtitle, subtitle_face = Font:getFace("smallinfofont"), align = self.title_align,
    close_callback = function() self:onClose() end, show_parent = self }
  local body = self:bodyGroup()
  self.button_table = self:buttonTable(width)
  -- The buttons stay pinned to the bottom: a body taller than the space left scrolls instead of pushing them off.
  -- The footer sits on the bottom of the body, or at the end of the scrolled body when there is no room for it.
  local room = height - title_bar:getSize().h - self.button_table:getSize().h
  local footer = self.footer and FrameContainer:new { bordersize = 0, padding = self.padding, padding_top = 0,
    self.footer }
  local column = VerticalGroup:new { title_bar }
  if footer and body:getSize().h + 2 * self.padding + footer:getSize().h > room then
    table.insert(body, self.footer)
    body:resetLayout()
    footer = nil
  end
  local padded = FrameContainer:new { bordersize = 0, padding = self.padding, body }
  if padded:getSize().h > room then
    self.cropping_widget = ScrollableContainer:new { dimen = Geom:new { w = width, h = room }, show_parent = self,
      padded }
    table.insert(column, self.cropping_widget)
  else
    table.insert(column, padded)
    table.insert(column, VerticalSpan:new { width = room - padded:getSize().h - (footer and footer:getSize().h or 0) })
    if footer then
      table.insert(column, footer)
    end
  end
  table.insert(column, self.button_table)
  self[1] = FrameContainer:new { bordersize = 0, padding = 0, background = Blitbuffer.COLOR_WHITE, column }
end

function Page:bodyGroup()
  local body = VerticalGroup:new { align = "left" }
  for _i, widget in ipairs(self.body) do
    table.insert(body, widget)
    if self.spacing > 0 then
      table.insert(body, VerticalSpan:new { width = self.spacing })
    end
  end
  return body
end

-- ButtonTable has no filled button: the primary one gets an inverted frame, white text on black.
function Page:buttonTable(width)
  for _i, row in ipairs(self.buttons) do
    for _j, button in ipairs(row) do
      button.id = button.id or (button.primary and button.enabled ~= false and "primary" or nil)
    end
  end
  local button_table = ButtonTable:new { width = width, buttons = self.buttons, zero_sep = true, show_parent = self }
  local primary = button_table:getButtonById("primary")
  if primary then
    primary.frame.invert = true
  end
  return button_table
end

function Page:onClose()
  if self.close_callback then
    self.close_callback()
  else
    UIManager:close(self, "full") -- e-ink: without a refresh type the screen under it is not redrawn
  end
  return true
end

function Page:onCloseWidget()
  self:free()
end

-- For a page whose init reads its data: builds it again in place.
function Page:rebuild()
  self:free()
  self:init()
  UIManager:setDirty(self, "ui")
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

local askQuery

-- The search entry heads the list: the title bar icon alone is hard to see on e-ink.
local function withSearchRow(menu, items, query, on_search)
  local rows = { { text = _("Search on Hardcover…"), bold = true, callback = function()
    askQuery(menu, query, on_search)
  end } }
  for _i, item in ipairs(items) do
    table.insert(rows, item)
  end
  return rows
end

askQuery = function(menu, query, on_search)
  local dialog
  dialog = InputDialog:new { title = _("Search on Hardcover"), input = query, buttons = { {
    { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
    { text = _("Search"), is_enter_default = true, callback = function()
      UIManager:close(dialog)
      -- on_search asks Hardcover: Trapper runs the request in a dismissable subprocess.
      local text = dialog:getInputText()
      Trapper:wrap(function() menu:switchItemTable(nil, withSearchRow(menu, on_search(text), text, on_search)) end)
    end },
  } } }
  UIManager:show(dialog)
  dialog:onShowKeyboard()
end

-- Fullscreen list: a tap runs the item's callback with the menu, a row without one only informs. on_search adds a
-- search row on top (and the title bar icon). A short list gets fewer, taller rows (Menu sizes its font by rows per
-- page); a long one keeps the user's rows-per-page setting.
function Page.list(o)
  local menu
  local rows = #o.items + (o.on_search and 1 or 0)
  menu = Menu:new { title = o.title, subtitle = o.subtitle, item_table = o.items, is_borderless = true,
    items_per_page = rows <= 11 and math.max(rows, 6) or nil,
    is_popout = false, covers_fullscreen = true, width = Screen:getWidth(), height = Screen:getHeight(),
    title_bar_left_icon = o.on_search and "appbar.search", close_callback = o.close_callback,
    onLeftButtonTap = function() askQuery(menu, o.query, o.on_search) end,
    onMenuSelect = function(_, item)
      if item.callback then
        item.callback(menu)
      end
      return true
    end }
  if o.on_search then
    menu:switchItemTable(nil, withSearchRow(menu, o.items, o.query, o.on_search))
  end
  return menu
end

Page.paragraph = paragraph

return Page
