-- Book-level actions of the open document: the local journal of status, rating and quotes.
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")

local _ = require("hardcoveroffline/lib/l10n")
local FINISHED = require("hardcoveroffline/lib/constants/hardcover").STATUS.FINISHED

local Hardcover = {}
Hardcover.__index = Hardcover

function Hardcover:new(o)
  return setmetatable(o, self)
end

-- Without a confirmed link the action has nowhere to go: status and rating wait in plan_item for the wizard.
-- Returns true when something was saved.
function Hardcover:recordAction(file, action, plan_field, plan_value)
  local store = self.settings:store()
  local saved = false
  store:transaction(function()
    local book_id = self.settings:ensureBook(file)
    local link = book_id and store:activeLink(book_id)
    if link and link.confirmed == 1 then
      action.book_id, action.link_id, action.occurred_at = book_id, link.id, os.time()
      store:upsertAction(action)
      saved = true
    elseif book_id and plan_field then
      local item = store:planItem(book_id) or { book_id = book_id }
      item[plan_field] = plan_value
      if item.daily ~= nil then
        item.daily = item.daily == 1 -- planItem returns 0/1, savePlanItem expects a boolean
      end
      store:savePlanItem(item)
      saved = true
    end
  end)
  return saved
end

function Hardcover:recordStatus(file, status_id, source)
  local saved = self:recordAction(file, {
    type = "status",
    key = "status:1",
    payload = { status_id = status_id },
    source = source,
  }, "status", status_id)
  if saved and status_id == FINISHED then
    self.settings:store():meta("sync_snoozed_until", 0) -- «Not now» was about the reading before the finish
  end
  return saved
end

function Hardcover:recordRating(rating)
  return self:recordAction(self.ui.document.file, {
    type = "rating",
    key = "rating",
    payload = { rating = rating },
    source = "user",
  }, "rating", rating)
end

-- The entry is kept as a share of the book: the page it maps to is computed when it is sent.
function Hardcover:recordJournalEntry(file, entry, pct, edition_pages)
  local sha2 = require("ffi/sha2")
  return self:recordAction(file, {
    type = entry.event_type,
    key = entry.event_type .. ":" .. sha2.md5(entry.text .. "|" .. entry.page),
    payload = {
      entry = entry.text,
      pct = edition_pages and entry.page / edition_pages or pct,
      page = entry.page,
      privacy = entry.privacy_setting_id,
      tags = entry.tags,
      hidden_tags = entry.hidden_tags,
    },
    source = "user",
  })
end

function Hardcover:showJournalDialog(text, raw_page, event_type)
  local link = self.settings:currentLink()
  if not (link and link.confirmed == 1) then
    UIManager:show(InfoMessage:new { text = _("Link the book to Hardcover first"), icon = "notice-warning",
      timeout = 2 })
    return
  end
  local PageMapper = require("hardcoveroffline/lib/page_mapper")
  local JournalDialog = require("hardcoveroffline/lib/ui/journal_dialog")
  local file, edition_pages = self.ui.document.file, link.edition_pages
  local pct, page = PageMapper:new({ state = {}, ui = self.ui })
    :getRemotePagePercent(raw_page, self.ui.document:getPageCount(), edition_pages)
  local dialog
  dialog = JournalDialog:new {
    input = text,
    event_type = event_type,
    edition_id = link.hc_edition_id,
    page = page,
    pages = edition_pages,
    privacy_setting_id = tonumber(self.settings:store():meta("privacy")) or 1,
    save_dialog_callback = function(entry)
      if not self:recordJournalEntry(file, entry, pct, edition_pages) then
        return false, _("Not saved")
      end
      UIManager:nextTick(function() UIManager:close(dialog) end)
      return true, _("Saved, will be sent with the next sync")
    end,
  }
  -- scroll to the bottom instead of overscroll displayed
  dialog._input_widget:scrollToBottom()
  UIManager:show(dialog)
  dialog:onShowKeyboard()
end

return Hardcover
