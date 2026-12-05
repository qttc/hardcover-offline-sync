local Button = require("ui/widget/button")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputDialog = require("ui/widget/inputdialog")
local InputText = require("ui/widget/inputtext")
local Size = require("ui/size")
local SpinWidget = require("ui/widget/spinwidget")
local TextWidget = require("ui/widget/textwidget")
local ToggleSwitch = require("ui/widget/toggleswitch")
local UIManager = require("ui/uimanager")
local T = require("ffi/util").template

local _ = require("hardcoveroffline/lib/l10n")

local JOURNAL_NOTE = "note"
local JOURNAL_QUOTE = "quote"

local JournalDialog = InputDialog:extend {
  allow_newline = true,
  results = {},
  title = _("New journal entry"),
  padding = 10,

  event_type = JOURNAL_NOTE,
  pages = nil,
  page = nil,
  edition_id = nil,
  tags = {},
  hidden_tags = {},
  privacy_setting_id = 1,
}

local function comma_split(text)
  local result = {}
  for str in string.gmatch(text, "([^,]+)") do
    local trimmed = str:match("^%s*(.-)%s*$")
    if trimmed ~= "" then
      table.insert(result, trimmed)
    end
  end

  return result
end

function JournalDialog:init()
  -- The page mapper returns only a percent past the last mapped page: such a quote sits on the last page.
  self.page = self.page or self.pages or 0
  self:setModified()
  self.save_callback = function()
    return self.save_dialog_callback({
      book_id = self.book_id,
      edition_id = self.edition_id,
      text = self.note_input:getText(),
      page = self.page,
      pages = self.pages,
      event_type = self.event_type,
      privacy_setting_id = self.privacy_setting_id,
      tags = comma_split(self.tag_field.text),
      hidden_tags = comma_split(self.hidden_tag_field.text)
    })
  end

  InputDialog.init(self)
  self.note_input = self._input_widget
  self.tag_field = self:tagField(self.tags, _("Tags (comma separated)"))
  self.hidden_tag_field = self:tagField(self.hidden_tags, _("Hidden tags (comma separated)"))

  self:addWidget(self:typeSwitch())
  self:addWidget(self:pageRow())
  self:addWidget(self:privacyRow())
  self:addWidget(self.tag_field)
  self:addWidget(self.hidden_tag_field)
end

function JournalDialog:typeSwitch()
  local journal_type = ToggleSwitch:new {
    width = self.width - 30,
    margin = 10,
    margin_bottom = 20,
    alternate = false,
    toggle = { _("Note"), _("Quote") },
    values = { JOURNAL_NOTE, JOURNAL_QUOTE },
    config = self,
    callback = function(position)
      self.event_type = position == 1 and JOURNAL_NOTE or JOURNAL_QUOTE
    end
  }
  journal_type:setPosition(self.event_type == JOURNAL_NOTE and 1 or 2)
  return journal_type
end

function JournalDialog:privacyRow()
  local privacy_label = TextWidget:new {
    text = _("Privacy:") .. " ",
    face = Font:getFace("cfont", 16)
  }
  local privacy_switch = ToggleSwitch:new {
    width = self.width - 40 - privacy_label:getWidth(),
    toggle = { _("Public"), _("Followers"), _("Private") },
    values = { 1, 2, 3 },
    alternate = false,
    config = self,
    callback = function(position)
      self.privacy_setting_id = position
    end
  }
  privacy_switch:setPosition(self.privacy_setting_id)
  return HorizontalGroup:new { privacy_label, HorizontalSpan:new { width = 10 }, privacy_switch }
end

function JournalDialog:tagField(tags, hint)
  return InputText:new {
    width = self.width - Size.padding.default - Size.border.inputtext - 30,
    input = table.concat(tags, ", "),
    focused = false,
    show_parent = self,
    parent = self,
    hint = hint,
    face = Font:getFace("cfont", 16),
  }
end

function JournalDialog:pageText()
  return T(_("page %1 of %2"), self.page, self.pages or "?")
end

function JournalDialog:pageRow()
  self.page_button = Button:new {
    text = self:pageText(),
    width = self.width - 40,
    text_font_size = 16,
    bordersize = Size.border.thin,
    callback = function()
      self:onCloseKeyboard()
      UIManager:show(SpinWidget:new {
        value = self.page,
        value_min = 0,
        value_max = self.pages or 9999,
        value_step = 1,
        value_hold_step = 20,
        ok_text = _("Set page"),
        title_text = _("Set current page"),
        callback = function(spin)
          self.page = spin.value
          self.page_button:setText(self:pageText(), self.page_button.width)
        end
      })
    end
  }
  return FrameContainer:new { padding_top = 10, padding_bottom = 8, bordersize = 0, self.page_button }
end

function JournalDialog:onConfigChoose(values, name, event, args, position)
  UIManager:tickAfterNext(function()
    -- TODO regional refresh
    UIManager:setDirty(self.dialog, "ui")
  end)
end

function JournalDialog:setModified()
  if self.input then
    self._text_modified = true
    if self.button_table then
      self.button_table:getButtonById("save"):enable()
      self:refreshButtons()
    end
  end
end

-- copied from MultiInputDialog.lua
function JournalDialog:onSwitchFocus(inputbox)
  -- unfocus current inputbox
  self._input_widget:unfocus()
  -- and close its existing keyboard (via InputDialog's thin wrapper around _input_widget's own method)
  self:onCloseKeyboard()

  UIManager:setDirty(nil, function()
    return "ui", self.dialog_frame.dimen
  end)

  -- focus new inputbox
  self._input_widget = inputbox
  self._input_widget:focus()
  self.focused_field_idx = inputbox.idx

  if (Device:hasKeyboard() or Device:hasScreenKB()) and G_reader_settings:isFalse("virtual_keyboard_enabled") then
    -- do not load virtual keyboard when user is hiding it.
    return
  end
  -- Otherwise make sure we have a (new) visible keyboard
  self:onShowKeyboard()
end

return JournalDialog
