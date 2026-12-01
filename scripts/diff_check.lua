-- Native smoke check: boot the real shell, dispatch a file comparison address,
-- capture split and inline surfaces, and exit. Use a scratch APPDATA directory.
-- Run: build/win/bin/Lunar.exe scripts/diff_check.lua
local iup = require("iup")
local Native = require("core.imgui.backend.Native")
local Route = require("core.lib.RouteUri")
local root = assert(os.getenv("LUNAR_REPO"), "Set LUNAR_REPO to this checkout")
local function write(name, text)
	local file = assert(io.open(root .. "/dist/" .. name, "wb"))
	file:write(text); file:close()
	return root .. "/dist/" .. name
end
local left = write("diff-left.c", "/* old */\nint value = 1;\n\n1\n2\n3\n4\n5\n6\n7\n8\n9\n10\nreturn value;\n")
local right = write("diff-right.c", "/* new */\nint value = 2;\nint added = 3;\n\n1\n2\n3\n4\n5\n6\n7\n8\n9\n10\nreturn value + added;\n")
local loop = iup.MainLoop
-- Suppress first-run modal UI before the shell reaches its main loop.
local Settings = require("core.classes.SettingsManager")
local settings_get = Settings.get
function Settings:get(key, ...)
	if key == "welcome_tour_completed" then return true end
	return settings_get(self, key, ...)
end
iup.MainLoop = function()
	local stage = 0
	local timer = iup.timer({ TIME = "800" })
	function timer:action_cb()
		local ok, err = xpcall(function()
			stage = stage + 1
			local host = assert(rawget(_G, "LUNAR_DEV_SHELL")).host
			if stage == 1 or stage == 3 then
				local address = assert(Route.serialize({ kind = "code", target = "diff", params = { left = left, right = right, mode = stage == 1 and "split" or "inline" } }))
				local opened, why = host:dispatchRoute(address)
				assert(opened, type(why) == "table" and why.message or tostring(why))
			elseif stage == 2 or stage == 4 then
				Native.screenshot(root .. "/dist/diff-" .. (stage == 2 and "split" or "inline") .. ".bmp")
			elseif stage == 5 then
				self.run = "NO"
				iup.ExitLoop()
			end
		end, debug.traceback)
		if not ok then io.stderr:write(err .. "\n"); os.exit(1) end
		return iup.DEFAULT
	end
	timer.run = "YES"
	return loop()
end
dofile(root .. "/src/lua/core/main.lua")
