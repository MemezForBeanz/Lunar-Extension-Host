local Null = require("core.imgui.backend.Null")
local Runtime = require("core.imgui.Runtime")
local iup = require("core.imgui.iup")
local ui = require("installer.ui")

-- The wizard only runs from a built package, so nothing else in the suite opens it.
describe("installer window", function()
	before_each(function() Runtime.init(Null.new()) end)

	local function run(backend)
		local shown
		function backend.on_shown(dlg)
			shown = iup.GetAttribute(dlg, "VISIBLE")
			local t = iup.timer({ TIME = 50, action_cb = function() return iup.CLOSE end })
			t.run = "YES"
		end
		local state = ui.run(backend, iup)
		assert.equal("YES", shown)
		return state
	end

	it("opens for an install", function()
		local state = run({
			kind = "install", title = "Lunar Setup", version = "1.0.0", license = "terms",
			types = { { id = "user", label = "Just for me", description = "In your home folder." } },
			default_type = "user", extensions = {}, skipped = {}, defaults = {},
		})
		assert.equal("user", state.choices.type)
	end)

	it("opens for an uninstall", function()
		run({ kind = "uninstall", title = "Uninstall Lunar", version = "1.0.0", launchable = false,
			confirm_text = "Lunar will be removed." })
	end)
end)
