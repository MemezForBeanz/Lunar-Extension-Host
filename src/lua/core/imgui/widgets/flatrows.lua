--- Port of Lunar's IupFlatRows (iup-fork patches 0020 and 0022, src/iup_flatrows.c): a virtual
-- row list. Only visible rows are queried and painted.
--
-- C function -> Lua (same names):
--   rows_height, rows_header, rows_count, rows_column_flag, rows_image_size,
--   rows_column_widths, rows_touch, rows_value, rows_refresh, rows_set_count, rows_get_count,
--   rows_get_hover, rows_set_value, rows_get_value, rows_get_accessible, rows_draw_header,
--   rows_redraw (the class draw), rows_select, rows_column_at, rows_button, rows_motion,
--   rows_leave, rows_focus, rows_up, rows_down, rows_home, rows_end, rows_page, rows_pgup,
--   rows_pgdn, rows_enter, rows_wheel, rows_scroll (rows_rehover), rows_resize (place),
--   rows_set_scrollbar (create: the flat scrollbar always exists), rows_post_redraw (the
--   frame repaints), rows_set_header, rows_set_header_height, rows_set_height, rows_size
--   (natural), rows_child_size / rows_child_pos (FlatScrollbar.sync), rows_destroy,
--   rows_create (create), iupFlatRowsNewClass (Classes.define)
--   rows_get_idvalue: IDVALUEn is answered by the `getId` hook below
-- @module core.imgui.widgets.flatrows
local motion = require("core.imgui.motion")
local Classes = require("core.imgui.Classes")
local Element = require("core.imgui.Element")
local iup = require("core.imgui.iup")
local FlatDraw = require("core.imgui.widgets.flatdraw")
local FlatScrollbar = require("core.imgui.widgets.flatscrollbar")
local Badge = require("core.imgui.widgets.badge")
local Color = require("core.imgui.Color")
local Fonts = require("core.imgui.Fonts")
local U = require("core.imgui.widgets.rawutil")
local L = require("core.lib.CarbonLayout")

local M = {}

local ROWS_COLUMNS = 6
local SPAN_GAP = 5
local idiv, atoi = U.idiv, U.atoi
local function init_data(d)
	d._init = true
	d.count, d.selected, d.hover, d.focused = 0, 0, 0, false
end
-- ih->data: the class data, made on first use (IUP runs Create before any attribute)
local function D(ih)
	local d = Element.state(ih).data
	if not d._init then init_data(d) end
	return d
end
local function own(ih, n) return Element.own(ih, n) end
local function redraw(ih)
	local Runtime = package.loaded["core.imgui.Runtime"]
	if Runtime and Runtime.redraw then Runtime.redraw(ih) end
end

local function rows_height(ih)
	local height = U.int(ih, "ROWHEIGHT")
	if U.attr(ih, "CARBONSTYLE") == "YES" then
		return height < L.px(8) + L.px(2) and L.PAGE.control or L.px(9)
	end
	return height < 20 and 20 or height > 400 and 400 or height
end
local function rows_header(ih) return U.bool(ih, "HEADER") and U.int(ih, "HEADERHEIGHT") or 0 end
local function rows_count(ih) return D(ih).count end
-- Numbers line up on the right; a column set to LEFT holds text, which reads from its start.
local function rows_column_flag(ih, slot)
	local value = U.attr(ih, "COLUMN" .. slot .. "ALIGN")
	return (value and U.eqnc(value, "LEFT")) and U.LEFT or U.RIGHT
end

local function rows_image_size(ih)
	local value = U.attr(ih, "IMAGESIZE")
	local w, h = 16, 16
	if value then
		local a, b = tostring(value):match("^%s*(%-?%d+)x(%-?%d+)")
		if a then w, h = tonumber(a), tonumber(b)
		else
			a = tostring(value):match("^%s*(%-?%d+)")
			if a then w = tonumber(a); h = w end
		end
	end
	return w, h
end
local function rows_column_widths(ih)
	local widths = {}
	for slot = 1, ROWS_COLUMNS do widths[slot] = U.int(ih, "COLUMN" .. slot .. "WIDTH") end
	return widths
