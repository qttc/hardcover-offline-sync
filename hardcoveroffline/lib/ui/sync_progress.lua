local ConfirmBox = require("ui/widget/confirmbox")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local InfoMessage = require("ui/widget/infomessage")
local ProgressWidget = require("ui/widget/progresswidget")
local Device = require("device")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local T = require("ffi/util").template

local AutoWifi = require("hardcoveroffline/lib/auto_wifi")
local _ = require("hardcoveroffline/lib/l10n")
local Page = require("hardcoveroffline/lib/ui/page")

local Screen = Device.screen

local SyncProgress = {}
SyncProgress.__index = SyncProgress

function SyncProgress:new(o)
  return setmetatable(o or {}, self)
end

-- A failed shelf read stops the sync: sending without the reconcile could overwrite newer state on Hardcover.
function SyncProgress.showError(err)
  AutoWifi.release()
  local detail = type(err) == "table" and (err.errors and err.errors[1] and err.errors[1].message or err.message)
  UIManager:show(InfoMessage:new { icon = "notice-warning",
    text = T(_("Could not read your shelf on Hardcover, nothing was sent: %1"), detail or _("No connection")) })
end

-- opts.agreed: the user said yes before the plan, no second ask.
-- Building reads the shelf on Hardcover, so it runs inside Trapper.
function SyncProgress:confirmAndRun(opts)
  opts = opts or {}
  Trapper:wrap(function()
    -- A plan built moments ago with no decision since (the wizard found nothing new) is reused: one shelf read less.
    local Planner = require("hardcoveroffline/lib/sync/planner")
    if not (opts.reuse_fresh and Planner.shelfFresh()) then
      local summary, err = self.planner:build()
      if not summary then
        return SyncProgress.showError(err)
      end
    end
    self:confirm(opts.agreed)
  end)
end

function SyncProgress:confirm(agreed)
  local records = self.store:pendingCount()
  if records == 0 then
    AutoWifi.release()
    UIManager:show(InfoMessage:new { text = _("Nothing to send: everything is already on Hardcover.") })
    return
  elseif agreed then
    return self:run()
  end
  UIManager:show(ConfirmBox:new {
    text = T(_("Hardcover: %1 %2. Send?\n\nYou can stop at any time."), _.plural(records, "%1 record", "%1 records"),
      _.plural(#self.store:pendingBooks(), "for %1 book", "for %1 books")),
    ok_text = _("Send"), cancel_text = _("Later"),
    ok_callback = function() self:run() end,
    cancel_callback = AutoWifi.release,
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
  -- engine:stop() finishes the run synchronously and onDone replaces the page: the button is redrawn first.
  local button = self.page and self.page.button_table:getButtonById("stop")
  if button then
    self.page:redrawButton(button, _("Stopping…"), false)
  end
  self.engine:stop()
end

-- Only the lines that say something: a count of 0 is left out.
local function resultText(result, wifi_off)
  local lines = { T(_("Sent: %1"), result.sent or 0) }
  if (result.skipped or 0) > 0 then
    table.insert(lines, T(_("Skipped, already the same or newer on Hardcover: %1"), result.skipped))
  end
  if (result.failed or 0) > 0 then
    table.insert(lines, T(_("Not sent, will go next time: %1"), result.failed))
  end
  if (result.flat or 0) > 0 then
    table.insert(lines, _.plural(result.flat, "%1 day without a new page", "%1 days without a new page"))
  end
  if result.interrupted then
    table.insert(lines, _("Sending stopped, the rest goes with the next sync."))
  end
  if wifi_off then
    table.insert(lines, _("Wi-Fi was turned on for the sync and is off again."))
  end
  return table.concat(lines, "\n")
end

local function resultBody(result, width, wifi_off)
  local body = { Page.paragraph(resultText(result, wifi_off), width, "cfont") }
  local lines = {}
  for _i, err in ipairs(result.errors or {}) do
    table.insert(lines, err.title .. ": " .. err.message)
  end
  if #lines > 0 then
    table.insert(body, TextBoxWidget:new { text = table.concat(lines, "\n"), width = width,
      face = Font:getFace("smallinfofont"), height = math.floor(Screen:getHeight() / 2),
      height_overflow_show_ellipsis = true })
  end
  return body
end

function SyncProgress:onDone(result)
  local wifi_off = AutoWifi.release()
  local attention = #self.store:attention()
  local row = { { text = _("Close"), callback = function() self:close() end } }
  if attention > 0 then
    table.insert(row, { text = T(_("Needs attention (%1)"), attention), callback = function()
      self:close()
      require("hardcoveroffline/lib/ui/attention"):new { store = self.store, matcher = self.matcher,
        planner = self.planner, engine = self.engine }:show()
    end })
  end
  self:switchTo(Page:new { title = _("Sync"), subtitle = _.date(os.time()) .. ", " .. os.date("%H:%M"),
    buttons = { row }, close_callback = function() self:close() end, body = resultBody(result, Page.contentWidth(), wifi_off) })
end

function SyncProgress:close()
  local page = self.page
  self.page, self.live, self.head, self.bar, self.current = nil, nil, nil, nil, nil
  if page then
    UIManager:close(page, "full")
  end
end

return SyncProgress
