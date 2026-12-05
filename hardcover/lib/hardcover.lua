-- Book-level actions of the open document: linking and the local journal of status, rating and quotes.
local _ = require("gettext")
local logger = require("logger")
local util = require("util")

local UIManager = require("ui/uimanager")

local Api = require("hardcover/lib/hardcover_api")
local Book = require("hardcover/lib/book")
local User = require("hardcover/lib/user")

local Hardcover = {}
Hardcover.__index = Hardcover

function Hardcover:new(o)
  return setmetatable(o, self)
end

function Hardcover:showLinkBookDialog(force_search, link_callback)
  local search_value, books, err = self:findBookOptions(force_search)

  if err then
    logger.err(err)
    return
  end

  self.dialog_manager:buildSearchDialog(
    "Select book",
    books,
    {
      book_id = self.settings:getLinkedBookId()
    },
    function(book)
      self:linkBook(book)
      link_callback(book)
    end,
    function(search)
      self.dialog_manager:updateSearchResults(search)
      return true
    end,
    search_value
  )
end

-- A link chosen by hand is confirmed: unsent actions of the previous link move to it.
function Hardcover:linkBook(book)
  local store = self.settings:store()
  store:transaction(function()
    local book_id = self.settings:ensureBook(self.ui.document.file)
    if book_id then
      store:setLink(book_id, {
        hc_book_id = book.book_id,
        hc_edition_id = book.edition_id,
        edition_pages = book.pages,
        method = "manual",
        confirmed = true,
      })
    end
  end)
end

function Hardcover:findBookOptions(force_search)
  local props = self.ui.document:getProps()
  local identifiers = Book:parseIdentifiers(props.identifiers)
  local user_id = User:getId()

  if not force_search then
    local book_lookup = Api:findBookByIdentifiers(identifiers, user_id)
    if book_lookup then
      return nil, { book_lookup }
    end
  end

  local title = props.title
  if not title or title == "" then
    local _dir, path = util.splitFilePathName(self.ui.document.file)
    local filename, _suffix = util.splitFileNameSuffix(path)

    title = filename:gsub("_", " ")
  end
  local result, err = Api:findBooks(title, props.authors, user_id)
  return title, result, err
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
  return self:recordAction(file, {
    type = "status",
    key = ("status:1:%d"):format(status_id),
    payload = { status_id = status_id },
    source = source,
  }, "status", status_id)
end

function Hardcover:recordRating(rating)
  return self:recordAction(self.ui.document.file, {
    type = "rating",
    key = "rating",
    payload = { rating = rating },
    source = "user",
  }, "rating", rating)
end

function Hardcover:showJournalDialog(text, raw_page, event_type)
  local link = self.settings:currentLink()
  if not (link and link.confirmed == 1) then
    self.dialog_manager:showError(_("Link the book to Hardcover first"))
    return
  end

  local PageMapper = require("hardcover/lib/page_mapper")
  local JournalDialog = require("hardcover/lib/ui/journal_dialog")
  local sha2 = require("ffi/sha2")

  local file = self.ui.document.file
  local edition_pages = link.edition_pages
  local pct, page = PageMapper:new({ state = {}, ui = self.ui })
    :getRemotePagePercent(raw_page, self.ui.document:getPageCount(), edition_pages)

  local dialog
  dialog = JournalDialog:new {
    input = text,
    event_type = event_type,
    edition_id = link.hc_edition_id,
    edition_format = _("Linked edition"),
    page = page,
    pages = edition_pages,
    privacy_setting_id = tonumber(self.settings:store():meta("privacy")) or 1,
    select_edition_callback = function() end,
    save_dialog_callback = function(entry)
      local saved = self:recordAction(file, {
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
      if not saved then
        return false, _("Could not be saved")
      end
      UIManager:nextTick(function()
        UIManager:close(dialog)
      end)
      return true, _("Saved, will be sent with the next sync")
    end,
  }
  -- scroll to the bottom instead of overscroll displayed
  dialog._input_widget:scrollToBottom()
  UIManager:show(dialog)
  dialog:onShowKeyboard()
end

return Hardcover
