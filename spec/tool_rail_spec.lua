local ToolRail = require("core.ui.ToolRail")
local View = require("core.ui.TabStripView")

local function fixture()
	local iup = { DEFAULT = 0, IGNORE = -1, BUTTON1 = 1 }
	local function widget(def)
		def.children = def.children or {}
		return def
	end
	iup.flattabs, iup.vbox, iup.fill = widget, widget, widget
	function iup.GetAttribute(w, k) return w[k] end
	function iup.SetAttribute(w, k, v) w[k] = v end
	function iup.GetAttributeId(w, k, n) return w[k .. n] end
	function iup.SetAttributeId(w, k, n, v) w[k .. n] = v end
	function iup.GetChild(w, n) return w.children[n + 1] end
	function iup.Append(w, child) w.children[#w.children + 1] = child; child.parent = w end
	function iup.Destroy(w)
		for i, child in ipairs(w.parent.children) do if child == w then table.remove(w.parent.children, i); break end end
	end
	function iup.Map(w) w.WID = "mapped" end
	function iup.Update() end
	function iup.Refresh() end
	function iup.ConvertXYToPos() return 1 end
	local a = { toolbar = "top", HOSTTABOWNERID = "a" }
	local child = { HOSTTABOWNERID = "b" }
	local group = { toolbar = "left", TABTYPE = "TOP", children = { child } }
	local settings = { toolbar = "top", settings = true }
	local root = widget({ children = { a, group, settings }, VALUEPOS = "0", TABTITLE0 = "Top",
		TABTITLE1 = "Tools", TABTITLE2 = "Settings", TABIMAGE1 = "tool-icon" })
	local saved = {}
	local storage = { get = function(_, k) return saved[k] end,
		set = function(_, k, v) saved[k] = v end, save = function() end }
	local groups = { _children = function(_, strip) return strip.children end,
		toolbarOf = function(_, page) return page.toolbar end,
		isGroupStrip = function(_, page) return page.children ~= nil end,
		setActiveRoot = function() end,
		reveal = function(_, page)
			for i, node in ipairs(root.children) do if page == node then root.VALUEPOS = tostring(i - 1); return true end end
		end }
	local rail = ToolRail.new({ iup = iup, main = root, settings = storage, icon = function(name) return name end,
		is_settings = function(page) return page.settings end })
	rail:connect({ groups = groups })
	rail:refresh()
	return rail, root, group, iup, saved
end

describe("core.ui.ToolRail", function()
	describe("statusOf", function()
		it("says nothing for a tab with no work", function()
			assert.is_nil(ToolRail.statusOf({ { tab = "a", state = "ok" } }, "a"))
			assert.is_nil(ToolRail.statusOf({ { tab = "b", state = "running" } }, "a"))
			assert.is_nil(ToolRail.statusOf({ { tab = "a", state = "running" } }, nil))
		end)

		it("shows a failure until it has been seen", function()
			assert.equal("failed", ToolRail.statusOf({ { tab = "a", state = "failed" } }, "a"))
			assert.is_nil(ToolRail.statusOf({ { tab = "a", state = "failed", viewed = true } }, "a"))
		end)

		it("lets running work win over an unseen failure", function()
			assert.equal("running", ToolRail.statusOf({
				{ tab = "a", state = "failed" }, { tab = "a", state = "running" },
			}, "a"))
		end)
	end)

	describe("independent toolbar", function()
		it("shows only sidebar roots and leaves their nested strips horizontal", function()
			local rail, root, group = fixture()
			local strip = rail:widget()
			assert.equal("NO", strip.TABVISIBLE0)
			assert.equal("YES", strip.TABVISIBLE1)
			assert.equal("NO", strip.TABVISIBLE2)
			assert.equal("tool-icon", strip.TABIMAGE1)
			assert.equal("TOP", group.TABTYPE)
			assert.is_nil(root.TABTYPE)
			assert.equal(1, #group.children)
		end)
		it("starts compact and remembers expansion from its bottom control", function()
			local rail, _, _, _, saved = fixture()
			assert.equal("48", rail:widget().TABSBREADTH)
			rail:widget():extrabutton_cb(2, 0)
			assert.equal("176", rail:widget().TABSBREADTH)
			assert.is_false(saved.tool_rail_collapsed)
			rail:themeChanged()
			assert.equal("176", rail:widget().TABSBREADTH)
		end)
		it("temporarily folds the expanded rail on compact screens", function()
			local rail, _, _, _, saved = fixture()
			rail:toggle()
			rail:fit(780)
			assert.equal(ToolRail.NARROW, rail:width())
			assert.is_false(saved.tool_rail_collapsed)
			rail:fit(1300)
			assert.equal(ToolRail.WIDE, rail:width())
			rail:fit(780)
			rail:toggle()
			rail:fit(1300)
			assert.equal(ToolRail.WIDE, rail:width())
		end)
		it("selects sidebar roots by their visible ordinal", function()
			local rail, root = fixture()
			assert.is_true(rail:jump(1))
			assert.equal("1", root.VALUEPOS)
			assert.is_false(rail:jump(2))
		end)
		it("keeps top and left selection tied to the same content", function()
			local rail, root, _, iup = fixture()
			local top = iup.flattabs({})
			local view = View.new({ iup = iup, root = root, strip = top,
				is_hidden = function(page) return page.settings or page.toolbar == "left" end })
			view:sync(root.children)
			assert.equal("YES", top.TABVISIBLE0)
			assert.equal("NO", top.TABVISIBLE1)
			root.VALUEPOS = "1"
			view:sync(root.children); rail:refresh()
			assert.is_true(view._away)
			assert.is_false(rail._view._away)
			assert.equal("1", rail:widget().VALUEPOS)
		end)
	end)

	describe("shortcuts in an empty sidebar", function()
		local function shortcuts(ran)
			local list = {}
			for i, name in ipairs({ "search", "activity", "settings" }) do
				list[i] = { icon = name, title = name:upper(), tip = name .. " tip", run = function() ran[#ran + 1] = name end }
			end
			return list
		end
		local function empty()
			local rail, root, group, iup = fixture()
			local ran = {}
			group.toolbar = "top"
			rail:connect({ groups = rail._groups, shortcuts = shortcuts(ran) })
			rail:refresh()
			return rail, group, ran, iup, root
		end
		it("show icons alone while the rail is collapsed", function()
			local rail = empty()
			local strip = rail:widget()
			assert.equal("5", strip.EXTRABUTTONS)
			assert.equal("", strip.EXTRATITLE3)
			rail:toggle()
			assert.equal("5", strip.EXTRABUTTONS)
			assert.equal("New group", strip.EXTRATITLE1)
			assert.equal("SEARCH", strip.EXTRATITLE3)
			assert.equal("search", strip.EXTRAIMAGE3)
			assert.equal("settings tip", strip.EXTRATIP5)
			rail:fit(780)                       -- a narrow window folds the rail
			assert.equal("", strip.EXTRATITLE3)
			rail:fit(1300)
			assert.equal("SEARCH", strip.EXTRATITLE3)
		end)
		it("give way to the first sidebar tab and come back after the last", function()
			local rail, group = empty()
			rail:toggle()
			group.toolbar = "left"
			rail:refresh()
			assert.equal("2", rail:widget().EXTRABUTTONS)
			assert.equal("YES", rail:widget().TABVISIBLE1)
			group.toolbar = "top"
			rail:refresh()
			assert.equal("5", rail:widget().EXTRABUTTONS)
		end)
		it("say when they come and go, so the status bar can offer Settings instead", function()
			local rail, group = empty()
			local told = {}
			rail:connect({ groups = rail._groups, shortcuts = shortcuts({}), on_shortcuts = function(shown) told[#told + 1] = shown end })
			rail:refresh()
			group.toolbar = "left"
			rail:refresh()
			group.toolbar = "top"
			rail:refresh()
			assert.same({ true, false, true }, told)
		end)
		it("run on release and leave the rail's own buttons alone", function()
			local rail, _, ran = empty()
			local strip = rail:widget()
			rail:toggle()
			strip:extrabutton_cb(3, 1)
			assert.same({}, ran)
			for id = 3, 5 do strip:extrabutton_cb(id, 0) end
			assert.same({ "search", "activity", "settings" }, ran)
			strip:extrabutton_cb(2, 0)
			assert.equal(ToolRail.NARROW, rail:width())
		end)
		it("take New group's theme colours", function()
			local rail = empty()
			local strip = rail:widget()
			strip.EXTRAFORECOLOR1, strip.EXTRAHIGHCOLOR1 = "1 2 3", "4 5 6"
			rail:themeChanged()
			for id = 3, 5 do
				assert.equal("1 2 3", strip["EXTRAFORECOLOR" .. id])
				assert.equal("4 5 6", strip["EXTRAHIGHCOLOR" .. id])
			end
		end)
		it("stack under New group, leave the crescent its room, and drop out of a short rail", function()
			local Null = require("core.imgui.backend.Null")
			local Fonts, Element = require("core.imgui.Fonts"), require("core.imgui.Element")
			local tabs = require("core.imgui.widgets.flattabs")
			local real = require("core.imgui.iup")
			Fonts.backend = Null.new(); Fonts.reset()
			Element.globals.DEFAULTFONT = "Segoe UI, 10"
			local root = real.flattabs({})
			local rail = ToolRail.new({ iup = real, main = root, icon = function() end, is_settings = function() end,
				settings = { get = function() return false end } })
			local strip = rail:widget()
			local st = Element.state(strip)
			local function height(h)
				st.x, st.y, st.w, st.h = 0, 0, ToolRail.WIDE, h
				rail:refresh()
				return real.GetAttribute(strip, "EXTRABUTTONS"), tabs.extraRects(strip)
			end
			rail:connect({ groups = { _children = function() return {} end }, shortcuts = shortcuts({}) })
			local count, rects = height(600)
			assert.equal("5", count)
			local row = rects[1][4]
			for i, id in ipairs({ 1, 3, 4, 5 }) do
				assert.equal((i - 1) * row, rects[id][2])
				assert.equal(ToolRail.WIDE, rects[id][3])
			end
			assert.equal(600 - 5 * row, rail:room())
			assert.equal("5", (height(5 * row)))
			assert.equal("2", (height(5 * row - 1)))
			assert.equal("5", (height(600)))
		end)
		it("keeps the collapsed rail to its core shortcuts and sections the extended one, without the tab groups", function()
			local rail, _, group = fixture()
			local ran, mode_dark, settings_open = {}, true, false
			group.toolbar = "top"
			rail:connect({
				groups = rail._groups,
				add_section = "Workspace",
				shortcuts = {
					{ icon = "list--checked", title = "Activity",
						run = function() ran[#ran + 1] = "activity" end },
					{ icon = "terminal", title = "Terminal", expanded_only = true,
						run = function() ran[#ran + 1] = "terminal" end },
					{ icon = "light", title = function() return mode_dark and "Light mode" or "Dark mode" end,
						section = "View", expanded_only = true, run = function() mode_dark = not mode_dark end },
					{ icon = "update-now", title = "Check for updates", section = "App", expanded_only = true,
						run = function() ran[#ran + 1] = "updates" end },
					{ icon = "settings", title = "Settings", selected = function() return settings_open end,
						run = function() ran[#ran + 1] = "settings" end },
				},
			})
			rail:refresh()
			local strip = rail:widget()
			-- Collapsed: "+", the foot, Activity and Settings; no section headers
			assert.equal("4", strip.EXTRABUTTONS)
			assert.is_nil(strip.EXTRASECTION1)
			assert.equal("NO", strip.EXTRAVALUE4)
			-- the open Settings shows chosen in the collapsed rail too
			settings_open = true
			rail:refresh()
			assert.equal("YES", strip.EXTRAVALUE4)
			strip:extrabutton_cb(3, 0)
			assert.same({ "activity" }, ran)
			-- Extended: every shortcut in its section; the tab groups are not listed again
			rail:toggle()
			assert.equal("7", strip.EXTRABUTTONS)
			assert.equal("Workspace", strip.EXTRASECTION1)
			assert.equal("Activity", strip.EXTRATITLE3)
			assert.equal("Terminal", strip.EXTRATITLE4)
			assert.equal("View", strip.EXTRASECTION5)
			assert.equal("Light mode", strip.EXTRATITLE5)
			assert.equal("App", strip.EXTRASECTION6)
			assert.equal("Settings", strip.EXTRATITLE7)
			assert.equal("YES", strip.EXTRAVALUE7)
			for id = 3, 7 do assert.are_not.equal("Top", strip["EXTRATITLE" .. id]) end
			strip:extrabutton_cb(6, 0)
			assert.same({ "activity", "updates" }, ran)
			-- a title can follow the mode
			strip:extrabutton_cb(5, 0)
			rail:themeChanged()
			assert.equal("Dark mode", strip.EXTRATITLE5)
			-- collapsing drops the extended-only entries and the headers
			rail:toggle()
			assert.equal("4", strip.EXTRABUTTONS)
			assert.is_nil(strip.EXTRASECTION1)
		end)
	end)

	describe("the extended state's own elements", function()
		-- a motion director that runs each animation only when told
		local function director()
			local d = { running = {} }
			function d:animate(spec)
				for i = #self.running, 1, -1 do
					if self.running[i].target == spec.target then
						local old = table.remove(self.running, i)
						if old.on_done then old.on_done(false) end
					end
				end
				self.running[#self.running + 1] = spec
				return spec
			end
			function d:cancel(scope)
				for i = #self.running, 1, -1 do
					if self.running[i].target == scope.target then
						local old = table.remove(self.running, i)
						if old.on_done then old.on_done(false) end
					end
				end
			end
			function d:finish()
				local spec = table.remove(self.running, 1)
				if spec.on_frame then spec.on_frame(spec.to, 1) end
				if spec.on_done then spec.on_done(true) end
				return spec
			end
			return d
		end
		it("refits pages once the sidebar finishes moving in either direction", function()
			local rail, widths = fixture(), {}
			rail:connect({ groups = rail._groups, on_layout = function() widths[#widths + 1] = rail:width() end })
			rail._motion = director()
			rail:toggle()
			assert.same({}, widths)
			rail._motion:finish()
			rail:toggle()
			rail._motion:finish()
			rail._motion = nil
			rail:toggle()
			assert.same({ ToolRail.WIDE, ToolRail.NARROW, ToolRail.WIDE }, widths)
		end)
		it("settle in only after the rail has finished extending, and leave as it starts to collapse", function()
			local rail, root, _, iup = fixture()
			local motion, settled = director(), {}
			rail._motion = motion
			rail._on_settled = function(k) settled[#settled + 1] = k end
			rail:toggle()                       -- extend
			assert.same({ 0 }, settled)         -- nothing yet while the width moves
			local width = motion:finish()
			assert.equal(176, width.to)
			local settle = motion.running[1]
			assert.equal(ToolRail.SETTLE_MS, settle.duration)
			motion:finish()
			assert.equal(1, settled[#settled])
			rail:toggle()                       -- collapse: gone at once
			assert.equal(0, settled[#settled])
			assert.equal(48, motion.running[1].to)
		end)
		it("stops an extension reversed before its first frame", function()
			local rail = fixture()
			local motion = director()
			rail._motion = motion
			rail:toggle()                       -- extend: queued, no frame yet
			rail:toggle()                       -- and straight back
			for _, spec in ipairs(motion.running) do assert.not_equal(176, spec.to) end
			assert.is_true(rail._collapsed)
			assert.equal(48, rail:width())
		end)
				it("reports the room below its entries from its layout", function()
			local rail = fixture()
			assert.equal("number", type(rail:room()))
		end)
	end)
end)
