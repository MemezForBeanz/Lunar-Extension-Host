local Fullscreen = require("core.ui.Fullscreen")
local WindowFullscreen = require("core.platform.fullscreen")

local function fake_iup(attrs)
	local iup = { K_ESC = 27 }
	function iup.GetAttribute(widget, name) return attrs[widget] and attrs[widget][name] end
	function iup.SetAttribute(widget, name, value)
		attrs[widget] = attrs[widget] or {}
		attrs[widget][name] = value
	end
	return iup
end

describe("Fullscreen", function()
	it("asks the host for fullscreen around the page and follows the host out of it", function()
		local calls, frames = {}, {}
		local ctx = { _immersive_handler = true }
		function ctx:setImmersive(on, opts)
			calls[#calls + 1] = { on = on, opts = opts }
			return true
		end
		local changes = {}
		local controller = Fullscreen.new({ iup = fake_iup({}), dialog = "dialog", context = ctx, page = "page",
			on_frame = function(v) frames[#frames + 1] = v end,
			on_change = function(active) changes[#changes + 1] = active end })

		assert.is_true(controller.enter())
		assert.is_true(controller.active())
		assert.is_true(calls[1].on)
		assert.equals("page", calls[1].opts.page)
		calls[1].opts.on_frame(0.5)
		assert.same({ 0.5 }, frames)

		-- Escape, handled by the host: the host animates the page back itself.
		calls[1].opts.on_exit()
		assert.is_false(controller.active())
		assert.same({ true, false }, changes)
		assert.same({ 0.5 }, frames)

		assert.is_true(controller.toggle())
		assert.is_true(controller.toggle())
		assert.is_false(calls[#calls].on)
		assert.is_false(controller.active())
	end)

	it("still fullscreens the window on its own without a host that offers it", function()
		local attrs = { dialog = {} }
		local escape, removed
		local ctx = {
			registerShortcut = function(_, key, fn) escape = { key = key, fn = fn }; return escape end,
			unregisterShortcut = function(_, entry) removed = entry end,
		}
		local frames = {}
		local controller = Fullscreen.new({ iup = fake_iup(attrs), dialog = "dialog", context = ctx,
			on_frame = function(v) frames[#frames + 1] = v end })
		assert.is_true(controller.enter())
		assert.equals("YES", attrs.dialog.FULLSCREEN)
		assert.equals(27, escape.key)
		escape.fn()
		assert.equals("NO", attrs.dialog.FULLSCREEN)
		assert.equals(escape, removed)
		assert.is_false(controller.active())
		assert.same({ 1, 0 }, frames)
	end)

	it("does not toggle a missing dialog", function()
		local controller = Fullscreen.new({ iup = {}, dialog = nil })
		assert.is_false(controller.toggle())
		assert.is_false(controller.active())
	end)
end)

describe("WindowFullscreen", function()
	it("uses the toolkit's own fullscreen where it is asked to, and only changes once", function()
		local attrs = { dialog = {} }
		local iup = fake_iup(attrs)
		local dialog = {}
		attrs[dialog] = {}
		assert.is_true(WindowFullscreen.set(iup, dialog, true, { iup_only = true }))
		assert.equals("YES", attrs[dialog].FULLSCREEN)
		assert.is_true(WindowFullscreen.active(dialog))
		assert.is_false(WindowFullscreen.set(iup, dialog, true, { iup_only = true }))
		assert.is_true(WindowFullscreen.set(iup, dialog, false, { iup_only = true }))
		assert.equals("NO", attrs[dialog].FULLSCREEN)
		assert.is_false(WindowFullscreen.active(dialog))
		assert.is_false(WindowFullscreen.set(iup, dialog, false, { iup_only = true }))
	end)

	it("falls back to the toolkit when the window has no native handle", function()
		local attrs = {}
		local iup = fake_iup(attrs)
		local dialog = {}
		assert.is_true(WindowFullscreen.set(iup, dialog, true))
		assert.equals("YES", attrs[dialog].FULLSCREEN)
		assert.is_true(WindowFullscreen.set(iup, dialog, false))
		assert.equals("NO", attrs[dialog].FULLSCREEN)
	end)
end)
