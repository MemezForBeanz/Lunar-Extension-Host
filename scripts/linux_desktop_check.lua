-- The SDL host's desktop integration; run by scripts/linux_desktop_check.sh.
--   lunar scripts/linux_desktop_check.lua bare|tray
local B = require("core.imgui.backend.Native")
local mode = arg[1]

local function read(command)
	local p = assert(io.popen(command))
	local out = p:read("*a")
	p:close()
	return out
end

local function write(path, text)
	local f = assert(io.open(path, "wb"))
	f:write(text)
	f:close()
end

-- Frames until `done(frame)` or the timeout.
local function frames(seconds, done)
	local stop = B.now() + seconds
	while B.now() < stop do
		local frame = B.frame_begin()
		B.frame_end()
		if done(frame) then return true end
		B.wait(0.05)
	end
	return false
end

local function window_identity()
	local id = read("xdotool search --name '^Lunar desktop check$'"):match("%d+")
	assert(id, "no X11 window")
	local props = read("xprop -id " .. id .. " WM_CLASS")
	assert(props:find('"Lunar"', 1, true), "the window class must match StartupWMClass: " .. props)
	assert(read("xprop -id " .. id .. " _NET_WM_ICON"):find("Icon", 1, true), "no window icon")
	assert(read("cat /proc/" .. LUNAR_PID .. "/comm"):find("^Lunar"), "the process is not shown as Lunar")
	print("PASS: window class, window icon and process name")
end

local function dialogs()
	local answer, log = os.getenv("ZENITY_ANSWER"), os.getenv("ZENITY_LOG")
	local function ask(reply, options)
		write(answer, reply)
		return B.file_dialog(options)
	end
	local open = { type = "OPEN", title = "Open File", directory = "/tmp", multiple = true,
		filter = "Source files|*.lua;*.c|All files|*.*|" }
	assert(ask("one", open) == "/tmp/one file.txt")
	local args = assert(io.open(log)):read("*a")
	assert(args:find("*.lua *.c", 1, true), "filters were not passed on: " .. args)
	assert(args:find("Open File", 1, true) and args:find("/tmp/", 1, true), args)
	local many = ask("two", open)
	assert(type(many) == "table" and many[1] == "/tmp/a.txt" and many[2] == "/tmp/b.txt" and #many == 2)
	local path, why = ask("cancel", { type = "SAVE", file = "draft.txt" })
	assert(path == nil and why == nil, "cancelling is not an error: " .. tostring(why))
	assert(ask("one", { type = "DIR" }) == "/tmp/one file.txt")
	assert(io.open(log):read("*a"):find("--directory", 1, true), "a folder was not asked for")
	path, why = ask("broken", open)
	assert(path == nil and type(why) == "string" and why ~= "", "a broken chooser must say so")
	print("PASS: file, multi-file, folder, cancelled and broken file dialogs")
end

local function tray()
	local locale = os.setlocale(nil)
	assert(frames(10, function() return B.window("tray", true) end), "no tray icon although a panel shows them")
	assert(B.window("tray_available") == true)
	assert(os.setlocale(nil) == locale, "the tray changed the locale to " .. os.setlocale(nil))
	-- hidden, as after closing the window: the icon has to work then
	B.window("hide")
	local opened = frames(15, function(frame)
		for _, event in ipairs(frame.events) do
			if event.type == "tray" and event.button == 1 and event.pressed then return true end
		end
	end)
	assert(opened, "Open Lunar in the tray menu did nothing")
	B.window("show")
	assert(frames(15, function(frame) return frame.quit_requested end), "Quit Lunar in the tray menu did nothing")
	print("PASS: tray icon, Open Lunar and Quit Lunar")
end

local ok, err = xpcall(function()
	assert(B.open({ title = "Lunar desktop check", w = 400, h = 240 }))
	frames(0.5, function() return false end)
	if mode == "bare" then
		window_identity()
		dialogs()
		assert(B.window("tray", true) == false and B.window("tray_available") == false,
			"no panel shows tray icons here, so there must not be one")
		print("PASS: no tray icon without a panel")
	else
		tray()
	end
end, debug.traceback)
B.close()
if not ok then print("FAIL: " .. tostring(err)) end
os.exit(ok and 0 or 1)
