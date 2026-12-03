--- Fullscreen for a page: the window covers its monitor and everything around the page
-- slides away, on the shared motion director (so it follows the motion switch and speed,
-- and happens at once without motion).
--
-- The host does the window and the shell (`HostAPI:setImmersive`); `on_frame(hidden)`
-- lets the page move its own parts in the same frames, from 0 (all shown) to 1 (all
-- hidden). The page widget never leaves its dialog, so a native video host keeps its HWND.
-- Without a host that offers it, the window still goes fullscreen on its own.
-- @module core.ui.Fullscreen

local WindowFullscreen = require("core.platform.fullscreen")

local M = {}

--- A fullscreen switch for one page.
-- @tparam table opts `iup`, `dialog`, `context` (the host), `page` (the page's widget),
--   `on_frame(hidden)`, `on_change(active)`
function M.new(opts)
	opts = opts or {}
	local iup, dialog, ctx = opts.iup, opts.dialog, opts.context
	local active = false
	local escape

	local api = {}

	local function hosted()
		return ctx and ctx.setImmersive ~= nil and ctx._immersive_handler ~= nil
	end

	local function changed()
		if opts.on_change then pcall(opts.on_change, active) end
	end

	function api.active()
		return active
	end

	function api.enter()
		if active then return true end
		if hosted() then
			local ok, why = ctx:setImmersive(true, { page = opts.page, on_frame = opts.on_frame,
				on_exit = function()
					-- The host left fullscreen itself (Escape, another page). Its frames bring
					-- the page's parts back, so only the state changes here.
					if not active then return end
					active = false
					changed()
				end })
			if not ok then return nil, why end
			active = true
			changed()
			return true
		end
		if not dialog then return false end
		local ok, why = WindowFullscreen.set(iup, dialog, true)
		if ok == nil then return nil, why end
		active = true
		if opts.on_frame then pcall(opts.on_frame, 1) end
		-- Register this only while fullscreen is active, so Escape keeps its
		-- normal meaning everywhere else.
		if ctx and ctx.registerShortcut and iup.K_ESC then
			escape = ctx:registerShortcut(iup.K_ESC, function()
				if api.active() then api.exit() end
			end)
		end
		changed()
		return true
	end

	function api.exit()
		if not active then return false end
		active = false
		if hosted() then
			local ok, why = ctx:setImmersive(false)
			changed()
			if ok == nil then return nil, why end
			return true
		end
		if escape and ctx and ctx.unregisterShortcut then
			ctx:unregisterShortcut(escape)
			escape = nil
		end
		local ok, why = WindowFullscreen.set(iup, dialog, false)
		if opts.on_frame then pcall(opts.on_frame, 0) end
		changed()
		if ok == nil then return nil, why end
		return true
	end

	function api.toggle()
		if active then return api.exit() end
		return api.enter()
	end

	function api.close()
		if active then return api.exit() end
		return true
	end

	return api
end

return M
