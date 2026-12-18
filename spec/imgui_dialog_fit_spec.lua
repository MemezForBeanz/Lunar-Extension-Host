-- spec/imgui_dialog_fit_spec.lua -- secondary dialogs fit their content and their monitor.
--
-- A dialog asks for pixels while its text follows the display scale, and it may open on a
-- monitor smaller than it: both cut fields and buttons off. core.imgui.DialogFit sizes it
-- to its content, keeps it in the work area, and scrolls what is left over.

local Null = require("core.imgui.backend.Null")
local R = require("core.imgui.Runtime")
local Element = require("core.imgui.Element")
local Fit = require("core.imgui.DialogFit")
local iup = require("core.imgui.iup")

describe("DialogFit.constrain", function()
	local frame = { 8, 31, 8, 8 }
	it("leaves a window that fits where it is", function()
		assert.same({ 100, 100, 300, 200 }, { Fit.constrain({ 0, 0, 1920, 1040 }, frame, 100, 100, 300, 200) })
	end)
	it("cuts a window to the work area, frame included", function()
		assert.same({ 8, 31, 1008, 689 }, { Fit.constrain({ 0, 0, 1024, 728 }, frame, -50, 300, 1400, 900) })
	end)
	it("works on a monitor left of and above the main window", function()
		assert.same({ -1272, -769, 400, 300 }, { Fit.constrain({ -1280, -800, 1280, 760 }, frame, -1500, -900, 400, 300) })
		assert.same({ -408, -348, 400, 300 }, { Fit.constrain({ -1280, -800, 1280, 760 }, frame, 50, 50, 400, 300) })
	end)
end)

