--- IupFlatLabel on the ImGui host: a port of iup_flatlabel.c (IUP 3.32 + Lunar fork).
--
-- A flat label always paints its native parent's background ("always use the parent
-- background color"), then its image and title through iupFlatDrawIcon. It is a canvas
-- underneath, so the canvas mouse callbacks (BUTTON_CB, MOTION_CB, WHEEL_CB) reach it.
--
-- BADGE=YES (Lunar's) draws the title as a badge, in the colour of the text.
--
-- @module core.imgui.widgets.flatlabel
local Classes = require("core.imgui.Classes")
local Element = require("core.imgui.Element")
local F = require("core.imgui.widgets.flatdraw")
local Badge = require("core.imgui.widgets.badge")
local Color = require("core.imgui.Color")

local own, attr, bool, int = F.own, F.attr, F.bool, F.int

-- A wrapping label with no height of its own: its height follows its width. With an image
-- beside the text, the text wraps in what the image leaves.
local function wraps(e, st)
	if not bool(attr(e, "TEXTWRAP")) then return false end
	if own(e, "IMAGE") then
		local side = F.imagePosition(attr(e, "IMAGEPOSITION"))
		if side ~= "LEFT" and side ~= "RIGHT" then return false end
	end
	local title = own(e, "TITLE")
	if not title or title == "" then return false end
	local _, uh = require("core.imgui.Layout").userSize(e, st)
	return uh <= 0
end

-- The word of a label that is a badge, or nil.
local function badge(e)
	local title = own(e, "TITLE")
	return title and title ~= "" and bool(own(e, "BADGE")) and title or nil
end

local function natural(e, st, L)
	if badge(e) then return Badge.size(Badge.font(attr(e, "FONT")), badge(e)) end
	local back = own(e, "BACKIMAGE")
	if bool(attr(e, "FITTOBACKIMAGE")) and back then return F.imageInfo(back) end
	local hp, vp = F.intint(attr(e, "PADDING"))
	local w, h = F.iconSize(e, F.imagePosition(attr(e, "IMAGEPOSITION")), int(attr(e, "SPACING"), 2), hp, vp,
		own(e, "IMAGE"), own(e, "TITLE"))
	-- Laid out before at wrap_w (Layout's height for width): the lines it wraps into there.
	local at = st.data.wrap_w
	local image_w, image_h = 0, 0
	if own(e, "IMAGE") then
		image_w, image_h = F.imageInfo(own(e, "IMAGE"))
		image_w = image_w + int(attr(e, "SPACING"), 2)
	end
	if at and at - 2 * hp - image_w > 0 and wraps(e, st) then
		local font = F.font(e)
		local _, line = font:charsize()
		local lines = require("core.imgui.Draw").wrap(font, own(e, "TITLE"), at - 2 * hp - image_w)
		h = math.max(image_h, line * math.max(1, #lines)) + 2 * vp
	end
	return w, h
end

local function draw(e, st, dc)
	local x0, y0, cw, ch = st.x, st.y, st.w, st.h
	local image, title = own(e, "IMAGE"), own(e, "TITLE")
	local active = attr(e, "ACTIVE") ~= "NO"
	local fgcolor = attr(e, "FGCOLOR")
	-- Carbon layers include void layout boxes; native-parent lookup skips them.
	local carbon = attr(e, "CARBONSTYLE") == "YES"
	local bgcolor = carbon and attr(e, "BGCOLOR") or F.nativeParentBg(e)
	local bgimage, fgimage = own(e, "BACKIMAGE"), own(e, "FRONTIMAGE")
	local flags = F.textFlags(e, "TEXTALIGNMENT", "TEXTWRAP", "TEXTELLIPSIS")

	if not carbon then F.parentBackground(e, dc, st) end
	if badge(e) then
		Badge.draw(dc, x0, y0, badge(e), Color.parse(fgcolor) or 0, Badge.font(attr(e, "FONT")))
		return
	end
	if bgimage then
		local name, fade = F.imageName(e, "BACKIMAGE", bgimage, false, false, true)
		if bool(attr(e, "BACKIMAGEZOOM")) then F.image(dc, x0, y0, name, fade, bgcolor, 0, 0, cw, ch)
		else F.image(dc, x0, y0, name, fade, bgcolor, 0, 0) end
	elseif not carbon and not dc.material and (own(e, "BGCOLOR") or not F.overScene()) then
		F.boxAttrib(e, dc, x0, y0, 0, cw - 1, 0, ch - 1, bgcolor, nil, true)
	end

	local hp, vp = F.intint(attr(e, "PADDING"))
	local ha, va = F.alignment(attr(e, "ALIGNMENT"), "ALEFT", "ACENTER")
	local name, fade = F.imageName(e, "IMAGE", image, false, false, active)
	F.icon(e, dc, x0, y0, 0, 0, cw, ch, F.imagePosition(attr(e, "IMAGEPOSITION")), int(attr(e, "SPACING"), 2),
		ha, va, hp, vp, name, fade, title, flags, fgcolor, bgcolor, active)

	if fgimage then
		local fname, ffade = F.imageName(e, "FRONTIMAGE", fgimage, false, false, active)
		F.image(dc, x0, y0, fname, ffade, bgcolor, 0, 0)
	elseif not image and not title then
		F.border(dc, x0, y0, 2, cw - 3, 2, ch - 3, 1, "0 0 0", bgcolor, active)
		F.box(dc, x0, y0, 3, cw - 4, 3, ch - 4, fgcolor, bgcolor, active)
	end
end

local IGNORE = -1

local function event(e, st, ev, rt)
	local t = ev.type
	if t == "press" or t == "release" then
		local r = Element.call(e, "FLAT_BUTTON_CB", ev.iupbutton, t == "press" and 1 or 0, ev.lx, ev.ly, ev.status)
		if r ~= IGNORE then Element.call(e, "BUTTON_CB", ev.iupbutton, t == "press" and 1 or 0, ev.lx, ev.ly, ev.status) end
		return Element.hasCallback(e, "BUTTON_CB") or Element.hasCallback(e, "FLAT_BUTTON_CB")
	elseif t == "move" then
		Element.call(e, "FLAT_MOTION_CB", ev.lx, ev.ly, ev.status)
		Element.call(e, "MOTION_CB", ev.lx, ev.ly, ev.status)
		return true
	elseif t == "wheel" then
		if Element.hasCallback(e, "WHEEL_CB") then
			Element.call(e, "WHEEL_CB", ev.dy, ev.lx, ev.ly, ev.status)
			return true
		end
		return false
	elseif t == "enter" then
		Element.call(e, "FLAT_ENTERWINDOW_CB", ev.lx or 0, ev.ly or 0)
		return true
	elseif t == "leave" then
		Element.call(e, "FLAT_LEAVEWINDOW_CB")
		return true
	end
	return false
end

Classes.define({
	name = "flatlabel",
	children = 0,
	callbacks = { BUTTON_CB = true, MOTION_CB = true, WHEEL_CB = true, FLAT_BUTTON_CB = true,
		FLAT_MOTION_CB = true, FLAT_ENTERWINDOW_CB = true, FLAT_LEAVEWINDOW_CB = true },
	natural = natural,
	heightForWidth = wraps,
	draw = draw,
	event = event,
})

return {}
