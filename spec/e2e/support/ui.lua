-- The real main.lua, wizard.lua, sync_progress.lua, the menu, the book page, the pending screen and the bookplate
-- parts (plate.lua, sync_result.lua) over inert widgets: every KOReader UI module is a stub whose methods do nothing
-- and whose new() returns the options table, so a test reads what a screen was given.
-- UIManager:show records the widgets in Ui.shown. Cards and pages are stubbed too: the wizard's choice of books and
-- the hand-over to sending are under test, not the drawing.
local UIManager = require("ui/uimanager")

local Ui = { shown = {} }

-- getSize answers an empty size: the screens lay their widgets out by it.
local inert = { __index = function(_, key)
  return key == "getSize" and function() return { w = 0, h = 0 } end or function() end
end }

local function stubModule()
  local module = setmetatable({}, inert)
  module.new = function(_, o) return setmetatable(o or {}, inert) end
  module.extend = function(_, o) return setmetatable(o or {}, { __index = module }) end
  return module
end

-- Modules that are not on the path (KOReader's) resolve to stubs while the UI loads.
local function stubSearcher()
  return function()
    return stubModule()
  end
end

local loaded
function Ui.load()
  if not loaded then
    local page = stubModule()
    page.fullWidth = function() return 1072 end
    page.contentWidth = page.fullWidth
    package.loaded["hardcoveroffline/lib/ui/page"] = page
    package.loaded["ffi/utf8proc"] = { uppercase_dumb = string.upper }
    package.loaded["hardcoveroffline/lib/ui/book_card"] = stubModule()
    local searchers = package.loaders or package.searchers
    table.insert(searchers, stubSearcher)
    local ok, err = pcall(function()
      loaded = {
        main = require("main"),
        wizard = require("hardcoveroffline/lib/ui/wizard"),
        sync_progress = require("hardcoveroffline/lib/ui/sync_progress"),
        menu = require("hardcoveroffline/lib/ui/hardcover_menu"),
        book_page = require("hardcoveroffline/lib/ui/book_page"),
        pending = require("hardcoveroffline/lib/ui/pending"),
        sign_in = require("hardcoveroffline/lib/ui/sign_in"),
        match_pickers = require("hardcoveroffline/lib/ui/match_pickers"),
      }
    end)
    table.remove(searchers)
    assert(ok, err)
    UIManager.show = function(_, widget) table.insert(Ui.shown, widget) end
  end
  Ui.shown = {}
  return loaded
end

-- The plugin instance as KOReader starts it, with Wi-Fi on and the given services behind the sync.
function Ui.app(services)
  local app = setmetatable({}, { __index = Ui.load().main })
  app.syncServices = function() return services end
  -- The open book's journal, with the settings and ui a test gives the app.
  app.hardcover = setmetatable({}, { __index = function(_, key)
    return rawget(app, key) or require("hardcoveroffline/lib/hardcover")[key]
  end })
  return app
end

-- The last shown widget with the field set, e.g. ok_callback of the confirm box.
function Ui.lastWith(field)
  for i = #Ui.shown, 1, -1 do
    if rawget(Ui.shown[i], field) ~= nil then
      return Ui.shown[i]
    end
  end
end

-- Every text a widget tree was given, in order: what a screen says, whatever widget holds it.
function Ui.texts(widget, found, seen)
  found, seen = found or {}, seen or {}
  if type(widget) ~= "table" or seen[widget] then
    return found
  end
  seen[widget] = true
  if type(rawget(widget, "text")) == "string" then
    table.insert(found, widget.text)
  end
  for _, child in pairs(widget) do
    Ui.texts(child, found, seen)
  end
  return found
end

return Ui
