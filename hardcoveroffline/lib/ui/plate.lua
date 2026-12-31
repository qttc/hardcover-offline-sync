local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local OverlapGroup = require("ui/widget/overlapgroup")
local RightContainer = require("ui/widget/container/rightcontainer")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local Utf8Proc = require("ffi/utf8proc")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")

local _ = require("hardcoveroffline/lib/l10n")
local Page = require("hardcoveroffline/lib/ui/page")

local Screen = Device.screen

-- The bookplate look of the reading screens (design/mockups/sync-result.html, bookplate.html): spaced kicker,
-- serif headline, diamond rule, numbered rows, tally, bar with a tick, italic footer. Sizes are KOReader font
-- units: the mockups are drawn at half the 1072 px width, a CSS px there is about 1.1 unit here.
local Plate = {}

local SERIF, ITALIC, SANS = "NotoSerif-Regular.ttf", "NotoSerif-Italic.ttf", "NotoSans-Regular.ttf"
local INK, RULE = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_LIGHT_GRAY
local THIN_SPACE = "\xE2\x80\x89"

local function scaled(units)
  return Screen:scaleBySize(units)
end

-- A missing font file falls back to KOReader's UI font instead of failing the screen.
local function face(file, size)
  return Font:getFace(file, size) or Font:getFace("cfont", size)
end

local function vspan(units)
  return VerticalSpan:new { width = scaled(units) }
end

Plate.space, Plate.scaled = vspan, scaled

local function line(width)
  return LineWidget:new { dimen = Geom:new { w = width, h = scaled(1) }, background = RULE }
end

local function centered(widget, width)
  return CenterContainer:new { dimen = Geom:new { w = width, h = widget:getSize().h }, widget }
end

-- TextWidget has no letter spacing: a thin space between the letters stands in for it.
function Plate.caps(text)
  return (Utf8Proc.uppercase_dumb(text):gsub("([%z\1-\127\194-\244][\128-\191]*)", "%1" .. THIN_SPACE)
    :gsub(THIN_SPACE .. "$", ""))
end

-- style: "bold", "italic" or nil; align: "left" (default), "center" or "right". Wraps when longer than width;
-- height cuts the text at whole lines with an ellipsis.
function Plate.text(text, size, width, style, align, height)
  return TextBoxWidget:new { text = text, width = width, alignment = align or "left", bold = style == "bold",
    face = face(style == "italic" and ITALIC or SERIF, size), fgcolor = INK, height = height,
    height_adjust = height ~= nil, height_overflow_show_ellipsis = height ~= nil }
end

function Plate.kicker(text, width, align)
  local kicker = TextWidget:new { text = Plate.caps(text), face = face(SANS, 13), bold = true, max_width = width }
  return align == "left" and kicker or centered(kicker, width)
end

function Plate.margin()
  return scaled(36)
end

function Plate.width()
  return Page.fullWidth() - 2 * Plate.margin()
end

-- o: kicker, headline, sub.
function Plate.head(o, width)
  local head = VerticalGroup:new { Plate.kicker(o.kicker, width), vspan(10),
    Plate.text(o.headline, 34, width, nil, "center") }
  if o.sub then
    table.insert(head, vspan(6))
    table.insert(head, Plate.text(o.sub, 16, width, "italic", "center"))
  end
  return head
end

-- Painted, not an image: a few rectangles stay crisp on e-ink and cost nothing to load.
local Rule = Widget:extend {}

local function diamond(bb, cx, cy, half_w, half_h)
  for dy = -half_h, half_h do
    local half = math.floor(half_w * (1 - math.abs(dy) / half_h) + 0.5)
    bb:paintRect(cx - half, cy + dy, 2 * half + 1, 1, INK)
  end
end

function Rule:paintTo(bb, x, y)
  local cx, cy, gap = x + math.floor(self.dimen.w / 2), y + scaled(28), scaled(26)
  bb:paintRect(x, cy, cx - gap - x, scaled(1), INK)
  bb:paintRect(cx + gap, cy, x + self.dimen.w - cx - gap, scaled(1), INK)
  diamond(bb, cx, cy, scaled(4), scaled(7))
  diamond(bb, cx - scaled(10), cy, scaled(2), scaled(2))
  diamond(bb, cx + scaled(10), cy, scaled(2), scaled(2))
end

function Plate.rule(width)
  return Rule:new { dimen = Geom:new { w = width, h = scaled(44) } }
end

-- Progress with a tick where the last sync left off; the tick reaches over the bar so it shows inside the fill.
local Bar = Widget:extend {}

function Bar:paintTo(bb, x, y)
  local reach, w, h = scaled(6), self.dimen.w, scaled(11)
  local border = scaled(1)
  bb:paintRect(x, y + reach, w, h, INK)
  bb:paintRect(x + border, y + reach + border, w - 2 * border, h - 2 * border, Blitbuffer.COLOR_WHITE)
  bb:paintRect(x, y + reach, math.floor(w * math.min(self.pct, 1)), h, INK)
  if self.tick then
    local tick_w = scaled(2)
    bb:paintRect(x + math.min(math.floor(w * self.tick), w - tick_w), y, tick_w, h + 2 * reach, INK)
  end
end

function Plate.bar(pct, tick, width)
  return Bar:new { pct = pct, tick = tick, dimen = Geom:new { w = width, h = scaled(23) } }
end

local ROMAN = { { 100, "c" }, { 90, "xc" }, { 50, "l" }, { 40, "xl" }, { 10, "x" }, { 9, "ix" }, { 5, "v" },
  { 4, "iv" }, { 1, "i" } }

