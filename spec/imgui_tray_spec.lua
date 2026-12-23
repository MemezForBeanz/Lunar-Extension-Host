local Null = require("core.imgui.backend.Null")
local Runtime = require("core.imgui.Runtime")
local iup = require("core.imgui.iup")

describe("ImGui tray bridge", function()
	local B
	before_each(function()
		B = Null.new()
		Runtime.init(B)
	end)

	it("forwards IUP tray attributes and click arguments", function()
		local got
		local dlg = iup.dialog{ iup.label{ TITLE = "body" },
			TRAY = "YES", TRAYTIP = "Lunar", TRAYTIPBALLOONTITLE = "Title",
			trayclick_cb = function(_, button, pressed, double)
				got = { button, pressed, double }
			end }
		iup.Show(dlg)
		assert.is_true(B.tray)
		assert.equals("Lunar", B.tray_tip)
		B.injectTray(3, 1, true)
		Runtime.frame()
		assert.same({ 3, 1, 1 }, got)
		iup.Destroy(dlg)
	end)

	it("keeps the tray active while the main dialog is hidden and restores it", function()
		local dlg = iup.dialog{ iup.label{ TITLE = "body" }, TRAY = "YES" }
		iup.Show(dlg)
		iup.Hide(dlg)
		assert.is_true(B.tray)
		assert.is_false(B.visible)
		iup.Show(dlg)
		assert.is_true(B.visible)
		iup.Destroy(dlg)
	end)

	-- Hidden with no icon anywhere, Lunar would look closed and could not be quit.
	it("closing the window hides it only while a tray icon shows", function()
		local BackgroundWindow = require("core.ui.BackgroundWindow")
		local dlg = iup.dialog{ iup.label{ TITLE = "body" } }
		local settings = { get = function(_, key) if key == "background_notice_shown" then return true end end }
		local host = { _windowState = function() end }
		iup.Show(dlg)
		local background = BackgroundWindow.install({ iup = iup, dialog = dlg, settings = settings, host = host })
		B.tray_available = false
		assert.equals(iup.CLOSE, dlg:close_cb())
		assert.is_false(background.hidden())
		for _, known in ipairs({ true, "unknown" }) do
			B.tray_available = known == true or nil
			assert.equals(iup.IGNORE, dlg:close_cb())
			assert.is_true(background.hidden())
			background.show()
		end
		iup.SetAttribute(background.timer, "RUN", "NO")
		iup.SetGlobal("LOCKLOOP", "NO")
		iup.Destroy(dlg)
	end)
end)