describe("secondary dialogs fit content and monitor", function()
	local B, main, work

	local function start(opts)
		opts = opts or {}
		B = Null.new({ w = opts.w or 1000, h = opts.h or 700, scale = opts.scale, dialog_windows = opts.panel ~= true, overlay_windows = opts.panel ~= true })
		work = opts.work or { 0, 0, 1920, 1040 }
		if not opts.panel then
			-- monitors side by side: `work`, then `second` to its right
			local window = B.window
			function B.window(op, x, ...)
				if op == "monitor" then
					local m = opts.second and x >= opts.second[1] and opts.second or work
					return m[1], m[2], m[3], m[4], m[1], m[2], m[3], m[4]
				end
				return window(op, x, ...)
			end
		end
		R.init(B)
		main = iup.dialog{ iup.vbox{ iup.label{ TITLE = "main page" } }, RASTERSIZE = (opts.w or 1000) .. "x" .. (opts.h or 700) }
		iup.Show(main); R.frame()
	end

	--- A form as the organization packs build theirs: labels, fields, an error line, buttons.
	local function form(attrs, fields)
		local rows, out = {}, {}
		for i = 1, fields or 3 do
			rows[#rows + 1] = iup.flatlabel{ TITLE = "Field " .. i }
			out[i] = iup.text{ EXPAND = "HORIZONTAL", VISIBLECOLUMNS = "20" }
			rows[#rows + 1] = iup.flatframe{ out[i], TITLE = "", EXPAND = "HORIZONTAL" }
		end
		out.err = iup.flatlabel{ TITLE = "", EXPAND = "HORIZONTAL" }
		out.ok = iup.flatbutton{ TITLE = "Save", PADDING = "12x6", CANFOCUS = "YES" }
		rows[#rows + 1] = out.err
		rows[#rows + 1] = iup.hbox{ iup.fill{}, out.ok }
		rows.MARGIN, rows.GAP = "12x12", "6"
		local init = { iup.vbox(rows), TITLE = "Form", MINBOX = "NO", MAXBOX = "NO", PARENTDIALOG = main }
		for k, v in pairs(attrs or {}) do init[k] = v end
		out.dlg = iup.dialog(init)
		return out
	end
	local function popup_window() local _, p = next(B.popups); return p end
	local function frames(n) for _ = 1, n or 2 do R.frame() end end
	local function whole(dlg, el)
		local d, e = Element.state(dlg), Element.state(el)
		return e.w > 0 and e.h > 0 and e.x >= 0 and e.y >= 0 and e.x + e.w <= d.w and e.y + e.h <= d.h
	end
	local function in_work(p, m)
		-- the frame the dialog class measures at 96 DPI: caption 23, sizing border 8
		return p.x - 8 >= m[1] and p.y - 31 >= m[2] and p.x + p.w + 8 <= m[1] + m[3] and p.y + p.h + 8 <= m[2] + m[4]
	end

	it("keeps the size a dialog asks for when its content fits", function()
		start()
		local f = form({ RASTERSIZE = "500x400" })
		iup.Show(f.dlg); frames()
		local st = Element.state(f.dlg)
		assert.same({ 484, 361 }, { st.w, st.h }) -- less the frame, as IUP does
		assert.is_nil(st.data.view)
	end)

	it("grows a dialog asked too small for its fields and buttons", function()
		start()
		for _, shrink in ipairs({ "YES", "NO" }) do
			local f = form({ RASTERSIZE = "300x90", SHRINK = shrink })
			iup.Show(f.dlg); frames()
			assert.is_true(whole(f.dlg, f.ok), "SHRINK=" .. shrink)
			assert.is_true(whole(f.dlg, f[3]))
			iup.Destroy(f.dlg)
		end
	end)

	it("opens larger at a higher display scale, with everything in view", function()
		start({ scale = 1.5 })
		local f = form({ RASTERSIZE = "320x200", SHRINK = "YES" })
		iup.Show(f.dlg); frames()
		assert.is_true(whole(f.dlg, f.ok))
		assert.is_true(Element.state(f.dlg).h > 200)
		R.init(Null.new({ w = 800, h = 600 })) -- the display scale is global: back to 100 %
	end)

	it("follows a display scale that changes while it shows", function()
		start()
		local f = form({ RASTERSIZE = "320x260", SHRINK = "YES" })
		iup.Show(f.dlg); frames()
		B.dpi_scale = 2
		frames()
		assert.is_true(whole(f.dlg, f.ok))
		assert.is_nil(Element.state(f.dlg).data.view)
		B.dpi_scale = 1; frames()
	end)

	it("grows when an error line appears, instead of pushing the buttons out", function()
		start()
		local f = form({ RESIZE = "NO" })
		iup.Show(f.dlg); frames()
		local before = Element.state(f.dlg).h
		iup.SetAttribute(f.err, "TITLE", "That didn't work.\nThe server said no.\nTry again\nlater")
		iup.Refresh(f.dlg); frames()
		assert.is_true(Element.state(f.dlg).h > before)
		assert.is_true(whole(f.dlg, f.ok))
		assert.equal(Element.state(f.dlg).h, popup_window().h)
	end)

	it("keeps a dialog inside its monitor's work area", function()
		start({ work = { -100, -50, 800, 500 } })
		local f = form({ RASTERSIZE = "1200x900", SHRINK = "YES" })
		iup.Show(f.dlg); frames()
		assert.is_true(in_work(popup_window(), work))
		assert.is_true(whole(f.dlg, f.ok))
		iup.Destroy(f.dlg); frames()
		local g = form({ RASTERSIZE = "400x300" })
		iup.ShowXY(g.dlg, 5000, 5000); frames()
		assert.is_true(in_work(popup_window(), work))
	end)

	it("scrolls what a small monitor has no room for, and the wheel and Tab reach it", function()
		start({ work = { 0, 0, 800, 320 } })
		local f = form({}, 8)
		iup.Show(f.dlg); frames()
		local st, p = Element.state(f.dlg), popup_window()
		assert.is_true(in_work(p, work))
		assert.is_table(st.data.view)
		assert.is_nil(st.data.wsb.h) -- its width fits: only the one bar
		assert.is_false(whole(f.dlg, f.ok))
		-- the wheel over a field that does not use it
		for _ = 1, 40 do
			B.queue({ events = { { type = "wheel", x = p.x + 30, y = p.y + 30, dx = 0, dy = -1 } } }); R.frame()
		end
		frames()
		assert.is_true(whole(f.dlg, f.ok))
		-- and the button takes a click where it is drawn
		local hits, b = 0, Element.state(f.ok)
		f.ok.flat_action = function() hits = hits + 1 end
		local x, y = p.x + b.x + 5, p.y + b.y + 5
		B.queue({ events = { { type = "press", button = 1, x = x, y = y } } }); R.frame()
		B.queue({ events = { { type = "release", button = 1, x = x, y = y } } }); R.frame()
		assert.equal(1, hits)
		-- keyboard focus brings a field back into view
		iup.SetFocus(f[1]); frames()
		assert.is_true(whole(f.dlg, f[1]))
		iup.SetFocus(f[8]); frames()
		assert.is_true(whole(f.dlg, f[8]))
	end)

	it("reveals the control that has focus, not one a later press replaced", function()
		start({ work = { 0, 0, 800, 320 } })
		local f = form({}, 8)
		iup.Show(f.dlg); frames()
		local p, b = popup_window(), Element.state(f[1])
		local press = { type = "press", button = 1, x = p.x + b.x + 5, y = p.y + b.y + 5 }
		local release = { type = "release", button = 1, x = press.x, y = press.y }
		iup.SetFocus(f[8])
		B.queue({ events = { press } }); R.frame(); B.queue({ events = { release } }); frames()
		assert.equal(0, Element.state(f.dlg).data.scroll_y or 0)
		-- a press whose callback moves focus on still shows where it went
		f[1].button_cb = function() iup.SetFocus(f[8]) end
		B.queue({ events = { press } }); R.frame(); B.queue({ events = { release } }); frames()
		assert.is_true(whole(f.dlg, f[8]))
	end)

	it("stops scrolling when its content is detached", function()
		start({ work = { 0, 0, 800, 320 } })
		local f = form({}, 8)
		iup.Show(f.dlg); frames()
		local st = Element.state(f.dlg)
		assert.is_table(st.data.view)
		iup.Detach(iup.GetChild(f.dlg, 0)); frames()
		assert.is_nil(st.data.view)
		assert.is_nil(st.data.wsb and st.data.wsb.v)
	end)

	it("keeps to MAXSIZE and scrolls the rest", function()
		start()
		local f = form({ MAXSIZE = "400x200" }, 8)
		iup.Show(f.dlg); frames()
		local p = popup_window()
		assert.is_true(p.w + 16 <= 400 and p.h + 39 <= 200)
		assert.is_true(p.limits.min_w <= 400 and p.limits.min_h <= 200)
		assert.is_table(Element.state(f.dlg).data.view)
	end)

	it("drags the dialog's own scroll bar", function()
		start({ work = { 0, 0, 800, 320 } })
		local f = form({}, 8)
		iup.Show(f.dlg); frames()
		local st, p = Element.state(f.dlg), popup_window()
		local bar = st.data.wsb.v
		local x, y = p.x + bar.x + 8, p.y + bar.y + 20
		B.queue({ events = { { type = "press", button = 1, x = x, y = y } } }); R.frame()
		B.queue({ events = { { type = "move", x = x, y = y + 2000 } } }); R.frame()
		B.queue({ events = { { type = "move", x = x, y = p.y + bar.y + bar.h } } }); R.frame()
		B.queue({ events = { { type = "release", button = 1, x = x, y = p.y + bar.y + bar.h } } }); frames()
		assert.is_true(whole(f.dlg, f.ok))
	end)

	it("does not let the user drag a dialog smaller than its content", function()
		start()
		local f = form({ RASTERSIZE = "500x400", SHRINK = "YES" })
		iup.Show(f.dlg); frames()
		local p, st = popup_window(), Element.state(f.dlg)
		local l = p.limits
		assert.equal(st.data.need_w + 16, l.min_w)
		assert.equal(st.data.need_h + 39, l.min_h)
		p.w, p.h = l.min_w - 16, l.min_h - 39
		frames()
		assert.is_true(whole(f.dlg, f.ok)); assert.is_true(whole(f.dlg, f[3]))
		assert.is_nil(st.data.view)
	end)

	it("caps MINSIZE at the work area", function()
		start({ work = { 0, 0, 640, 400 } })
		local f = form({ RASTERSIZE = "860x560", MINSIZE = "820x500", SHRINK = "YES" })
		iup.Show(f.dlg); frames()
		local l = popup_window().limits
		assert.same({ 640, 400 }, { l.min_w, l.min_h })
		assert.is_true(in_work(popup_window(), work))
	end)

	it("keeps the size and place the user gave it when it shows again", function()
		start()
		local f = form({ RASTERSIZE = "500x400" })
		iup.Show(f.dlg); frames()
		local p = popup_window()
		p.x, p.y, p.w, p.h = 60, 70, 640, 480
		frames()
		iup.Hide(f.dlg); frames()
		iup.Show(f.dlg); frames()
		assert.same({ 60, 70, 640, 480 }, { p.x, p.y, p.w, p.h })
		iup.SetAttribute(f.dlg, "RASTERSIZE", "520x420"); frames()
		assert.same({ 504, 381 }, { p.w, p.h }) -- a size the code sets wins again
	end)

	it("leaves a dialog where the user puts it, until it is on another monitor", function()
		local second = { 1920, 0, 800, 480 }
		start({ second = second })
		local f = form({ RASTERSIZE = "900x600", SHRINK = "YES" })
		iup.Show(f.dlg); frames()
		local p = popup_window()
		p.x = -300; R.frame(); B.advance(1); frames()
		assert.equal(-300, p.x) -- half off its own monitor: the user's choice
		p.x, p.y = 2100, 200; R.frame()
		assert.equal(2100, p.x) -- not while it may still be moving
		B.advance(1); frames()
		assert.is_true(in_work(p, second))
		assert.is_true(whole(f.dlg, f.ok))
	end)

	it("fits a window whose resize put it on another monitor", function()
		local second = { 1920, 0, 800, 480 }
		start({ second = second })
		local f = form({ RASTERSIZE = "400x700", SHRINK = "YES" })
		iup.Show(f.dlg); frames()
		local p = popup_window()
		p.x, p.y = 1500, 100; R.frame(); B.advance(1); frames()
		assert.equal(1500, p.x)
		p.w = 1000; R.frame(); B.advance(1); frames()
		assert.is_true(in_work(p, second))
	end)

	it("leaves borderless windows alone", function()
		start({ work = { 0, 0, 640, 400 } })
		local d = iup.dialog{ iup.vbox{ iup.label{ TITLE = "a palette" } }, RASTERSIZE = "700x500",
			BORDER = "NO", MENUBOX = "NO", MINBOX = "NO", MAXBOX = "NO", RESIZE = "NO", PARENTDIALOG = main }
		iup.Show(d); frames()
		assert.same({ 700, 500 }, { popup_window().w, popup_window().h })
	end)

	it("keeps a dialog drawn inside the main window inside it", function()
		start({ panel = true, w = 500, h = 300 })
		local f = form({}, 8)
		iup.Show(f.dlg); frames()
		local st = Element.state(f.dlg)
		assert.is_true(st.data.oy >= 0 and st.data.oy + st.h <= 300)
		assert.is_table(st.data.view)
	end)

	it("moves a panel back inside a main window that shrank, and leaves one that fits", function()
		start({ panel = true })
		local f = form({ RASTERSIZE = "300x300" })
		iup.Show(f.dlg); frames()
		local st, ms = Element.state(f.dlg), Element.state(main)
		local x, w = st.data.ox, st.w
		B.queue({ w = 900 }); frames()
		assert.same({ x, w }, { st.data.ox, st.w })
		B.queue({ w = 500 }); frames()
		assert.equal(500, ms.w)
		assert.is_true(st.data.ox + st.w <= 500)
	end)

	it("wraps a long message rather than running off the monitor", function()
		start({ work = { 0, 0, 640, 480 } })
		local text = ("The file could not be saved because the folder is read only. "):rep(8)
		local t = iup.timer{ TIME = 10 }
		local seen
		t.action_cb = function()
			t.run = "NO"
			local p = popup_window()
			local ds = R.dialogs(); local d = ds[#ds]
			seen = { fits = p.x >= 0 and p.x + p.w <= 640 and p.y >= 0 and p.y + p.h <= 480, view = Element.state(d).data.view }
			iup.Hide(d)
			return iup.DEFAULT
		end
		t.run = "YES"
		iup.Message("Save", text)
		assert.is_true(seen.fits)
		assert.is_nil(seen.view)
	end)
end)
