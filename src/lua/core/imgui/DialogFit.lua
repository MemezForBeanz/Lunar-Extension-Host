--- Keeps secondary dialogs whole: big enough for their content, never bigger than the
-- monitor they are on, and scrolled when the monitor is smaller than the content.
--
-- A dialog asks for a size in pixels (RASTERSIZE) or takes its content's, while its text
-- follows the display's scale, so a size that fits at 100 % cuts fields and buttons off at
-- 150 %. `core.imgui.Runtime` asks this module for:
--
-- * `need`: the smallest client area in which nothing is cut off. It is the smallest size
--   the user can drag the dialog to, as long as the monitor has room for it.
-- * `preferred`: the size a dialog opens at.
-- * `constrain`: that size and position inside a work area, the window's frame included.
--
-- and the dialog class (`core.imgui.widgets.dialog`) for `place`, which lays the content
-- out and gives the dialog scroll bars in a direction it does not fit.
--
-- The main window, and borderless windows (the palette, toasts, popups), size themselves
-- and are left alone.
--
-- @module core.imgui.DialogFit
local Element = require("core.imgui.Element")
local Fonts = require("core.imgui.Fonts")
local Layout = require("core.imgui.Layout")
local Win = require("core.imgui.widgets.winscrollbar")

local M = {}
local STATE = Element.STATE
local floor, max, min = math.floor, math.max, math.min

-- A client this small still shows a field and its button (px at 96 DPI); a dialog whose
-- content is smaller than this keeps its content's size.
M.MIN_W, M.MIN_H = 240, 80
--- What a scroll bar of the dialog's takes from its content (px).
M.BAR = Win.SIZE

--- The display scale text is drawn at.
function M.scale() return (Fonts.dpi or 96) / 96 end

--- Does this dialog get its size looked after? One with a caption does.
function M.managed(d)
	if Element.own(d, "CUSTOMFRAME") == "YES" or Element.own(d, "HIDETITLEBAR") == "YES" then return false end
	local function on(n) return Element.isTrue(Element.getAttribute(d, n)) end
	return Element.own(d, "TITLE") ~= nil or on("MENUBOX") or on("MINBOX") or on("MAXBOX")
end

--- The content's natural size, whatever size the dialog asks for itself.
function M.natural(d, st)
	Layout.natural(d)
	local w, h = st.class.natural(d, st, Layout.L)
	return floor(w or 0), floor(h or 0)
end

--- The menu bar's height (it does not scroll with the content).
local function menu_height(d, st)
	local child = st.children[1]
	local _, h = st.class.natural(d, st, Layout.L)
	local ch = 0
	if child and Layout.L.visible(child) then _, ch = Layout.L.natural(child) end
	return max(0, (h or 0) - (ch or 0))
end

-- What the content (without the menu bar) cannot give up. The natural sizes are current:
-- called inside a layout, or after `natural`.
local function content_need(st)
	local child = st.children[1]
	if not child or not Layout.L.visible(child) then return 0, 0 end
	local nw, nh = Layout.L.natural(child)
	local s = M.scale()
	return max(Layout.minContent(child, true), min(nw, floor(M.MIN_W * s))),
		max(Layout.minContent(child, false), min(nh, floor(M.MIN_H * s)))
end

--- The smallest client size in which nothing is cut off.
function M.need(d, st)
	Layout.natural(d)
	local w, h = content_need(st)
	return w, h + menu_height(d, st)
end

--- Does the dialog's height depend on its width (a wrapping label)?
function M.wraps(el)
	local st = STATE[el]
	if not st then return false end
	local hfw = st.class.heightForWidth
	if hfw and hfw(el, st) then return true end
	for _, c in ipairs(st.children) do if M.wraps(c) then return true end end
	return false
end

--- The client size to open at: (w, h) is what the dialog asks for. A size in pixels was
-- chosen at 100 %, so it grows with `ratio` as far as the content makes use of it.
function M.preferred(d, st, w, h, ratio)
	local nw, nh = M.natural(d, st)
	if ratio and ratio > 1 then
		w = max(w, min(floor(w * ratio), nw))
		h = max(h, min(floor(h * ratio), nh))
	end
	local mw, mh = M.need(d, st)
	return max(w, mw), max(h, mh)
end

--- A client rect moved and cut to fit a work area. `work` is { x, y, w, h }, `frame` what
-- the window adds around its client { left, top, right, bottom }; all in one coordinate
-- space. When the window cannot fit, its top left corner (the caption) stays inside.
-- @treturn number x, y, w, h
function M.constrain(work, frame, x, y, w, h)
	local l, t, r, b = frame[1], frame[2], frame[3], frame[4]
	w = max(1, min(w, work[3] - l - r))
	h = max(1, min(h, work[4] - t - b))
	x = max(work[1] + l, min(x, work[1] + work[3] - r - w))
	y = max(work[2] + t, min(y, work[2] + work[4] - b - h))
	return floor(x), floor(y), floor(w), floor(h)
end

--- The window's smallest size, frame included: what the content needs, or less in a
-- direction where the work area or the dialog's MAXSIZE is too small for that (it scrolls
-- there), and at least the dialog's own MINSIZE.
function M.minimum(d, need_w, need_h, work, frame)
	local s = M.scale()
	local mw, mh = Layout.parsePair(Element.own(d, "MINSIZE"), "x")
	local xw, xh = Layout.parsePair(Element.own(d, "MAXSIZE"), "x")
	local function room(limit, most)
		if not most or most <= 0 then return limit end
		return limit and min(limit, most) or most
	end
	local fw, fh = frame[1] + frame[3], frame[2] + frame[4]
	local function side(need, extra, asked, floor_px, limit)
		local v = need + extra
		if limit and v > limit then v = min(floor(floor_px * s) + extra, limit) end
		v = max(v, asked or 0)
		return limit and min(v, limit) or v
	end
	return side(need_w, fw, mw, M.MIN_W, room(work and work[3], xw)),
		side(need_h, fh, mh, M.MIN_H, room(work and work[4], xh))
