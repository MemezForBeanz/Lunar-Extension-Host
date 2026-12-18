local Null = require("core.imgui.backend.Null")
local Fonts = require("core.imgui.Fonts")
local Draw = require("core.imgui.Draw")
local Element = require("core.imgui.Element")
local iup = require("core.imgui.iup")

describe("ImGui raw widgets", function()
	local B, dc, rt, raw
	before_each(function()
		B = Null.new(); Fonts.backend = B; Fonts.reset()
		Element.globals.DEFAULTFONT = "Segoe UI, 10"
		Element.globals.DLGBGCOLOR = "240 240 240"
		Element.globals.DLGFGCOLOR = "0 0 0"
		dc = Draw.new(B); dc:begin(800, 600)
		rt = { backend = B, redraw = function() end, capture = function() end, release = function() end, setFocus = function() end }
		raw = require("core.imgui.native.iupraw")
	end)

	it("binds virtual rows and only queries visible rows", function()
		local seen = {}
		local w = raw.flatrows(); iup.SetAttribute(w, "COUNT", 1000)
		raw.bindrows(w, { value = function(pos, field) seen[#seen + 1] = { pos, field }; return field .. pos end })
		local st = Element.state(w); st.x, st.y, st.w, st.h = 0, 0, 300, 64
		require("core.imgui.Classes").get("flatrows").draw(w, st, dc, rt)
		assert.is_true(#seen < 20)
		local found = false
		for _, item in ipairs(seen) do if item[2] == "TITLE" and item[1] == 1 then found = true end end
		assert.is_true(found)
	end)

	it("handles segmented selection and seek callbacks", function()
		local selected, seeked
		local seg = raw.flatsegmented(); iup.SetAttribute(seg, "COUNT", 3)
		raw.bindsegmented(seg, { changed = function(pos) selected = pos end })
		local ss = Element.state(seg); ss.x, ss.y, ss.w, ss.h = 0, 0, 300, 32
		local cls = require("core.imgui.Classes").get("flatsegmented")
		cls.event(seg, ss, { type = "press", button = 1, lx = 210, ly = 10 }, rt)
		assert.equals(2, selected)
		local seek = raw.flatseek(); iup.SetAttribute(seek, "MAX", "100")
		raw.bindseek(seek, { seek = function(v) seeked = v end })
		local ks = Element.state(seek); ks.x, ks.y, ks.w, ks.h = 0, 0, 100, 24
		require("core.imgui.Classes").get("flatseek").event(seek, ks, { type = "press", button = 1, lx = 50, ly = 10 }, rt)
		require("core.imgui.Classes").get("flatseek").event(seek, ks, { type = "release", button = 1, lx = 50, ly = 10 }, rt)
		assert.equals(51, math.floor(seeked + .5)) -- seek_value_at: 100 * (50 - 7) / (92 - 7)
	end)

	it("leads a segment's title with its image, the two centred together", function()
		local seg = raw.flatsegmented(); iup.SetAttribute(seg, "COUNT", 2)
		iup.SetAttribute(seg, "TITLE0", "First"); iup.SetAttribute(seg, "TITLE1", "Second")
		local handle = iup.imagergba({ WIDTH = 16, HEIGHT = 16, PIXELS = string.rep("\255", 16 * 16 * 4) })
		iup.SetAttribute(seg, "IMAGE1", handle)
		local ss = Element.state(seg); ss.x, ss.y, ss.w, ss.h = 0, 0, 300, 32
		local images, texts = {}, {}
		local fake = setmetatable({ image = function(_, _, x) images[#images + 1] = x end,
			text = function(_, s, x) texts[s] = x end }, { __index = function() return function() end end })
		require("core.imgui.Classes").get("flatsegmented").draw(seg, ss, fake, rt)
		assert.equals(1, #images)
		assert.is_true(images[1] > 150 and images[1] < 300)
		assert.equals(images[1] + 16 + 6, texts.Second)
	end)

	it("stops an image wider than its segment at the segment's edge", function()
		local seg = raw.flatsegmented(); iup.SetAttribute(seg, "COUNT", 2)
		iup.SetAttribute(seg, "TITLE0", "First"); iup.SetAttribute(seg, "TITLE1", "Second")
		iup.SetAttribute(seg, "IMAGE0", iup.imagergba({ WIDTH = 96, HEIGHT = 16, PIXELS = string.rep("\255", 96 * 16 * 4) }))
		local ss = Element.state(seg); ss.x, ss.y, ss.w, ss.h = 0, 0, 176, 32
		local clip, texts = nil, {}
		local fake = setmetatable({ clip_push = function(_, x, _, w) clip = { x, x + w } end, clip_pop = function() clip = nil end,
			image = function() assert.same({ 0, 88 }, clip) end,
			text = function(_, s) texts[s] = true end }, { __index = function() return function() end end })
		require("core.imgui.Classes").get("flatsegmented").draw(seg, ss, fake, rt)
		assert.is_nil(texts.First) -- no room left for it
		assert.is_true(texts.Second)
	end)

	it("follows a segment's title with its end image, and shortens the title for both", function()
		local seg = raw.flatsegmented(); iup.SetAttribute(seg, "COUNT", 2)
		iup.SetAttribute(seg, "TITLE0", "First"); iup.SetAttribute(seg, "TITLE1", "Second")
		local pixels = string.rep("\255", 16 * 16 * 4)
		iup.SetAttribute(seg, "IMAGE0", iup.imagergba({ WIDTH = 16, HEIGHT = 16, PIXELS = pixels }))
		iup.SetAttribute(seg, "ENDIMAGE0", iup.imagergba({ WIDTH = 16, HEIGHT = 16, PIXELS = pixels }))
		local ss = Element.state(seg); ss.x, ss.y, ss.w, ss.h = 0, 0, 300, 32
		local images, texts
		local fake = setmetatable({ image = function(_, _, x) images[#images + 1] = x end,
			text = function(_, s, x, _, w) texts[s] = { x = x, w = w } end }, { __index = function() return function() end end })
		local draw = require("core.imgui.Classes").get("flatsegmented").draw
		images, texts = {}, {}
		draw(seg, ss, fake, rt)
		assert.equals(2, #images)
		assert.equals(images[1] + 16 + 6, texts.First.x)
		assert.equals(images[2], texts.First.x + texts.First.w + 6)
		assert.is_true(images[2] + 16 <= 150)
		-- too narrow for its words: both marks stay inside the option
		iup.SetAttribute(seg, "TITLE0", string.rep("A long title ", 8)); images, texts = {}, {}
		draw(seg, ss, fake, rt)
		assert.is_true(images[1] >= 0 and images[2] + 16 <= 150)
	end)

	it("draws a row's badges before its second line, and asks only a list that has them", function()
		local asked, texts = {}, {}
		local w = raw.flatrows(); iup.SetAttribute(w, "COUNT", 1); iup.SetAttribute(w, "ROWHEIGHT", 46)
		raw.bindrows(w, { value = function(_, field)
			asked[field] = true
			return ({ TITLE = "Title", SECONDARY = "where", BADGES = "Hub|SCAN" })[field]
		end })
		local st = Element.state(w); st.x, st.y, st.w, st.h = 0, 0, 300, 92
		local fake = setmetatable({ text = function(_, s, x) texts[s] = x end }, { __index = function() return function() end end })
		local draw = require("core.imgui.Classes").get("flatrows").draw
		draw(w, st, fake, rt)
		assert.is_nil(asked.BADGES); assert.is_nil(texts.Hub)
		assert.equals(texts.Title, texts.where)
		iup.SetAttribute(w, "BADGES", "YES"); texts = {}
		draw(w, st, fake, rt)
		assert.equals(texts.Title, texts.Hub)
		assert.is_true(texts.Hub < texts.SCAN and texts.SCAN < texts.where)
		-- a list of single lines has no room for them
		iup.SetAttribute(w, "ROWHEIGHT", 32); texts = {}
		draw(w, st, fake, rt)
		assert.is_nil(texts.Hub)
	end)

	it("renders color-coded column spans with 5px gaps, alignment, and clipping", function()
		local Color = require("core.imgui.Color")
		local w = raw.flatrows()
		iup.SetAttribute(w, "COUNT", 1)
		iup.SetAttribute(w, "COLUMN1WIDTH", 120)
		iup.SetAttribute(w, "COLUMN2WIDTH", 100)
		iup.SetAttribute(w, "COLUMN1ALIGN", "LEFT")
		iup.SetAttribute(w, "COLUMN2ALIGN", "RIGHT")
		iup.SetAttribute(w, "ERRORCOLOR", "255 100 100")
		iup.SetAttribute(w, "WARNINGCOLOR", "240 200 80")
		iup.SetAttribute(w, "INFOCOLOR", "120 190 250")
		iup.SetAttribute(w, "SUCCESSCOLOR", "100 220 140")
		iup.SetAttribute(w, "SECONDARYCOLOR", "160 170 180")
		iup.SetAttribute(w, "FGCOLOR", "240 240 240")
		raw.bindrows(w, { value = function(_, field)
			return ({
				TITLE = "openssl",
				COLUMN1 = "ok",
				COLUMN1SPANS = "success:ok|text:now",
				COLUMN2 = "2C 4H 2M 1L",
				COLUMN2SPANS = "error:2C|warning:4H|info:2M|muted:1L",
			})[field]
		end })
		local st = Element.state(w); st.x, st.y, st.w, st.h = 0, 0, 400, 64
		local drawn = {}
		local fake = setmetatable({
			text = function(_, s, x, _, bw, _, col) drawn[s] = { x = x, w = bw, col = col } end,
		}, { __index = function() return function() end end })
		require("core.imgui.Classes").get("flatrows").draw(w, st, fake, rt)
		assert.equals(Color.parse("255 100 100"), drawn["2C"].col)
		assert.equals(Color.parse("240 200 80"), drawn["4H"].col)
		assert.equals(Color.parse("120 190 250"), drawn["2M"].col)
		assert.equals(Color.parse("160 170 180"), drawn["1L"].col)
		assert.equals(Color.parse("100 220 140"), drawn["ok"].col)
		assert.equals(Color.parse("240 240 240"), drawn["now"].col)
		-- 5px horizontal gap between adjacent spans
		assert.equals(drawn["2C"].x + drawn["2C"].w + 5, drawn["4H"].x)
		assert.equals(drawn["4H"].x + drawn["4H"].w + 5, drawn["2M"].x)
		assert.equals(drawn["ok"].x + drawn["ok"].w + 5, drawn["now"].x)
		-- LEFT column starts at its column left edge (400 - 12 - 100 - 120 = 168)
		assert.equals(168, drawn["ok"].x)
		-- RIGHT column finishes flush at right edge of box (400 - 12 - 8 = 380)
		assert.equals(380, drawn["1L"].x + drawn["1L"].w)
	end)

	it("gives each span of a column a fixed slot, so counts line up down the list", function()
		local U = require("core.imgui.widgets.rawutil")
		local function draw(spans)
			local w = raw.flatrows()
			iup.SetAttribute(w, "COUNT", 1)
			iup.SetAttribute(w, "COLUMN1WIDTH", 160)
			iup.SetAttribute(w, "COLUMN1ALIGN", "RIGHT")
			raw.bindrows(w, { value = function(_, field)
				return ({ TITLE = "pkg", COLUMN1 = "x", COLUMN1SPANS = spans })[field]
			end })
			local st = Element.state(w); st.x, st.y, st.w, st.h = 0, 0, 400, 64
			local drawn = {}
			local fake = setmetatable({
				text = function(_, s, x, _, bw) drawn[#drawn + 1] = { s = s, right = x + bw } end,
			}, { __index = function() return function() end end })
			require("core.imgui.Classes").get("flatrows").draw(w, st, fake, rt)
			local by = {}
			for _, d in ipairs(drawn) do by[d.s] = d.right end
			return by, U.font(w)
		end
		local full = draw("error:2C|warning:4H|info:2M|muted:1L")
		local gappy = draw("error:1C|muted:|info:2M|muted:1L")
		local wide, font = draw("error:12C|warning:4H|info:2M|muted:1L")
		assert.is_true(U.stringwidth(font, "9C") > 0)
		-- before slots an empty span was dropped: "1C" ended where "4H" does
		assert.are_not.equal(full["4H"], gappy["1C"])
		-- each letter ends on the same x in every row; the empty slot keeps its width
		assert.equals(full["2C"], gappy["1C"])
		assert.equals(full["2M"], gappy["2M"])
		assert.equals(full["1L"], gappy["1L"])
		-- text wider than a slot widens only its own slot
		assert.equals(full["4H"], wide["4H"])
		assert.is_true(full["4H"] - full["2C"] >= math.ceil(U.stringwidth(font, "9C")))
	end)

	it("exposes video host geometry and backend window handle", function()
		local host = raw.videohost(); local st = Element.state(host); st.x, st.y, st.w, st.h = 10, 20, 320, 180
		require("core.imgui.Classes").get("videohost").draw(host, st, dc, rt)
		assert.equals("0", iup.GetAttribute(host, "WINDOWID"))
		assert.same({ x = 10, y = 20, w = 320, h = 180 }, host:rect())
	end)
end)