function Plate.roman(n)
  local text = ""
  for _i, step in ipairs(ROMAN) do
    while n >= step[1] do
      text, n = text .. step[2], n - step[1]
    end
  end
  return text .. "."
end

local Tappable = InputContainer:extend {}

function Tappable:init()
  self.ges_events = { Tap = { GestureRange:new { ges = "tap", range = function() return self.dimen end } } }
end

function Tappable:onTap()
  self.callback()
  return true
end

local function tappable(widget, callback)
  return callback and Tappable:new { callback = callback, widget } or widget
end

-- spec: title, value, sub, callback (adds ›), more (an italic closing row without a line), n (numeral).
local function row(spec, width, pad)
  local numeral_w = scaled(34)
  local value = spec.value and TextWidget:new { text = spec.value .. (spec.callback and "  ›" or ""),
    face = face(SERIF, 16), max_width = math.floor(width * 0.45) }
  local value_w = value and value:getSize().w + scaled(10) or 0
  local title = TextWidget:new { text = spec.title, bold = not spec.more and not spec.plain,
    face = face(spec.more and ITALIC or SERIF, 18), max_width = width - numeral_w - value_w }
  local dimen = Geom:new { w = width, h = title:getSize().h }
  local first = OverlapGroup:new { dimen = dimen, HorizontalGroup:new { align = "center",
    LeftContainer:new { dimen = Geom:new { w = numeral_w, h = dimen.h },
      TextWidget:new { text = spec.n or "", face = face(ITALIC, 17) } }, title } }
  if value then
    table.insert(first, RightContainer:new { dimen = dimen, value })
  end
  local column = VerticalGroup:new { align = "left", vspan(pad), first }
  if spec.sub then
    table.insert(column, HorizontalGroup:new { HorizontalSpan:new { width = numeral_w },
      Plate.text(spec.sub, 15, width - numeral_w, "italic") })
  end
  table.insert(column, vspan(pad))
  if not spec.more then
    table.insert(column, line(width))
  end
  return tappable(column, spec.callback)
end

-- opts.numbered puts i., ii., … before the titles; opts.tight lowers the rows.
function Plate.rows(specs, width, opts)
  opts = opts or {}
  local rows = VerticalGroup:new { align = "left" }
  for i, spec in ipairs(specs) do
    spec.n = opts.numbered and not spec.more and Plate.roman(i) or nil
    table.insert(rows, row(spec, width, opts.tight and 8 or 11))
  end
  return rows
end

-- Label left, italic value and › right: the book page's choosers.
function Plate.choices(specs, width)
  local rows = VerticalGroup:new { align = "left", line(width) }
  for _i, spec in ipairs(specs) do
    local label = TextWidget:new { text = spec.label, face = face(SERIF, 18) }
    local value = TextWidget:new { text = spec.value .. "  ›", face = face(ITALIC, 18),
      max_width = width - label:getSize().w - scaled(20) }
    local dimen = Geom:new { w = width, h = label:getSize().h + 2 * scaled(12) }
    table.insert(rows, tappable(VerticalGroup:new { OverlapGroup:new { dimen = dimen,
      LeftContainer:new { dimen = dimen, label }, RightContainer:new { dimen = dimen, value } }, line(width) },
      spec.callback))
  end
  return rows
end

function Plate.group(label, count, width)
  local dimen = Geom:new { w = width, h = scaled(30) }
  local group = OverlapGroup:new { dimen = dimen,
    LeftContainer:new { dimen = dimen, Plate.kicker(label, width, "left") } }
  if count then
    table.insert(group, RightContainer:new { dimen = dimen, Plate.kicker(tostring(count), width, "left") })
  end
  return VerticalGroup:new { vspan(13), group }
end

-- cells: { value, label }; a count of 0 is left out. size: the figures' size.
function Plate.tally(cells, width, size)
  local shown = {}
  for _i, cell in ipairs(cells) do
    if cell[1] ~= 0 then
      table.insert(shown, cell)
    end
  end
  local cell_w = math.floor(width / math.max(#shown, 1))
  local tally = HorizontalGroup:new { align = "center" }
  for i, cell in ipairs(shown) do
    local column = VerticalGroup:new {
      TextWidget:new { text = tostring(cell[1]), face = face(SERIF, size or 29), max_width = cell_w },
      TextWidget:new { text = Plate.caps(cell[2]), face = face(SANS, 13), bold = true, max_width = cell_w } }
    if i > 1 then
      table.insert(tally, LineWidget:new { dimen = Geom:new { w = scaled(1), h = column:getSize().h },
        background = RULE })
    end
    table.insert(tally, centered(column, cell_w - (i > 1 and scaled(1) or 0)))
  end
  return VerticalGroup:new { vspan(7), tally }
end

function Plate.notice(text, width)
  local padding, border = scaled(14), scaled(1)
  return VerticalGroup:new { vspan(15), FrameContainer:new { bordersize = border, padding = padding,
    Plate.text(text, 16, width - 2 * (padding + border)) } }
end

-- Lines that say nothing are left out by the caller; no lines, no footer.
function Plate.footer(lines, width)
  if #lines == 0 then
    return nil
  end
  return VerticalGroup:new { vspan(13), Plate.text(table.concat(lines, "\n"), 15, width, "italic", "center") }
end

-- «28.11 – 06.12», one date for a single day.
function Plate.dayRange(first, last)
  return (first == last or not last) and _.date(first) or _.date(first) .. " – " .. _.date(last)
end

-- o: title, body, footer, buttons, close_callback. The page keeps KOReader's title bar and button row.
function Plate.page(o)
  o.padding, o.spacing = Plate.margin(), 0
  return Page:new(o)
end

return Plate
