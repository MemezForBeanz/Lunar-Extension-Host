local Diff = require("core.lib.Diff")
local Model = require("core.ui.DiffModel")
describe("line comparisons", function()
	it("distinguishes empty documents and trailing newlines, normalizing CRLF", function()
		assert.same({}, Diff.lines({}, {}))
		assert.same({ "a", "" }, Diff.split("a\r\n"))
		assert.same(Diff.split("a\n"), Diff.split("a\r\n"))
		local h = Diff.lines(Diff.split("a"), Diff.split("a\n"))
		assert.equal("equal", h[1].kind)
		assert.equal("insert", h[2].kind)
	end)
	it("preserves both sources through every hunk including repeated lines", function()
		math.randomseed(1729)
		for _ = 1, 200 do
			local a, b = {}, {}
			for i = 1, math.random(0, 80) do a[i] = tostring(math.random(1, 15)) end
			for i = 1, math.random(0, 80) do b[i] = tostring(math.random(1, 15)) end
			local ai, bi = 1, 1
			for _, h in ipairs(Diff.lines(a, b)) do
				assert.equal(ai, h.a_from); assert.equal(bi, h.b_from)
				if h.kind == "equal" then
					assert.equal(h.a_to - ai, h.b_to - bi)
					for i = ai, h.a_to do assert.equal(a[i], b[bi + i - ai]) end
				end
				ai, bi = h.a_to + 1, h.b_to + 1
			end
			assert.equal(#a + 1, ai); assert.equal(#b + 1, bi)
		end
	end)
	it("finds exact intraline token spans", function()
		local spans = Diff.words("int old = 1;", "int newer = 1;")
		assert.same({ { start = 4, length = 3 } }, spans.left)
		assert.same({ { start = 4, length = 5 } }, spans.right)
		assert.same({ left = {}, right = {} }, Diff.words("", ""))
	end)
	it("compares ten thousand lines comfortably within one second", function()
		local a, b, c = {}, {}, {}
		for i = 1, 10000 do a[i], b[i], c[i] = "line " .. i, "line " .. i, "other " .. i end
		for i = 100, 10000, 100 do b[i] = "changed " .. i end
		local start = os.clock()
		assert.is_true(#Diff.lines(a, b) > 100)
		assert.equal("change", Diff.lines(a, c)[1].kind)
		assert.equal("equal", Diff.lines(a, a)[1].kind)
		assert.is_true(os.clock() - start < 1)
	end)
end)

describe("diff presentation", function()
	it("keeps code readable over diff tints in every bundled theme", function()
		local View = require("core.ui.CodeView")
		for _, name in ipairs({ "CarbonG100Theme", "CarbonG90Theme", "CarbonG10Theme", "CarbonWhiteTheme", "LunarDarkTheme", "LunarLightTheme", "OneDarkProTheme", "OneLightTheme" }) do
			local theme = require("core.classes.Themes." .. name):new()
			local colors, backgrounds = View.diffColors(theme:palette())
			for _, bg in ipairs(backgrounds) do
				for _, role in ipairs({ "text", "keyword", "string", "number", "type", "preprocessor", "property", "operator", "error" }) do
					assert.is_true(View.contrast(colors[role], bg) >= 4.5, name .. " " .. role)
				end
			end
		end
	end)
	it("aligns insertions with filler rows", function()
		local m = Model.new("a\nc", "a\nb\nc")
		assert.equal(3, #m.rows)
		assert.is_nil(m.rows[2].left)
		assert.equal(2, m.rows[2].right)
		assert.equal(3, m.maps.left[2])
	end)
	it("collapses long context and retains expansions across modes", function()
		local text = "1\n2\n3\n4\n5\n6\n7\n8\n9"
		local m = Model.new(text, text)
		assert.equal("collapse", m.rows[4].kind)
		assert.equal(3, m.rows[4].count)
		m:expand(m.rows[4].hunk)
		assert.equal(9, #m.rows)
		m:setMode("inline")
		assert.equal(9, #m.rows)
	end)
	it("shows removals before additions and wraps navigation", function()
		local m = Model.new("a\nb\nc\nd", "a\nx\nc\ny")
		assert.equal(2, m:next(0, 1))
		assert.equal(4, m:next(2, 1))
		assert.equal(2, m:next(4, 1))
		assert.equal(4, m:next(2, -1))
		m:setMode("inline")
		assert.equal("delete", m.rows[2].kind)
		assert.equal("insert", m.rows[3].kind)
	end)
	it("parses and dispatches file diff addresses", function()
		local Route = require("core.lib.RouteUri")
		local Workbench = require("core.ui.CodeWorkbench")
		local uri = assert(Route.serialize({ kind = "code", target = "diff", params = { left = "C:\\a b.c", right = "C:\\b.c", mode = "inline" } }))
		local route = assert(Route.parse(uri))
		local seen
		local bench = setmetatable({ openDiff = function(_, spec) seen = spec; return {} end }, Workbench)
		assert.is_true(bench:_route(route))
		assert.equal("C:\\a b.c", seen.left.path)
		assert.equal("inline", seen.mode)
	end)
	it("returns no UI from the headless host", function()
		local Host = require("core.classes.HostAPI")
		local handle, err = Host.openDiff({}, {})
		assert.is_nil(handle); assert.equal("no UI", err)
	end)
end)
