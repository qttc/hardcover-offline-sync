local ConfirmBox = require("ui/widget/confirmbox")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local InfoMessage = require("ui/widget/infomessage")
local ProgressWidget = require("ui/widget/progresswidget")
local Device = require("device")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local T = require("ffi/util").template

local _ = require("hardcoveroffline/lib/l10n")
local Page = require("hardcoveroffline/lib/ui/page")

local Screen = Device.screen

local SyncProgress = {}
SyncProgress.__index = SyncProgress

function SyncProgress:new(o)
  return setmetatable(o or {}, self)
end

function SyncProgress:confirmAndRun()
  local records = self.planner:build().actions
  if records == 0 then
    UIManager:show(InfoMessage:new { text = _("Nothing to send: everything is already on Hardcover.") })
    return
  end
  UIManager:show(ConfirmBox:new {
    text = T(_("Hardcover: %1 %2. Send?\n\nYou can stop at any time."), _.plural(records, "%1 record", "%1 records"),
      _.plural(#self.store:pendingBooks(), "for %1 book", "for %1 books")),
    ok_text = _("Send"), cancel_text = _("Later"),
    ok_callback = function() self:run() end,
  })
end

function SyncProgress:switchTo(page)
  local old = self.page
  self.page = page
  UIManager:show(page, "full")
  if old then
    UIManager:close(old)
  end
end

function SyncProgress:run()
  local width = Page.contentWidth()
  self.head = TextWidget:new { text = _("Preparing to send…"), face = Font:getFace("tfont"), bold = true,
    max_width = width }
  self.bar = ProgressWidget:new { width = width, height = Screen:scaleBySize(14), percentage = 0,
    margin_h = 0, margin_v = 0 }
  self.current = TextWidget:new { text = " ", face = Font:getFace("cfont"), max_width = width }
  -- A frame records its painted position, so one region covers everything that changes on progress.
  self.live = FrameContainer:new { bordersize = 0, padding = 0, VerticalGroup:new { align = "left",
    self.head, self.bar, self.current } }
  self:switchTo(Page:new { title = _("Sending"), subtitle = _("Wi-Fi on"),
    body = { self.live, Page.paragraph(_("Unsent records stay in the journal until the next sync."), width) },
    buttons = { { { id = "stop", text = _("Stop"), callback = function() self:stop() end } } },
    close_callback = function() self:stop() end })
  self.engine:run(function(progress) self:onProgress(progress) end, function(result) self:onDone(result) end)
end

function SyncProgress:onProgress(progress)
  if not self.head then
    return
  end
  self.head:setText(T(_("%1 of %2"), progress.done, progress.total))
  self.bar:setPercentage(progress.total > 0 and progress.done / progress.total or 0)
  self.current:setText(progress.title or " ")
  UIManager:setDirty(self.page, "ui", self.live.dimen)
end

function SyncProgress:stop()
  if self.stopping then
    return
  end
  self.stopping = true
  self.engine:stop()
  self.page:redrawButton(self.page.button_table:getButtonById("stop"), _("Stopping…"), false)
end

local function resultText(result)
  local lines = {
    T(_("Sent: %1"), result.sent or 0),
    T(_("Skipped, already the same or newer on Hardcover: %1"), result.skipped or 0),
    T(_("Not sent, will go next time: %1"), result.failed or 0),
  }
  if result.interrupted then
    table.insert(lines, _("Sending stopped, the rest goes with the next sync."))
  end
  return table.concat(lines, "\n")
end

local function resultBody(result, width)
  local body = { Page.paragraph(resultText(result), width, "cfont") }
  local lines = {}
  for _i, err in ipairs(result.errors or {}) do
    table.insert(lines, err.title .. ": " .. err.message)
  end
  if #lines > 0 then
    table.insert(body, TextBoxWidget:new { text = table.concat(lines, "\n"), width = width,
      face = Font:getFace("x_smallinfofont"), height = math.floor(Screen:getHeight() / 2),
      height_overflow_show_ellipsis = true })
  end
  return body
end

function SyncProgress:onDone(result)
  local attention = #self.store:attention()
  local row = { { text = _("Close"), callback = function() self:close() end } }
  if attention > 0 then
    table.insert(row, { text = T(_("Needs attention (%1)"), attention), callback = function()
      self:close()
      require("hardcoveroffline/lib/ui/attention"):new { store = self.store, matcher = self.matcher,
        planner = self.planner, engine = self.engine }:show()
    end })
  end
  self:switchTo(Page:new { title = _("Sync"), subtitle = os.date("%d.%m, %H:%M"), buttons = { row },
    close_callback = function() self:close() end, body = resultBody(result, Page.contentWidth()) })
end

function SyncProgress:close()
  local page = self.page
  self.page, self.live, self.head, self.bar, self.current = nil, nil, nil, nil, nil
  if page then
    UIManager:close(page)
  end
end

return SyncProgress
