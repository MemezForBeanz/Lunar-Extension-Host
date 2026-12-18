local lfs = require("lfs")
local Harness = require("spec.support.imgui_extension_harness")

-- LUNAR_ORGPACKS_DIR points at a lunar-orgpacks checkout; a sibling checkout is the default
local root = os.getenv("LUNAR_ORGPACKS_DIR") or "../lunar-orgpacks"
local CASES = {
	{ "orgb/extensions/buildqueue", 1, 1, 3, 10, 1 },
	{ "orgb/extensions/devicetool", 1, 1, 0, 9, 1 },
	{ "orgb/extensions/logparser", 1, 1, 0, 7, 1 },
	{ "orgb/extensions/scanchainparser", 1, 1, 2, 13, 1 },
	{ "orgb/extensions/orgb-theme", 1, 1, 0, 6, 1 },
	{ "orga/extensions/scantool", 1, 2, 9, 15, 1, 6 }, -- scan, runs, reviews and approval share a tab
	{ "orga/extensions/orga-theme", 1, 1, 0, 6, 1 },
	{ "orga/extensions/timeclock", 1, 1, 12, 16, 1 }, -- sign-in, forget and website moved into a menu
}

describe("organization packs on the ImGui host", function()
	for _, case in ipairs(CASES) do
		local rel = case[1]
		it("builds and paints " .. rel, function()
			local dir = root .. "/" .. rel
			if not lfs.attributes(dir, "mode") then
				pending("set LUNAR_ORGPACKS_DIR to run org-pack UI smoke tests")
				return
			end
			local opts = rel == "orga/extensions/scantool" and {
				exercise_routes = { "lunar://plugin/scantool/scan", "lunar://plugin/scantool/releases" },
			} or nil
			local count, clicked, warnings, routes, _, report = Harness.run(dir .. "/init.lua", dir, opts)
			assert.are.equal(case[2], count)
			assert.is_true(report.pages >= case[3])
			assert.is_true(clicked >= case[4])
			assert.is_true(report.callbacks >= case[5])
			assert.is_true(report.texts >= case[6])
			if case[7] then assert.is_true(routes >= case[7]) end
			assert.are.same({}, warnings)
		end)
	end
end)