end
-- WHOLEROWS (Lunar's): a list longer than its pane shows only rows that fit whole. The height
-- left under the last one stays empty, and the rows move one at a time: POSY keeps the exact
-- position, so a small wheel step or a drag still adds up.
local function rows_view(ih)
	local h, rh, header = Element.state(ih).h or 0, rows_height(ih), rows_header(ih)
	if not U.bool(ih, "WHOLEROWS") or rows_count(ih) * rh + header <= h or h - header < rh then return h end
	return header + idiv(h - header, rh) * rh
end
local function rows_scrolled(ih)
	local posy = U.int(ih, "POSY")
	if not U.bool(ih, "WHOLEROWS") then return posy end
	local rh = rows_height(ih)
	return math.floor(posy / rh + 0.5) * rh
end
-- The row at `y` in the canvas, or 0 under the last one shown.
local function rows_at(ih, y)
	if y >= rows_view(ih) then return 0 end
	return idiv(y - rows_header(ih) + rows_scrolled(ih), rows_height(ih)) + 1
end
-- The band a position's row covers, for repainting it alone (here: the frame repaints).
local function rows_touch(ih, pos)
	if pos < 1 or pos > D(ih).count then return end
	redraw(ih)
end
local function rows_value(ih, field, pos)
	local value = own(ih, field .. pos)
	if value == nil then value = U.value(ih, "ROWVALUE_CB", pos, field) end
	return value
end
local function rows_refresh(ih)
	local st = Element.state(ih)
	local total = rows_count(ih) * rows_height(ih) + rows_header(ih)
	st.attrs.YMAX = tostring(total)
	local view = math.max(rows_view(ih), 1)
	st.attrs.DY = tostring(view)
	st.attrs.XMAX = "0" -- rows never scroll sideways; this is what hides that bar
	st.attrs.DX = tostring((st.w or 0) > 0 and st.w or 1)
	-- the scrollbar's POSY setter keeps the position in range
	local posy = U.int(ih, "POSY")
	local maxy = math.max(0, total - view)
	if posy > maxy then st.attrs.POSY = tostring(maxy) end
	FlatScrollbar.sync(ih)
	redraw(ih)
end
local function rows_set_count(ih, st, value)
	local n = atoi(value)
	D(ih).count = n > 0 and n or 0
	if D(ih).selected > D(ih).count then D(ih).selected = 0 end
	rows_refresh(ih)
	return false
end
local function rows_set_value(ih, st, value)
	local pos = atoi(value)
	D(ih).selected = (pos >= 1 and pos <= D(ih).count) and pos or 0
	redraw(ih)
	return false
end
local function rows_get_accessible(ih)
	local pos = D(ih).selected
	return pos ~= 0 and rows_value(ih, "TITLE", pos) or nil
end

local function rows_draw_header(ih, dc, ox, oy, w, widths, title_x, corner)
	local header, right = rows_header(ih), w - 12
	local sorted = U.bool(ih, "SORTED") and U.int(ih, "SORTCOLUMN") or -1
	local ascending = not U.eqnc(U.attr(ih, "SORTDIR"), "DESC")
	local bg = U.attr(ih, "HEADERCOLOR")
	local fg = U.attr(ih, "SECONDARYCOLOR")
	local font = U.font(ih)
	local title = U.attr(ih, "HEADERTITLE")
	if not bg then bg = U.attr(ih, "BGCOLOR") end
	if not fg then fg = U.attr(ih, "FGCOLOR") end
	local text = U.strcolor(fg, U.rgba(30, 30, 30, 255))
	local _, charheight = font:charsize()
	local bgc = U.strcolor(bg, U.rgba(255, 255, 255, 255))
	-- the list's rounded top corners are the header's too
	if corner > 0 then dc:fill(ox, oy, w, header, bgc, { radius = corner, corners = { tl = true, tr = true } })
	else U.fill(dc, ox, oy, 0, 0, w - 1, header - 1, bgc) end
	U.fill(dc, ox, oy, 0, header - 1, w - 1, header - 1, U.strcolor(U.attr(ih, "BORDERCOLOR"), text))
	for slot = ROWS_COLUMNS, 1, -1 do
		if widths[slot] > 0 then
			right = right - widths[slot]
			local label = U.attr(ih, "HEADER" .. slot)
			if label then
				U.text(dc, ox, oy, label, right, idiv(header - charheight, 2), widths[slot] - 8, charheight, text, font,
					rows_column_flag(ih, slot) + U.LAYOUTCENTER + U.ELLIPSIS)
				local textw = U.stringwidth(font, label)
				if sorted == slot then
					U.arrow(dc, ox, oy, right + widths[slot] - 8 - textw - 12, idiv(header - 8, 2), 8, fg, bg, true,
						ascending and U.ARROW_TOP or U.ARROW_BOTTOM)
				end
			end
		end
	end
	if title then
		U.text(dc, ox, oy, title, title_x, idiv(header - charheight, 2), right - title_x, charheight, text, font,
			U.LEFT + U.LAYOUTCENTER + U.ELLIPSIS)
		if sorted == 0 then
			U.arrow(dc, ox, oy, title_x + U.stringwidth(font, title) + 4, idiv(header - 8, 2), 8, fg, bg, true,
				ascending and U.ARROW_TOP or U.ARROW_BOTTOM)
		end
	end
end

-- A column of several spans (severity counts: "2C 4H 2M 1L") gives each span a slot as wide
-- as "9C" in its font, or as its text where that is wider, the text flush right in it. An
-- empty span ("muted:") keeps its slot, so the same letter lines up down the list; a column
-- of one span is drawn at its own width.
local function draw_column_spans(dc, ox, oy, spans, x, y, box_w, box_h, font, align_flag, colors)
	if box_w <= 0 then return end
	local parts, total_w, any = {}, 0, false
	for seg in tostring(spans):gmatch("[^|]+") do
		local role, text = seg:match("^([^:]+):(.*)$")
		if not role then role, text = "muted", seg end
		parts[#parts + 1] = { role = role, text = text, w = text ~= "" and math.ceil(U.stringwidth(font, text)) or 0 }
		if text ~= "" then any = true end
	end
	if not any then return end
	local slot_w = #parts > 1 and math.ceil(U.stringwidth(font, "9C")) or 0
	for _, part in ipairs(parts) do
		part.slot = math.max(slot_w, part.w)
		total_w = total_w + part.slot
	end
	total_w = total_w + SPAN_GAP * (#parts - 1)
	dc:clip_push(ox + x, oy + y, box_w, box_h)
	local cur_x = align_flag == U.RIGHT and (x + math.max(0, box_w - total_w)) or x
	local limit = x + box_w
	for _, part in ipairs(parts) do
		if cur_x >= limit then break end
		if part.text ~= "" then
			local col = colors[part.role] or colors.muted
			local tx = cur_x + part.slot - part.w
			local draw_w = math.min(part.w, limit - tx)
			if draw_w > 0 then
				U.text(dc, ox, oy, part.text, tx, y, draw_w, box_h, col, font, U.LEFT + U.LAYOUTCENTER + U.CLIP)
			end
		end
		cur_x = cur_x + part.slot + SPAN_GAP
	end
	dc:clip_pop()
end

local function rows_redraw(ih, st, dc)
	local d = D(ih)
	if d.measured_w ~= st.w or d.measured_h ~= st.h then
		d.measured_w, d.measured_h = st.w, st.h
		rows_refresh(ih) -- RESIZE_CB
	end
	FlatScrollbar.sync(ih)
	local ox, oy, w, h = st.x, st.y, st.w, st.h
	local rh, scroll, view = rows_height(ih), rows_scrolled(ih), rows_view(ih)
	local header = rows_header(ih)
	local image_w, image_h = rows_image_size(ih)
	local widths = rows_column_widths(ih)
	local title_x = 12
	local bg = U.attr(ih, "BGCOLOR")
	local fg = U.attr(ih, "FGCOLOR")
	local font = U.font(ih)
	-- TITLEFONT: the title of a two-line row, a weight over its second line
	local title_font = U.attr(ih, "TITLEFONT")
	title_font = title_font and title_font ~= "" and Fonts.get(title_font) or font
	local placeholder = U.attr(ih, "PLACEHOLDERCOLOR")
	local marker = U.attr(ih, "ITEMMARKERCOLOR")
	local bgc = U.strcolor(bg, U.rgba(255, 255, 255, 255))
	local fgc = U.strcolor(fg, U.rgba(30, 30, 30, 255))
	local secondaryc = U.strcolor(U.attr(ih, "SECONDARYCOLOR"), fgc)
	local errorc = U.strcolor(U.attr(ih, "ERRORCOLOR"), secondaryc)
	local warningc = U.strcolor(U.attr(ih, "WARNINGCOLOR"), secondaryc)
	local infoc = U.strcolor(U.attr(ih, "INFOCOLOR"), secondaryc)
	local successc = U.strcolor(U.attr(ih, "SUCCESSCOLOR"), secondaryc)
	local markerc = U.strcolor(marker, fgc)
	local bits = U.has(ih, "ROWBITS_CB")
	local badge_font = U.bool(ih, "BADGES") and Badge.font(U.attr(ih, "FONT")) or nil
	local _, charheight = font:charsize()
	if bits then title_x = title_x + image_w + 8 end
	dc:clip_push(ox, oy, w, h)
	local corner = tonumber(require("core.imgui.Element").own(ih, "CORNERRADIUS")) or 0
	if corner > 0 then dc:fill(ox, oy, w, h, bgc, { radius = corner })
	else U.fill(dc, ox, oy, 0, 0, w - 1, h - 1, bgc) end
	if d.count == 0 then
		local empty, hint = U.attr(ih, "EMPTYTITLE"), U.attr(ih, "EMPTYHINT")
		if empty then U.text(dc, ox, oy, empty, 16, idiv(h, 2) - 22, w - 32, 26, fgc, font, U.CENTER + U.LAYOUTCENTER + U.ELLIPSIS) end
		if hint then U.text(dc, ox, oy, hint, 16, idiv(h, 2) + 5, w - 32, 22, secondaryc, font, U.CENTER + U.LAYOUTCENTER + U.ELLIPSIS) end
	end
	local first = idiv(scroll, rh) + 1
	local last = idiv(scroll + view - header, rh) + (view < h and 0 or 1)
	if last > d.count then last = d.count end
	for pos = first, last do
		local y, x, right = header + (pos - 1) * rh - scroll, 12, w - 12
		local text_color = fgc
		if not (y + rh <= 0 or y >= h) then
			local line = y + idiv(rh - charheight, 2) -- the driver draws from the top of the box it is given
			local title = rows_value(ih, "TITLE", pos)
			local image = rows_value(ih, "IMAGE", pos)
			local secondary = rh >= 44 and rows_value(ih, "SECONDARY", pos) or nil
			local action = rows_value(ih, "ACTIONTEXT", pos)
			local progress = rows_value(ih, "PROGRESS", pos)
			-- a row's badges lead its second line (Lunar's; they need the room of two lines)
			local badges = badge_font and rh >= 44 and rows_value(ih, "BADGES", pos) or nil
			if badges == "" then badges = nil end
			local two = secondary or badges
			local two_lines = idiv(rh - 37, 2) -- a 21 pixel title over a 16 pixel second line, centred
			if pos == d.selected then
				local fill = U.attr(ih, "PSCOLOR")
				local textps = U.attr(ih, "TEXTPSCOLOR")
				local fillc = U.strcolor(fill, bgc)
				local radius = U.int(ih, "ITEMRADIUS")
				if radius > 0 then FlatDraw.gradientBox(dc, ox, oy, 4, w - 5, y + 1, y + rh - 2, radius, fill, nil, true, bg, true)
				else U.fill(dc, ox, oy, 4, y, w - 5, y + rh - 1, fillc) end
				-- the marker: a slim rounded pill, a little softer than the text
				if marker then dc:fill(ox + 6, oy + y + 7, 2, rh - 14, Color.alpha(markerc, 0.85), { radius = 1 }) end
				if textps then text_color = U.strcolor(textps, fgc) end
			else
				-- the hover: the selection's shape (rounded by ITEMRADIUS), easing in and out
				-- like every other hover (motion "hover"; instant with motion off)
				local hc = motion.color(st, "hover" .. pos, pos == d.hover and U.strcolor(U.attr(ih, "HLCOLOR"), bgc) or nil, "hover")
				if hc then
					local radius = U.int(ih, "ITEMRADIUS")
					dc:fill(ox + 4, oy + y + 1, w - 9, rh - 2, hc, radius > 0 and { radius = radius } or nil)
				end
			end
			if bits then
				local pixels, stride = U.bits(ih, "ROWBITS_CB", pos, image_w, image_h)
				local image_y = y + idiv(rh - image_h, 2)
				local drawn = pixels and dc:bits(pixels, image_w, image_h, stride, ox + x, oy + image_y) or false
				if not drawn then U.fill(dc, ox, oy, x, image_y, x + image_w - 1, image_y + image_h - 1, U.strcolor(placeholder, bgc)) end
				x = x + image_w + 8
			elseif image then
				FlatDraw.image(dc, ox, oy, image, false, bg, x, y + idiv(rh - image_h, 2), image_w, image_h)
				x = x + image_w + 8
			end
			if action and pos == d.hover then
				right = right - 54
				U.text(dc, ox, oy, action, right, line, 54, charheight, text_color, font, U.RIGHT + U.LAYOUTCENTER + U.CLIP)
			end
			local span_colors = {
				error = errorc, warning = warningc, info = infoc, success = successc,
				muted = secondaryc, text = text_color,
			}
			for slot = ROWS_COLUMNS, 1, -1 do
				if widths[slot] > 0 then
					right = right - widths[slot]
					local spans = rows_value(ih, "COLUMN" .. slot .. "SPANS", pos)
					if spans and spans ~= "" then
						draw_column_spans(dc, ox, oy, spans, right, line, widths[slot] - 8, charheight, font,
							rows_column_flag(ih, slot), span_colors)
					else
						local value = rows_value(ih, "COLUMN" .. slot, pos)
						if value then
							U.text(dc, ox, oy, value, right, line, widths[slot] - 8, charheight, secondaryc, font,
								rows_column_flag(ih, slot) + U.LAYOUTCENTER + U.ELLIPSIS)
						end
					end
				end
			end
			if title then
				U.text(dc, ox, oy, title, x, two and y + two_lines or line, right - x - 12, two and 21 or charheight,
					text_color, two and title_font or font, U.LEFT + U.LAYOUTCENTER + U.ELLIPSIS)
			end
			local detail_x = x
			if badges then
				local left = x
				for word in badges:gmatch("[^|]+") do
					local bw, bh = Badge.size(badge_font, word)
					if left + bw > right - 12 then break end
					Badge.draw(dc, ox + left, oy + y + two_lines + 20 + idiv(charheight - bh, 2) + 1, word, pos == d.selected and text_color or secondaryc, badge_font)
					left = left + bw + Badge.GAP
				end
				if left > x then detail_x = left - Badge.GAP + Badge.AFTER end
			end
			if secondary then
				U.text(dc, ox, oy, secondary, detail_x, y + two_lines + 20, right - detail_x - 12, 16, secondaryc, font, U.LEFT + U.ELLIPSIS)
			end
			if progress and atoi(progress) > 0 then
				local value, bottom = math.min(atoi(progress), 100), y + rh - 4
				U.fill(dc, ox, oy, x, bottom, right - 1, bottom + 1, secondaryc)
				U.fill(dc, ox, oy, x, bottom, x + idiv((right - 1 - x) * value, 100), bottom + 1, markerc)
			end
			if U.attr(ih, "CARBONSTYLE") == "YES" then
				-- One subtle divider for every compact table, independent of its role.
				U.fill(dc, ox, oy, 0, y + rh - 1, w - 1, y + rh - 1,
					U.strcolor(U.attr(ih, "BORDERCOLOR"), secondaryc))
			end
			if d.focused and pos == d.selected and U.int(ih, "FOCUSFEEDBACK") ~= 0 then
				U.focusrect(dc, ox, oy, 4, y + 1, w - 5, y + rh - 2, fg)
			end
		end
	end
	if header > 0 then rows_draw_header(ih, dc, ox, oy, w, widths, title_x, corner) end
	-- a theme whose list is as light as the page round it draws the list's edge
	if U.bool(ih, "OUTLINE") then
		dc:rect(ox, oy, w, h, U.strcolor(U.attr(ih, "BORDERCOLOR"), secondaryc), { radius = corner, thickness = 1 })
	end
	dc:clip_pop()
end

local function set_posy(ih, v)
	local st = Element.state(ih)
	local maxy = math.max(0, U.int(ih, "YMAX") - U.int(ih, "DY"))
	st.attrs.POSY = tostring(math.max(0, math.min(v, maxy)))
	FlatScrollbar.sync(ih)
end

local function rows_select(ih, pos)
	local d = D(ih)
	if pos < 1 or pos > d.count then return iup.DEFAULT end
	if pos ~= d.selected then
		d.selected = pos
		U.call(ih, "ROW_ACTION_CB", pos)
		U.call(ih, "VALUECHANGED_CB")
	end
	if (pos - 1) * rows_height(ih) < U.int(ih, "POSY") then set_posy(ih, (pos - 1) * rows_height(ih))
	elseif pos * rows_height(ih) > U.int(ih, "POSY") + rows_view(ih) - rows_header(ih) then
		set_posy(ih, pos * rows_height(ih) - rows_view(ih) + rows_header(ih))
	end
	redraw(ih)
	return iup.DEFAULT
end
-- 0 is the title, 1 to ROWS_COLUMNS the columns.
local function rows_column_at(ih, x)
	local widths, right = rows_column_widths(ih), Element.state(ih).w - 12
	for slot = ROWS_COLUMNS, 1, -1 do
		if widths[slot] > 0 then
			right = right - widths[slot]
			if x >= right then return slot end
		end
	end
	return 0
end
local function rows_button(ih, button, pressed, x, y, status)
	local d, st = D(ih), Element.state(ih)
	local header = rows_header(ih)
	local pos = rows_at(ih, y)
	if pressed and button == iup.BUTTON1 and y < header then
		U.call(ih, "HEADER_CB", rows_column_at(ih, x))
		return iup.DEFAULT
	end
	if not pressed or y < header or pos < 1 or pos > d.count then return iup.DEFAULT end
	if button == iup.BUTTON3 then U.call(ih, "ROW_CONTEXT_CB", pos, "context"); return iup.DEFAULT end
	if button ~= iup.BUTTON1 then return iup.DEFAULT end
	rows_select(ih, pos)
	U.call(ih, "ROW_PART_CB", pos, (rows_value(ih, "ACTIONTEXT", pos) and x >= st.w - 66) and "action" or "row")
	if iup.isdouble(status) then U.call(ih, "ROW_ACTIVATE_CB", pos, "double") end
	return iup.DEFAULT
end
local function rows_motion(ih, x, y)
	local d = D(ih)
	local header = rows_header(ih)
	local pos, before = rows_at(ih, y), d.hover
	if y < header or pos > d.count then pos = 0 end
	if pos ~= before then
		d.hover = pos
		rows_touch(ih, before)
		rows_touch(ih, pos)
	end
	return iup.DEFAULT
end
local function rows_leave(ih)
	local before = D(ih).hover
	D(ih).hover = 0
	rows_touch(ih, before)
	return iup.DEFAULT
end
local function rows_focus(ih, focus) D(ih).focused = focus; redraw(ih); return iup.DEFAULT end
local function rows_up(ih) local s = D(ih).selected; return rows_select(ih, s > 1 and s - 1 or 1) end
local function rows_down(ih) return rows_select(ih, D(ih).selected + 1) end
local function rows_home(ih) return rows_select(ih, 1) end
local function rows_end(ih) return rows_select(ih, D(ih).count) end
local function rows_page(ih) return idiv(rows_view(ih) - rows_header(ih), rows_height(ih)) end
local function rows_pgup(ih)
	local pos = D(ih).selected - rows_page(ih)
	return rows_select(ih, pos < 1 and 1 or pos)
end
local function rows_pgdn(ih)
	local pos = D(ih).selected + rows_page(ih)
	return rows_select(ih, pos > D(ih).count and D(ih).count or pos)
end
local function rows_enter(ih)
	local s = D(ih).selected
	if s ~= 0 then U.call(ih, "ROW_ACTIVATE_CB", s, "enter") end
	return iup.IGNORE
end
-- rows_scroll: the rows moved under a still pointer, and no motion event will say so.
local function rows_rehover(ih, x, y)
	local d, st = D(ih), Element.state(ih)
	if not (x and y) then redraw(ih); return end
	local header = rows_header(ih)
	local pos = rows_at(ih, y)
	d.hover = (x >= 0 and x < st.w and y >= header and y < st.h and pos <= d.count) and pos or 0
	redraw(ih)
end
local function rows_wheel(ih, delta, x, y)
	local liney = U.int(ih, "LINEY")
	set_posy(ih, U.int(ih, "POSY") - math.floor(delta * (liney ~= 0 and liney or 1)))
	U.call(ih, "SCROLL_CB", 0, 0, U.int(ih, "POSY"))
	rows_rehover(ih, x, y)
	return iup.DEFAULT
end

local KEYS = {
	[iup.K_UP] = rows_up, [iup.K_DOWN] = rows_down, [iup.K_HOME] = rows_home, [iup.K_END] = rows_end,
	[iup.K_PGUP] = rows_pgup, [iup.K_PGDN] = rows_pgdn, [iup.K_CR] = rows_enter,
}

local function rows_event(ih, st, ev, rt)
	if ev.type == "press" or ev.type == "release" then
		rows_button(ih, ev.button == 1 and iup.BUTTON1 or ev.button == 2 and iup.BUTTON2 or iup.BUTTON3,
			ev.type == "press", ev.lx, ev.ly, ev.status or "")
		return true
	elseif ev.type == "move" or ev.type == "enter" then
		rows_motion(ih, ev.lx, ev.ly)
		return true
	elseif ev.type == "leave" then
		rows_leave(ih)
		return true
	elseif ev.type == "focus" then rows_focus(ih, true); return true
	elseif ev.type == "blur" then rows_focus(ih, false); return true
	elseif ev.type == "wheel" then
		-- a list that shows every row leaves the wheel to the pane it is in
		if U.int(ih, "YMAX") <= U.int(ih, "DY") then return false end
		rows_wheel(ih, ev.dy or 0, ev.lx, ev.ly)
		return true
	elseif ev.type == "key" then
		-- K_UP, K_DOWN... are callbacks in the C: only the plain key, as IUP looks them up
		local fn = KEYS[ev.key or 0]
		if fn then fn(ih); return true end
	end
	return false
end

local function relayout(name)
	return function(ih, st, value) st.attrs[name] = value; rows_refresh(ih); return false end
end

Classes.define{
	name = "flatrows", children = 0, focusable = true,
	expandDefault = "YES", -- a canvas (iCanvasCreateMethod: IUP_EXPAND_BOTH); rows_create keeps it
	visibleChildren = FlatScrollbar.visible_children,
	defaults = {
		BORDER = "NO", COUNT = "0", VALUE = "0", ROWHEIGHT = "32", ITEMRADIUS = "6", FOCUSFEEDBACK = "YES",
		IMAGESIZE = "16", BADGES = "NO", HEADER = "NO", HEADERHEIGHT = "28", SORTED = "NO", SORTCOLUMN = "0", SORTDIR = "ASC",
		FLATSCROLLBAR = "YES", OUTLINE = "NO", WHOLEROWS = "NO",
		-- rows_create
		EXPAND = "YES", SCROLLBAR = "YES", -- the flat bars show where XMAX/YMAX need them
	},
	callbacks = {
		ROWVALUE_CB = true, ROW_ACTION_CB = true, ROW_PART_CB = true, ROW_ACTIVATE_CB = true,
		ROW_CONTEXT_CB = true, VALUECHANGED_CB = true, ROWBITS_CB = true, HEADER_CB = true,
	},
	create = function(ih, st)
		D(ih)
		FlatScrollbar.create(ih)
	end,
	natural = function(ih) return 240, rows_height(ih) * 5 end,
	place = function(ih, st) -- RESIZE_CB
		local d = D(ih)
		if d.measured_w ~= st.w or d.measured_h ~= st.h then
			d.measured_w, d.measured_h = st.w, st.h
			rows_refresh(ih)
		end
	end,
	draw = rows_redraw,
	event = rows_event,
	set = {
		COUNT = rows_set_count,
		VALUE = rows_set_value,
		HEADER = relayout("HEADER"), HEADERHEIGHT = relayout("HEADERHEIGHT"), ROWHEIGHT = relayout("ROWHEIGHT"),
		WHOLEROWS = relayout("WHOLEROWS"),
		POSY = function(ih, st, value) st.attrs.POSY = value; return false end,
	},
	get = {
		COUNT = function(ih) return D(ih).count end,
		VALUE = function(ih) return D(ih).selected end,
		HOVER = function(ih) return D(ih).hover end,
		ACCESSIBLEVALUE = rows_get_accessible,
		VALUESTRING = rows_get_accessible,
	},
}

M._value = rows_value
return M
