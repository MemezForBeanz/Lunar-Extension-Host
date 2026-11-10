local lfs = require("lfs")
local Harness = require("spec.support.imgui_extension_harness")

local root = os.getenv("LUNAR_ORGPACKS_DIR") or "../lunar-orgpacks"
local CASES = {
	{ "orgb/extensions/buildqueue" },
	{ "orgb/extensions/devicetool" },
	{ "orgb/extensions/logparser" },
	{ "orgb/extensions/scanchainparser" },
	{ "orgb/extensions/orgb-theme" },
	{ "orga/extensions/scantool" },
	{ "orga/extensions/orga-theme" },
	{ "orga/extensions/timeclock" },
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
			local count, clicked, warnings = Harness.run(dir .. "/init.lua", dir,
				rel:match("timeclock") and { skip_clicks = true } or nil)
			assert.is_true(count >= 0)
			assert.is_true(clicked >= 0)
			assert.are.same({}, warnings)
		end)
	end
end)
