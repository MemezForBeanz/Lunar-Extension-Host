local migration = require("core.lib.OrgGroupMigration")

describe("historical OrgA tool groups", function()
	local profiles = { { id = "orga", tool_group = "OrgA Tools" } }
	local function group(name, children, source)
		return { t = "group", name = name, source = source or "manifest", children = children or {} }
	end

	it("merges old pack names and flattens obsolete extension groups including unloaded tabs", function()
		local server = group("Scan Tool Server", { { t = "tab", key = "scantool/1" } })
		local layout = { version = 3, children = {
			group("Scan Tool Tools (orga)", { server, { t = "tab", key = "scantool/3" } }),
			group("OrgA Tools", { { t = "tab", key = "timeclock/1" } }),
			group("OrgB Build Tools"),
		} }
		assert.is_true(migration.migrate(layout, profiles))
		assert.are.equal(2, #layout.children)
		assert.are.equal("OrgA Tools", layout.children[1].name)
		assert.are.same({ { t = "tab", key = "scantool/1" }, { t = "tab", key = "scantool/3" }, { t = "tab", key = "timeclock/1" } }, layout.children[1].children)
		assert.are.equal("OrgB Build Tools", layout.children[2].name)
		assert.is_false(migration.migrate(layout, profiles))
	end)

	it("keeps user-created groups and inactive packs untouched", function()
		local layout = { children = { group("Scan Tool Tools", {}, "user"), group("Scan Tool Tools (orga)") } }
		assert.is_false(migration.migrate(layout, {}))
		assert.is_true(migration.migrate(layout, profiles))
		assert.are.equal("Scan Tool Tools", layout.children[1].name)
		assert.are.equal("OrgA Tools", layout.children[2].name)
	end)

	it("repairs pane layouts and combines matching nested manifest groups without duplicate tabs", function()
		local layout = { panes = { right = {
			group("OrgA Tools", { group("Server", { { t = "tab", key = "scantool/1" } }) }),
			group("Scan Tool Tools", { group("Server", { { t = "tab", key = "scantool/1" }, { t = "tab", key = "scantool/2" } }) }),
		} } }
		assert.is_true(migration.migrate(layout, profiles))
		assert.are.equal(1, #layout.panes.right)
		assert.are.equal(2, #layout.panes.right[1].children)
	end)
	it("repairs the existing layout into four direct tools and keeps OrgB outside OrgA", function()
		local orgb = group("OrgB Build Tools", { { t = "tab", key = "buildqueue/1" } })
		local orga = group("OrgA Tools", { orgb })
		orga.toolbar, orga.active = "left", "group:OrgB Build Tools"
		local server = group("Scan Tool Server", {
			{ t = "tab", key = "scantool/1" }, { t = "tab", key = "scantool/2" }, { t = "tab", key = "scantool/3" },
		})
		server.active = "scantool/3"
		local layout = { children = { orga, group("Group 4", {
			{ t = "tab", key = "timeclock/1" }, server,
		}, "user") } }
		assert.is_true(migration.migrate(layout, profiles))
		assert.equal(2, #layout.children)
		assert.equal(orga, layout.children[1])
		assert.equal(orgb, layout.children[2])
		assert.equal("left", orga.toolbar)
		assert.equal("scantool/3", orga.active)
		assert.equal(4, #orga.children)
		for _, node in ipairs(orga.children) do assert.equal("tab", node.t) end
		assert.is_false(migration.migrate(layout, profiles))
	end)

	it("flattens both Time Clock and Scan Tool groups while preserving selection", function()
		local server = group("Scan Tool Server", { { t = "tab", key = "scantool/1" } })
		local clock = group("Time Clock", { { t = "tab", key = "timeclock/1" } })
		clock.active = "timeclock/1"
		local root = group("OrgA Tools", { server, clock })
		root.active = "group:Time Clock"
		local layout = { children = { root } }
		assert.is_true(migration.migrate(layout, profiles))
		assert.same({ { t = "tab", key = "scantool/1" }, { t = "tab", key = "timeclock/1" } }, root.children)
		assert.equal("timeclock/1", root.active)
	end)

	it("follows the selected group instead of an inactive sibling's remembered tab", function()
		local server = group("Scan Tool Server", { { t = "tab", key = "scantool/2" } })
		server.active = "scantool/2"
		local clock = group("Time Clock", { { t = "tab", key = "timeclock/1" } })
		clock.active = "timeclock/1"
		local root = group("OrgA Tools", { server, clock })
		root.active = "group:Scan Tool Server"
		assert.is_true(migration.migrate({ children = { root } }, profiles))
		assert.equal("scantool/2", root.active)
	end)

	it("leaves subsequent user grouping and toolbar placement alone", function()
		local custom = group("My reviews", { { t = "tab", key = "scantool/3" } }, "user")
		local layout = { children = { group("OrgA Tools", { custom }), { t = "tab", key = "timeclock/1", toolbar = "left" } } }
		assert.is_false(migration.migrate(layout, profiles))
		assert.equal(custom, layout.children[1].children[1])
		assert.equal("left", layout.children[2].toolbar)
	end)

	it("does not mistake another pack's Server group for Scan Tool", function()
		local server = group("Server", { { t = "tab", key = "other/1" } })
		local layout = { children = { group("OrgA Tools", { { t = "tab", key = "scantool/1" } }), server } }
		assert.is_false(migration.migrate(layout, profiles))
		assert.equal(server, layout.children[2])
	end)
end)
