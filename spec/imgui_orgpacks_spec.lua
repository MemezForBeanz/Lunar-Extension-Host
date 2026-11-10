local lfs = require("lfs")
local Harness = require("spec.support.imgui_extension_harness")

local root = os.getenv("LUNAR_ORGPACKS_DIR") or "../lunar-orgpacks"
local CASES = {
	{ "orgb/extensions/buildqueue", 1 },
	{ "orgb/extensions/devicetool", 1 },
	{ "orgb/extensions/logparser", 1 },
	{ "orgb/extensions/scanchainparser", 1 },
	{ "orgb/extensions/orgb-theme", 1 },
	{ "orga/extensions/scantool", 1 },
	{ "orga/extensions/orga-theme", 1 },
	{ "orga/extensions/timeclock", 1 },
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
			local count, clicked, warnings, routes = Harness.run(dir .. "/init.lua", dir)
			assert.are.equal(case[2], count)
			assert.is_true(clicked >= 0)
			assert.is_true(routes >= 0)
			assert.are.same({}, warnings)
		end)
	end
end)