end

-- Scrolling -----------------------------------------------------------------------------

local function scrollable(st) return st.data.fit == true end

--- What the runtime's layout asks before it places the content: boxes give up their
-- expanding children's spare room first, and only then does the dialog scroll.
function M.squeezes(d, st, w, h)
	if not scrollable(st) then return false end
	local child = st.children[1]
	if not child then return false end
	local nw, nh = Layout.L.natural(child)
	return nw > w or nh > h - menu_height(d, st)
end

--- Lay the content out in the dialog, under a menu bar `top` pixels high.
function M.place(d, st, L, top)
	local child = st.children[1]
	if not child then return end
	local w, h = st.w, max(0, st.h - top)
	if not scrollable(st) then
		L.place(child, st.x, st.y + top, w, h)
		return
	end
	local nw, nh = content_need(st)
	local size = M.BAR
	local v = nh > h
	local hz = nw > w - (v and size or 0)
	v = nh > h - (hz and size or 0)
	local vw, vh = max(0, w - (v and size or 0)), max(0, h - (hz and size or 0))
	local cw, ch = max(nw, vw), max(nh, vh)
	local data = st.data
	local x = hz and max(0, min(data.scroll_x or 0, cw - vw)) or 0
	local y = v and max(0, min(data.scroll_y or 0, ch - vh)) or 0
	data.scroll_x, data.scroll_y = x, y
	data.view = (v or hz) and { x = st.x, y = st.y + top, w = vw, h = vh, cw = cw, ch = ch } or nil
	Win.set(d, v and { x = st.x + vw, y = st.y + top, w = size, h = vh, max = ch, page = vh, pos = y } or nil,
		hz and { x = st.x, y = st.y + top + vh, w = vw, h = size, max = cw, page = vw, pos = x } or nil)
	L.place(child, st.x - x, st.y + top - y, cw, ch)
end

-- The scrolled view, or nil. A dialog whose only child was detached is never placed again,
-- so what it scrolled is dropped here.
local function current_view(d, st)
	local data = st.data
	if data.view and #st.children == 0 then
		data.view, data.scroll_x, data.scroll_y = nil, nil, nil
		Win.set(d, nil, nil)
	end
	return data.view
end

--- Where the content shows, when the dialog scrolls; nil otherwise.
function M.clip(d, st)
	local v = current_view(d, st)
	if v then return v.x, v.y, v.w, v.h end
end

local function relayout(d, st)
	local R = require("core.imgui.Runtime")
	st.data.place_dirty = true
	st.data.layout_dirty = true
	R.redraw(d)
end

local owner = {
	range = function(e, vertical)
		local data = STATE[e].data
		local v = data.view
		if not v then return 0, 0, 0 end
		if vertical then return v.ch, v.h, data.scroll_y or 0 end
		return v.cw, v.w, data.scroll_x or 0
	end,
	scroll = function(e, vertical, pos)
		local st = STATE[e]
		st.data[vertical and "scroll_y" or "scroll_x"] = floor(pos + 0.5)
		relayout(e, st)
	end,
}

--- Scroll the dialog until `el` is in view (keyboard focus moved to it).
function M.reveal(d, el)
	local st, es = STATE[d], STATE[el]
	local v = st and st.data.view
	if not v or not es or es.w <= 0 or es.h <= 0 then return end
	local pad = floor(8 * M.scale())
	local function along(pos, at, size, start, page, total)
		local from, to = at - pad - start, at + size + pad - start
		if from < 0 or size + 2 * pad > page then pos = pos + from
		elseif to > page then pos = pos + to - page end
		return max(0, min(floor(pos), total - page))
	end
	local x = along(st.data.scroll_x or 0, es.x, es.w, v.x, v.w, v.cw)
	local y = along(st.data.scroll_y or 0, es.y, es.h, v.y, v.h, v.ch)
	if x ~= st.data.scroll_x or y ~= st.data.scroll_y then
		st.data.scroll_x, st.data.scroll_y = x, y
		relayout(d, st)
	end
end

--- Mouse input for the dialog's own bars, and the wheel over anything that left it alone.
function M.event(d, st, ev, R)
	if not current_view(d, st) then return false end
	local t = ev.type
	if t == "wheel" then
		local line = floor(48 * M.scale())
		local moved = false
		if (ev.dy or 0) ~= 0 then
			local total, page, pos = owner.range(d, true)
			if total > page then
				owner.scroll(d, true, max(0, min(total - page, pos - ev.dy * line))); moved = true
			end
		end
		if (ev.dx or 0) ~= 0 then
			local total, page, pos = owner.range(d, false)
			if total > page then
				owner.scroll(d, false, max(0, min(total - page, pos + ev.dx * line))); moved = true
			end
		end
		return moved
	elseif t == "press" and ev.button == 1 then return Win.press(d, owner, ev.x, ev.y, R)
	elseif t == "move" then return Win.move(d, owner, ev.x, ev.y, R)
	elseif t == "release" and ev.button == 1 then return Win.release(d, owner, ev.x, ev.y, R)
	elseif t == "leave" then Win.leave(d, R) end
	return false
end

function M.draw(d, st, dc, R)
	if not current_view(d, st) then return end
	Win.tick(d, owner, R)
	Win.draw(d, st, dc)
end

return M
