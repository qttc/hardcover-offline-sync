local DocSettings = require("docsettings")
local DataStorage = require("datastorage")
local LuaSettings = require("luasettings")

local _t = require("hardcoveroffline/lib/table_util")
local Book = require("hardcoveroffline/lib/book")
local SETTING = require("hardcoveroffline/lib/constants/settings")

local LEGACY_MIGRATED = "legacy_links_migrated"

-- Opened on first use, not on book open.
local Store

local HardcoverSettings = {}
HardcoverSettings.__index = HardcoverSettings

function HardcoverSettings:new(path, ui)
  return setmetatable({ settings = LuaSettings:open(path), ui = ui }, self)
end

function HardcoverSettings:readSetting(key)
  return self.settings:readSetting(key)
end

function HardcoverSettings:updateSetting(key, value)
  self.settings:saveSetting(key, value)
  self.settings:flush()
end

function HardcoverSettings:setMenuConfirm(status)
  self:updateSetting(SETTING.MENU_CONFIRMATION, status)
end

function HardcoverSettings:menuConfirm()
  return self.settings:readSetting(SETTING.MENU_CONFIRMATION) == true
end

function HardcoverSettings:store()
  if not Store then
    Store = require("hardcoveroffline/lib/store")
    self:migrateLegacyLinks(Store)
  end
  return Store
end

-- The open book's sidecar may not be flushed yet, so its settings come from the reader.
function HardcoverSettings:docSettings(file)
  if file and _t.dig(self.ui, "document", "file") == file then
    return self.ui.doc_settings
  end
  if file and DocSettings:hasSidecarFile(file) then
    return DocSettings:open(file)
  end
end

local function bookFromDocSettings(file, doc_settings)
  local md5 = doc_settings and doc_settings:readSetting("partial_md5_checksum")
  if not md5 then
    return
  end
  local props = doc_settings:readSetting("doc_props") or {}
  local identifiers = Book:parseIdentifiers(props.identifiers)
  return {
    md5 = md5,
    source = "ko",
    title = props.title,
    authors = props.authors,
    isbn = identifiers.isbn_13 or identifiers.isbn_10,
    file_path = file,
  }
end

-- Store id of the book, created if missing. nil when the file has no md5 yet. The book page and waiting to send ask
-- on every open: an unchanged book is not written again, an upsert is a commit on the reader's flash.
function HardcoverSettings:ensureBook(file)
  local book = bookFromDocSettings(file, self:docSettings(file))
  local stored = book and self:store():bookByMd5(book.md5)
  if stored and stored.title == book.title and stored.authors == book.authors and stored.file_path == file
    and (not book.isbn or stored.isbn == book.isbn) then
    return stored.id
  end
  return book and self:store():upsertBook(book)
end

function HardcoverSettings:currentLink()
  local doc_settings = _t.dig(self.ui, "doc_settings")
  local md5 = doc_settings and doc_settings:readSetting("partial_md5_checksum")
  local store = md5 and self:store()
  local book = store and store:bookByMd5(md5)
  return book and store:activeLink(book.id)
end

-- Links of the upstream plugin lived in books[path] of its own settings file, read here and never written.
-- They were confirmed by the user, so they stay confirmed, except where its auto-link put two files on one
-- Hardcover book: those wait for the user. Duplicates count every legacy entry, a missing sibling file included.
function HardcoverSettings:migrateLegacyLinks(store)
  if store:meta(LEGACY_MIGRATED) then
    return
  end
  local legacy_path = ("%s/%s"):format(DataStorage:getSettingsDir(), "hardcoversync_settings.lua")
  local books = LuaSettings:open(legacy_path):readSetting(SETTING.BOOKS) or {}
  local entries, count = {}, {}
  for file, legacy in pairs(books) do
    if legacy.book_id then
      count[legacy.book_id] = (count[legacy.book_id] or 0) + 1
      local book = DocSettings:hasSidecarFile(file) and bookFromDocSettings(file, DocSettings:open(file))
      if book then
        table.insert(entries, { book = book, legacy = legacy })
      end
    end
  end
  store:transaction(function()
    for _, entry in ipairs(entries) do
      self:migrateLegacyLink(store, entry.book, entry.legacy, count[entry.legacy.book_id] == 1)
    end
    store:meta(LEGACY_MIGRATED, 1)
  end)
end

function HardcoverSettings:migrateLegacyLink(store, book, legacy, unique)
  local book_id = store:upsertBook(book)
  if store:activeLink(book_id) then
    return
  end
  store:setLink(book_id, {
    hc_book_id = legacy.book_id,
    hc_edition_id = legacy.edition_id,
    edition_pages = legacy.pages,
    method = "legacy",
    confirmed = unique,
    title = legacy.title,
    edition_label = legacy.edition_format,
  })
  if not unique then
    store:savePlanItem({ book_id = book_id, state = "needs_confirm",
      suggest_reason = require("hardcoveroffline/lib/sync/planner").DUPLICATE_REASON })
  end
end

return HardcoverSettings
