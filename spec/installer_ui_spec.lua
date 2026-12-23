local Null = require("core.imgui.backend.Null")
local Runtime = require("core.imgui.Runtime")
local iup = require("core.imgui.iup")
local ui = require("installer.ui")

-- The wizard only runs from a built package, so nothing else in the suite opens it.
describe("installer window", function()
	before_each(function() Runtime.init(Null.new()) end)

	local function run(backend)
		local shown, fits
		function backend.on_shown(dlg)
			shown = iup.GetAttribute(dlg, "VISIBLE")
			local function size(ih) return iup.GetAttribute(ih, "RASTERSIZE"):match("(%d+)x(%d+)") end
			local body = iup.GetChild(dlg, 0)
			local cw, ch = iup.GetAttribute(dlg, "CLIENTSIZE"):match("(%d+)x(%d+)")
			local buttons = iup.GetChild(body, 2)
			local _, by = iup.GetAttribute(buttons, "POSITION"):match("(%d+),(%d+)")
			local w, h = size(buttons)
			fits = tonumber(w) <= tonumber(cw) and by + h <= tonumber(ch)
			local t = iup.timer({ TIME = 50, action_cb = function() return iup.CLOSE end })
			t.run = "YES"
		end
		local state = ui.run(backend, iup)
		assert.equal("YES", shown)
		assert.is_true(fits, "content is wider or taller than the window")
		return state
	end

	it("opens for an install", function()
		local state = run({
			kind = "install", title = "Lunar Setup", version = "1.0.0", license = "terms",
			types = { { id = "user", label = "Just for me", description = "In your home folder." } },
			default_type = "user", skipped = {}, defaults = {},
			extensions = { { id = "a", name = "Tool", version = "1.0", description = ("A long description. "):rep(20) } },
		})
		assert.equal("user", state.choices.type)
	end)

	it("opens for an uninstall", function()
		run({ kind = "uninstall", title = "Uninstall Lunar", version = "1.0.0", launchable = false,
			confirm_text = "Lunar will be removed." })
	end)
end)
