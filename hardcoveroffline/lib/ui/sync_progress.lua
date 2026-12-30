local ConfirmBox = require("ui/widget/confirmbox")
local FrameContainer = require("ui/widget/container/framecontainer")
local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local T = require("ffi/util").template

local AutoWifi = require("hardcoveroffline/lib/auto_wifi")
local _ = require("hardcoveroffline/lib/l10n")
local Plate = require("hardcoveroffline/lib/ui/plate")
local SyncResult = require("hardcoveroffline/lib/ui/sync_result")

local SyncProgress = {}
SyncProgress.__index = SyncProgress

function SyncProgress:new(o)
  return setmetatable(o or {}, self)
end

-- A sync screen of its own for the services ({ store, planner, engine, matcher }) of another screen: new() would
-- turn that screen's own table into this one.
function SyncProgress.from(services)
  return SyncProgress:new { store = services.store, planner = services.planner, engine = services.engine,
    matcher = services.matcher }
end

-- A failed shelf read stops the sync: sending without the reconcile could overwrite newer state on Hardcover.
function SyncProgress.showError(err)
  AutoWifi.release()
  local detail = type(err) == "table" and (err.errors and err.errors[1] and err.errors[1].message or err.message)
  UIManager:show(InfoMessage:new { icon = "notice-warning",
    text = T(_("Could not read your shelf on Hardcover, nothing was sent: %1"), detail or _("No connection")) })
end

-- opts.agreed: the user said yes before the plan, no second ask.
-- The connection may be gone by now: the wizard's cards take minutes, and the sync result opens Needs attention
-- after Wi-Fi went off.
function SyncProgress:confirmAndRun(opts)
  AutoWifi.whenConnected(function()
    Trapper:wrap(function() self:buildAndConfirm(opts or {}) end)
  end)
end

-- Building reads the shelf on Hardcover, so it runs inside Trapper.
function SyncProgress:buildAndConfirm(opts)
  -- A plan built moments ago with no decision since (the wizard found nothing new) is reused: one shelf read less.
  local Planner = require("hardcoveroffline/lib/sync/planner")
  if not (opts.reuse_fresh and Planner.shelfFresh()) then
    local info = InfoMessage:new { text = _("Preparing to send…") }
    UIManager:show(info)
    UIManager:forceRePaint()
    local summary, err = self.planner:build()
    UIManager:close(info)
    if not summary then
      return SyncProgress.showError(err)
    end
  end
  self:confirm(opts.agreed)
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
  local waiting = require("hardcoveroffline/lib/ui/hardcover_menu").waitingValue(self.store)
  UIManager:show(ConfirmBox:new {
    text = T(_("Hardcover: %1 waiting to send. Send?\n\nYou can stop at any time."), waiting or _("changes")),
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

-- Bookplate look (design/mockups/sync-result.html): «Book 3 of 6» over a bar of all the records, the book now
-- going in italic. Only the frame around them is redrawn; its parts keep their height, so nothing moves.
function SyncProgress:liveGroup(book, title, pct)
  local width = Plate.width()
  return VerticalGroup:new {
    Plate.text(book and T(_("Book %1 of %2"), book, self.books) or _("Preparing to send…"), 34, width, nil, "center",
      Plate.scaled(52)),
    Plate.space(16), Plate.bar(pct, nil, width), Plate.space(10),
    Plate.text(title or " ", 18, width, "italic", "center", Plate.scaled(28)),
  }
end

function SyncProgress:run()
  local width = Plate.width()
  self.books, self.seen, self.seen_count = #self.store:pendingSummary().books, {}, 0
  self.live = FrameContainer:new { bordersize = 0, padding = 0, self:liveGroup(nil, nil, 0) }
  self:switchTo(Plate.page { title = _("Sending"), subtitle = _("Wi-Fi on"),
    body = { Plate.kicker(_("Hardcover · sending"), width), Plate.space(10), self.live },
    footer = Plate.footer({ _("If the connection drops, nothing is lost: the rest goes next time.") }, width),
    buttons = { { { id = "stop", text = _("Stop"), callback = function() self:stop() end } } },
    close_callback = function() self:stop() end })
  self.engine:run(function(progress) self:onProgress(progress) end, function(result) self:onDone(result) end)
end

function SyncProgress:onProgress(progress)
  if not self.live then
    return
  end
  if progress.book_id and not self.seen[progress.book_id] then
    self.seen[progress.book_id], self.seen_count = true, self.seen_count + 1
  end
  local book = math.max(1, math.min(self.seen_count, self.books))
  self.live[1]:free()
  self.live[1] = self:liveGroup(book, progress.title, progress.total > 0 and progress.done / progress.total or 0)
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

function SyncProgress:onDone(result)
  local wifi = AutoWifi.release() and "off" or NetworkMgr:isConnected() and "on" or nil
  self:switchTo(SyncResult.page { store = self.store, result = result, wifi = wifi, stopped = self.stopping,
    on_close = function() self:close() end,
    on_attention = function()
      self:close()
      require("hardcoveroffline/lib/ui/attention"):new { store = self.store, matcher = self.matcher,
        planner = self.planner, engine = self.engine }:show()
    end })
end

function SyncProgress:close()
  local page = self.page
  self.page, self.live = nil, nil
  if page then
    UIManager:close(page, "full")
  end
end

return SyncProgress
