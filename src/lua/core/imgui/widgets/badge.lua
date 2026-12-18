--- A badge: a short word in a thin outline, such as where a row's data came from.
-- A word given as "*Word" is drawn filled instead (a cool glass tint, a fainter edge), so
-- two kinds of badge side by side are told apart without reading them.
--
-- `flatrows` draws its rows' BADGES with it and `flatlabel` draws itself as one (BADGE=YES),
-- so a badge in a list and the same badge on a card look alike.
-- @module core.imgui.widgets.badge
local Fonts = require("core.imgui.Fonts")
local Color = require("core.imgui.Color")

local M = {}

M.GAP = 4        -- between two badges
M.AFTER = 8      -- between the last badge and the text that follows
local PAD, RADIUS = 6, 4

--- The font of a badge beside text in `font`: one size under it.
-- @tparam string font a FONT value
function M.font(font)
	local smaller = tostring(font or ""):gsub("(%d+)%s*$", function(n)
		n = tonumber(n)
		return tostring(n > 8 and n - 1 or n)
	end)
	return Fonts.get(smaller)
end

--- A badge's size, with the line it stands on no higher than it needs.
function M.size(font, text)
	text = tostring(text):gsub("^%*", "")
	local _, line = font:charsize()
	return math.ceil((font:measure(text))) + 2 * PAD, line + 3
end

local function lin(v)
	v = v / 255
	return v <= 0.04045 and v / 12.92 or ((v + 0.055) / 1.055) ^ 2.4
end

local function blend(ar, ag, ab, br, bg, bb, t, alpha)
	local function ch(a, b) return math.floor(a + (b - a) * t + 0.5) end
	return Color.pack(ch(ar, br), ch(ag, bg), ch(ab, bb), alpha or 255)
end

--- A filled badge's fill, text and edge for a word drawn in `color`: a cool steel-blue
-- glass pill with near-white text by night (a light `color`), a pale cool tint with deep
-- ink and a hairline by day. Cool, so it never washes out on a selected grey row; the text
-- keeps >= 7:1 on the fill in either mode.
function M.filledColors(color)
	local r, g, b = Color.unpack(color)
	local lum = 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
	if lum > 0.35 then
		return blend(46, 67, 97, r, g, b, 0.04, 240), blend(234, 242, 255, r, g, b, 0.06, 255),
			Color.pack(140, 170, 214, 110)
	end
	return blend(220, 230, 244, r, g, b, 0.06, 255), blend(26, 43, 66, r, g, b, 0.15, 255),
		Color.pack(168, 184, 206, 200)
end

--- Draw one badge with its top left corner at x, y, and return its width.
-- @tparam table dc the draw context
-- @tparam number x
-- @tparam number y
-- @tparam string text the word
-- @tparam number color a packed colour, for the word and its outline
-- @tparam table font from `font`
-- @treturn number
function M.draw(dc, x, y, text, color, font)
	local filled = tostring(text):sub(1, 1) == "*"
	if filled then text = tostring(text):sub(2) end
	local w, h = M.size(font, text)
	local fg = color
	if filled then
		local fill, edge
		fill, fg, edge = M.filledColors(color)
		dc:fill(x, y, w, h, fill, { radius = RADIUS })
		dc:rect(x, y, w, h, edge, { radius = RADIUS, thickness = 1 })
	else
		-- a faint backing of its own colour, so the outline reads on any row under it
		dc:fill(x, y, w, h, Color.alpha(color, 0.08), { radius = RADIUS })
		dc:rect(x, y, w, h, Color.alpha(color, 0.65), { radius = RADIUS, thickness = 1 })
	end
	dc:text(text, x, y, w, h, fg, font, { align = "center", valign = "center" })
	return w
end

return M
