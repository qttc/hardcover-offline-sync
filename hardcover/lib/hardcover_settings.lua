local DocSettings = require("docsettings")
local KoreaderVersion = require("version")
local LuaSettings = require("luasettings")

local _t = require("hardcover/lib/table_util")
local Book = require("hardcover/lib/book")
local SETTING = require("hardcover/lib/constants/settings")

local LEGACY_MIGRATED = "legacy_links_migrated"

-- Opened on first use, not on book open.
local Store

local HardcoverSettings = {}
HardcoverSettings.__index = HardcoverSettings

function HardcoverSettings:new(path, ui)
  local o = setmetatable({ settings = LuaSettings:open(path), ui = ui }, self)

  if KoreaderVersion:getNormalizedCurrentVersion() < 202403010000
      and o.settings:readSetting(SETTING.COMPATIBILITY_MODE) == nil then
    o:updateSetting(SETTING.COMPATIBILITY_MODE, true)
  end

  return o
end

function HardcoverSettings:readSetting(key)
  return self.settings:readSetting(key)
end

function HardcoverSettings:updateSetting(key, value)
  self.settings:saveSetting(key, value)
  self.settings:flush()
end

function HardcoverSettings:compatibilityMode()
  return self.settings:readSetting(SETTING.COMPATIBILITY_MODE) == true
end

function HardcoverSettings:setMenuConfirm(status)
  self:updateSetting(SETTING.MENU_CONFIRMATION, status)
end

function HardcoverSettings:menuConfirm()
  return self.settings:readSetting(SETTING.MENU_CONFIRMATION) == true
end

function HardcoverSettings:store()
  if not Store then
    Store = require("hardcover/lib/store")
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

-- Store id of the book, created if missing. nil when the file has no md5 yet.
function HardcoverSettings:ensureBook(file)
  local book = bookFromDocSettings(file, self:docSettings(file))
  return book and self:store():upsertBook(book)
end

function HardcoverSettings:currentLink()
  local doc_settings = _t.dig(self.ui, "doc_settings")
  local md5 = doc_settings and doc_settings:readSetting("partial_md5_checksum")
  local store = md5 and self:store()
  local book = store and store:bookByMd5(md5)
  return book and store:activeLink(book.id)
end

function HardcoverSettings:bookLinked()
  return self:currentLink() ~= nil
end

function HardcoverSettings:getLinkedBookId()
  return _t.dig(self:currentLink(), "hc_book_id")
end

function HardcoverSettings:getLinkedEditionId()
  return _t.dig(self:currentLink(), "hc_edition_id")
end

function HardcoverSettings:pages()
  return _t.dig(self:currentLink(), "edition_pages")
end

-- Links of the upstream plugin lived in books[path]; they were confirmed by the user, so they stay confirmed.
function HardcoverSettings:migrateLegacyLinks(store)
  if store:meta(LEGACY_MIGRATED) then
    return
  end
  local books = self.settings:readSetting(SETTING.BOOKS) or {}
  store:transaction(function()
    for file, legacy in pairs(books) do
      local book = legacy.book_id and DocSettings:hasSidecarFile(file)
        and bookFromDocSettings(file, DocSettings:open(file))
      if book then
        local book_id = store:upsertBook(book)
        if not store:activeLink(book_id) then
          store:setLink(book_id, {
            hc_book_id = legacy.book_id,
            hc_edition_id = legacy.edition_id,
            edition_pages = legacy.pages,
            method = "legacy",
            confirmed = true,
          })
        end
      end
    end
    store:meta(LEGACY_MIGRATED, 1)
  end)
end

return HardcoverSettings
