local Runtime = require("core.imgui.Runtime")
local Null = require("core.imgui.backend.Null")
local iup = require("core.imgui.iup")
local Element = require("core.imgui.Element")
local DiffView = require("core.ui.DiffView")

describe("diff CodeView integration", function()
	local diff, dialog
	before_each(function()
		Runtime.init(Null.new())
		diff = DiffView.new({ iup = iup, popup = { hide = function() end }, open = function() end,
			spec = { left = { text = "local a = 1\nreturn a", name = "old.lua" },
				right = { text = "local a = 2\nlocal b = 3\nreturn a", name = "new.lua" } } })
		dialog = iup.dialog({ diff.page, RASTERSIZE = "1000x500" })
		iup.Show(dialog); Runtime.frame()
	end)
	after_each(function() diff:detach(); iup.Destroy(dialog) end)

	it("renders both read-only panes with real source gutters and word indicators", function()
		local left = Element.state(diff.views.left:control())
		local right = Element.state(diff.views.right:control())
		assert.equal("1", left.data.margin_text[0])
		assert.equal("", left.data.margin_text[1])
		assert.equal("2", right.data.margin_text[1])
		assert.is_true(diff.views.left:isReadOnly())
		assert.is_true(diff.views.right:isReadOnly())
		assert.is_true(#left.data.indicators[20] > 0)
		local ls, rs = Element.state(diff.columns.left), Element.state(diff.columns.right)
		assert.is_true(ls.w > 100 and rs.w > 100)
		assert.is_true(rs.x > ls.x)
	end)

	it("routes projected gestures to original source positions", function()
		local seen
		diff.proxies.left.hooks.Hover = function(line, column) seen = { line, column } end
		local row = diff.model.maps.left[2]
		diff.views.left._on_hover(row - 1, 3, {})
		assert.same({ 1, 3 }, seen)
		assert.equal("local a = 1\nreturn a", diff.proxies.left:text())
		diff:setMode("inline")
		row = diff.model.maps.left[1]
		diff.views.right._on_hover(row - 1, 2, {})
		assert.same({ 0, 2 }, seen)
		assert.equal("NO", iup.GetAttribute(diff.columns.left, "VISIBLE"))
	end)

	it("maps language diagnostics and preserves mode switching and focus", function()
		diff.proxies.left:setDiagnostics({ { line = 1, column = 0, end_line = 1, end_column = 6, severity = 1, message = "test" } })
		local row = diff.model.maps.left[2]
		assert.equal("test", diff.views.left:diagnosticsOnLine(row - 1)[1].message)
		diff:setMode("inline")
		diff:focus("left", 2)
		row = diff.model.maps.left[2]
		assert.equal(row - 1, diff.views.right:caret())
		assert.equal("test", diff.views.right:diagnosticsOnLine(row - 1)[1].message)
		diff:setMode("split")
		assert.equal("YES", iup.GetAttribute(diff.columns.left, "VISIBLE"))
	end)

	it("preserves the caret and a resized split when semantic tokens arrive", function()
		diff:focus("left", 2)
		local row = diff.model.maps.left[2] - 1
		iup.SetAttribute(diff.body, "VALUE", "650")
		diff.binders.left._on_tokens({ { line = 1, column = 0, length = 6, role = "keyword" } })
		assert.equal(row, diff.views.left:caret())
		assert.equal("650", iup.GetAttribute(diff.body, "VALUE"))
	end)
end)

describe("comparison language document lifecycle", function()
	it("shares file documents until the last bound pane closes and accepts virtual URIs", function()
		local Binder = require("core.ui.CodeBinder")
		local closed, opened, paths, documents = {}, {}, {}, {}
		local client = { state = "running", supports = function() return false end,
			documents = { get = function(_, uri) return documents[uri] end },
			open = function(_, uri, language, text) opened[#opened + 1] = uri; documents[uri] = { text = text, language_id = language } end,
			close = function(_, uri) closed[#closed + 1] = uri; documents[uri] = nil end }
		local registry = { clientFor = function(_, path) paths[#paths + 1] = path; return client, { name = "Test" }, "lua" end }
		local diagnostics = { onChange = function() return function() end end, forUri = function() return {} end }
		local function bind(uri, snapshot_uri)
			local proxy = { rich = true, text = function() return "local a = 1" end, setDiagnostics = function() end }
			for _, event in ipairs({ "Change", "Hover", "Char", "Key", "Click", "Scroll", "Blur" }) do proxy["on" .. event] = function() end end
			return Binder.attach({ iup = iup, view = proxy, path = "C:/test.lua", uri = uri, snapshot_uri = snapshot_uri,
				registry = registry, diagnostics = diagnostics, popup = { hide = function() end } })
		end
		local a, b = bind(), bind()
		a:detach(); assert.equal(0, #closed)
		b:detach(); assert.equal(1, #closed)
		b:detach(); assert.equal(1, #closed)
		local virtual = bind("untitled:lunar-diff/left/test.lua")
		assert.equal("untitled:lunar-diff/left/test.lua", opened[3])
		assert.equal("C:/test.lua", paths[3])
		virtual:detach(); assert.equal(2, #closed)
		local editor = bind()
		local snapshot = bind(nil, "untitled:snapshot.lua")
		documents[editor:uri()].text = "edited in Code"
		snapshot:_ensureSnapshot()
		assert.equal("edited in Code", documents[editor:uri()].text)
		assert.equal("untitled:snapshot.lua", snapshot:uri())
		assert.equal("local a = 1", documents[snapshot:uri()].text)
		snapshot:detach(); editor:detach()
	end)
end)
