--- Put a mapped dialog in fullscreen and back, the way the platform does it.
--
-- Linux and macOS: IUP's FULLSCREEN, which asks the window manager (GTK's
-- gtk_window_fullscreen), so the WM hides its own decoration and panels.
--
-- Windows: IUP's FULLSCREEN hides the window, sizes it to the primary monitor and
-- shows it again, which flashes, lands on the wrong monitor, and leaves a
-- maximized window "zoomed" so the custom frame (winframe) still reserves its top
-- border. This does it the usual Win32 way instead: drop the caption and sizing
-- frame, cover the monitor the window is on, and put the saved placement back on
-- exit, so a maximized or snapped window returns exactly where it was. The
-- taskbar steps behind a window that covers its monitor on its own.
--
-- @module core.platform.fullscreen
local M = {}

local ok_ffi, ffi = pcall(require, "ffi")
local windows = ok_ffi and ffi.os == "Windows"
local bit = windows and require("bit")

local GWL_STYLE = -16
local WS_CAPTION, WS_THICKFRAME, WS_MAXIMIZE = 0x00C00000, 0x00040000, 0x01000000
local MONITOR_DEFAULTTONEAREST = 2
local SWP_NOSIZE, SWP_NOMOVE, SWP_NOZORDER, SWP_NOOWNERZORDER, SWP_FRAMECHANGED = 0x1, 0x2, 0x4, 0x200, 0x20
local HWND_TOP = 0
local DWMWA_WINDOW_CORNER_PREFERENCE, DWMWCP_DEFAULT, DWMWCP_DONOTROUND = 33, 0, 1

local declared
local function declare()
	if declared then return end
	declared = true
	-- Each on its own: another module may already have declared one of these.
	for _, line in ipairs({
		"typedef struct { long left, top, right, bottom; } LUNAR_RECT;",
		"typedef struct { long x, y; } LUNAR_POINT;",
		"typedef struct { unsigned int length, flags, showCmd; LUNAR_POINT ptMinPosition, ptMaxPosition; LUNAR_RECT rcNormalPosition; } LUNAR_WINDOWPLACEMENT;",
		"typedef struct { unsigned long cbSize; LUNAR_RECT rcMonitor, rcWork; unsigned long dwFlags; } LUNAR_MONITORINFO;",
		"long GetWindowLongW(void*, int);",
		"long SetWindowLongW(void*, int, long);",
		"int GetWindowPlacement(void*, LUNAR_WINDOWPLACEMENT*);",
		"int SetWindowPlacement(void*, const LUNAR_WINDOWPLACEMENT*);",
		"void* MonitorFromWindow(void*, unsigned long);",
		"int GetMonitorInfoW(void*, LUNAR_MONITORINFO*);",
		"int SetWindowPos(void*, void*, int, int, int, int, unsigned int);",
		"int DwmSetWindowAttribute(void*, unsigned long, const void*, unsigned long);",
	}) do pcall(ffi.cdef, line) end
end

local saved = setmetatable({}, { __mode = "k" })

local function hwnd_of(dialog)
	local IupFFI = require("core.classes.IupFFI")
	local hwnd = IupFFI.getptr(IupFFI.ptr(dialog), "HWND")
	if hwnd == nil then return nil end
	return hwnd
end

local function corners(hwnd, value)
	pcall(function() ffi.load("dwmapi").DwmSetWindowAttribute(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, ffi.new("int[1]", value), 4) end)
end

local function win_enter(dialog)
	declare()
	local user32 = ffi.C
	local hwnd = hwnd_of(dialog)
	if not hwnd then return nil, "the window has no native handle yet" end
	local placement = ffi.new("LUNAR_WINDOWPLACEMENT")
	placement.length = ffi.sizeof(placement)
	if user32.GetWindowPlacement(hwnd, placement) == 0 then return nil, "could not read the window placement" end
	local info = ffi.new("LUNAR_MONITORINFO")
	info.cbSize = ffi.sizeof(info)
	if user32.GetMonitorInfoW(user32.MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), info) == 0 then
		return nil, "could not find the window's monitor"
	end
	local style = user32.GetWindowLongW(hwnd, GWL_STYLE)
	saved[dialog] = { style = style, placement = placement }
	-- Without WS_MAXIMIZE the window is no longer "zoomed", so nothing keeps a
	-- maximized window's hidden top border; the saved placement maximizes it again.
	user32.SetWindowLongW(hwnd, GWL_STYLE, bit.band(style, bit.bnot(bit.bor(WS_CAPTION, WS_THICKFRAME, WS_MAXIMIZE))))
	local r = info.rcMonitor
	user32.SetWindowPos(hwnd, ffi.cast("void*", HWND_TOP), r.left, r.top, r.right - r.left, r.bottom - r.top,
		bit.bor(SWP_NOOWNERZORDER, SWP_FRAMECHANGED))
	corners(hwnd, DWMWCP_DONOTROUND)
	return true
end

local function win_exit(dialog)
	local state = saved[dialog]
	if not state then return false end
	saved[dialog] = nil
	declare()
	local user32 = ffi.C
	local hwnd = hwnd_of(dialog)
	if not hwnd then return nil, "the window has no native handle" end
	-- The placement puts the maximize back itself, from a restored style.
	user32.SetWindowLongW(hwnd, GWL_STYLE, bit.band(state.style, bit.bnot(WS_MAXIMIZE)))
	corners(hwnd, DWMWCP_DEFAULT)
	user32.SetWindowPlacement(hwnd, state.placement)
	user32.SetWindowPos(hwnd, nil, 0, 0, 0, 0,
		bit.bor(SWP_NOMOVE, SWP_NOSIZE, SWP_NOZORDER, SWP_NOOWNERZORDER, SWP_FRAMECHANGED))
	return true
end

local iup_saved = setmetatable({}, { __mode = "k" })

local function iup_set(iup, dialog, on)
	if on then
		if iup_saved[dialog] ~= nil then return false end
		iup_saved[dialog] = true
	elseif not iup_saved[dialog] then
		return false
	else
		iup_saved[dialog] = nil
	end
	local ok, err = pcall(iup.SetAttribute, dialog, "FULLSCREEN", on and "YES" or "NO")
	if not ok then
		iup_saved[dialog] = nil
		return nil, err
	end
	return true
end

--- Is the dialog fullscreen through this module?
function M.active(dialog)
	return saved[dialog] ~= nil or iup_saved[dialog] ~= nil
end

--- Enter or leave fullscreen.
-- @tparam userdata iup
-- @tparam userdata dialog a mapped dialog
-- @tparam boolean on
-- @tparam[opt] table opts `iup_only = true` skips the Win32 path (IUP's FULLSCREEN only)
-- @treturn[1] boolean true when the mode changed, false when it already was so
-- @treturn[2] nil
-- @treturn[2] string why not
function M.set(iup, dialog, on, opts)
	if not dialog then return nil, "no window" end
	local native = windows and not (opts and opts.iup_only)
	if native then
		if on then
			if saved[dialog] then return false end
			local ok, done = pcall(win_enter, dialog)
			if ok and done then return true end
			-- Anything unexpected here: IUP's own mode still gives a fullscreen window.
			saved[dialog] = nil
			return iup_set(iup, dialog, true)
		else
			if saved[dialog] then
				local ok, done, why = pcall(win_exit, dialog)
				if ok then return done, why end
				return nil, done
			end
		end
	end
	return iup_set(iup, dialog, on)
end

return M
