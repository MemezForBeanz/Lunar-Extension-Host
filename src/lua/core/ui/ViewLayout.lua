--- Remembered shell visibility, animated by the host's shared motion director.
local winbatch = require("core.lib.winbatch")
local Layout = {}
Layout.__index = Layout
local MIN_HEIGHT = 120 -- the terminal's own minimum

function Layout.new(opts)
	local settings = opts.settings
	local self = setmetatable({ _iup = opts.iup, _root = opts.root, _motion = opts.motion,
		_settings = settings, _rail = opts.rail, _status = opts.status, _terminal = opts.terminal,
		_title = opts.title, _edges = opts.edges, _hidden = 0, _immersive = false, _immersive_target = {},
		_listeners = {}, _bars = not settings or settings:get("view_bars_visible") ~= false,
		_open = settings and settings:get("terminal_open") == true or false,
		_height = math.max(MIN_HEIGHT, math.min(900, tonumber(settings and settings:get("terminal_height")) or 260)),
		_bar_target = {}, _terminal_target = {} }, Layout)
	self._bar_progress = self._bars and 1 or 0
	self._terminal_height = self._open and self._height or 0
	self:_barsFrame(self._bar_progress)
	self:_terminalFrame(self._terminal_height)
	return self
end

function Layout:barsVisible() return self._bars end
function Layout:terminalVisible() return self._open end
function Layout:onChange(fn)
	self._listeners[#self._listeners + 1] = fn
	return function()
		for i, listener in ipairs(self._listeners) do if listener == fn then table.remove(self._listeners, i); break end end
	end
end
function Layout:_changed(key, value)
	if self._settings then self._settings:set(key, value); self._settings:save() end
	for _, fn in ipairs(self._listeners) do pcall(fn, self) end
end
function Layout:_refresh(fn)
	winbatch.batch(self._iup, self._root, function()
		fn()
		if self._root then self._iup.Refresh(self._root) end
	end)
end
--- Say what to recompute when the status bar's height changes: the page's height cap
-- comes from it, and the page can't grow into space the cap doesn't allow.
-- @tparam function fn
function Layout:setBudget(fn) self._budget = fn end
-- Fullscreen hides the chrome on top of whatever the bars and terminal are set to, so
-- each frame shows the smaller of the two, and leaving fullscreen lands back on both.
function Layout:_shell(fn)
	self:_refresh(function()
		local shown = 1 - self._hidden
		if fn then fn(shown) end
		self._rail:setReveal(self._bar_progress * shown)
		self._status:setReveal(self._bar_progress * shown)
		self._terminal:setHeight(self._terminal_height * shown)
		if self._title then self._title:setReveal(shown) end
		if self._edges then self._edges(shown) end
		if self._budget then self._budget() end
	end)
end
--- Say how tall the terminal may be: `fn()` returns the height the panes above leave
-- (nil when unknown). The terminal keeps its own minimum.
-- @tparam function fn
function Layout:setRoom(fn) self._room = fn end
function Layout:_barsFrame(value)
	self._bar_progress = value
	self:_shell()
end
function Layout:_terminalFrame(value)
	local room = value > 0 and self._room and self._room()
	if room then value = math.min(value, math.max(MIN_HEIGHT, math.floor(room))) end
	self._terminal_height = value
	self:_shell()
end
function Layout:immersive() return self._immersive end
--- Hide every part of the shell, animated like the bars, or bring it back. Session state:
-- nothing is saved, and the bars and terminal keep their own settings throughout.
-- @tparam boolean on
-- @tparam[opt] table opts `on_frame(hidden)` runs inside each frame's layout batch, from 0
--   (all shown) to 1 (all hidden), so a page can move its own parts with the shell; `on_done()`
function Layout:setImmersive(on, opts)
	opts = opts or {}
	on = on == true
	self._immersive = on
	local frame = opts.on_frame
	local function step(v)
		self._hidden = v
		self:_shell(frame and function() pcall(frame, v) end)
	end
	local to = on and 1 or 0
	if self._motion then
		self._motion:animate({ target = self._immersive_target, from = self._hidden, to = to,
			distance = 176 * math.abs(to - self._hidden), curve = "standard", on_frame = step,
			on_done = function(completed) if completed and opts.on_done then opts.on_done() end end })
	else
		step(to)
		if opts.on_done then opts.on_done() end
	end
end
function Layout:_animate(target, from, to, frame)
	if self._motion then
		self._motion:animate({ target = target, from = from, to = to, distance = math.abs(to - from),
			curve = "standard", on_frame = frame })
	else frame(to) end
end
function Layout:toggleBars()
	self._bars = not self._bars
	self:_changed("view_bars_visible", self._bars)
	local from = self._bar_progress
	if self._motion then
		self._motion:animate({ target = self._bar_target, from = from, to = self._bars and 1 or 0,
			distance = 176 * math.abs((self._bars and 1 or 0) - from), curve = "standard",
			on_frame = function(v) self:_barsFrame(v) end })
	else self:_barsFrame(self._bars and 1 or 0) end
end
function Layout:toggleTerminal()
	self._open = not self._open
	self:_changed("terminal_open", self._open)
	self:_animate(self._terminal_target, self._terminal_height, self._open and self._height or 0,
		function(v) self:_terminalFrame(v) end)
	if self._open and self._terminal.focus then self._terminal:focus() end
end
function Layout:setTerminalHeight(height)
	self._height = math.max(MIN_HEIGHT, math.min(900, math.floor(height + 0.5)))
	if self._motion then self._motion:cancel({ target = self._terminal_target }) end
	if self._open then self:_terminalFrame(self._height) end
end
function Layout:saveTerminalHeight()
	if self._settings then self._settings:set("terminal_height", self._height); self._settings:save() end
end
function Layout:terminalHeight() return self._height end
return Layout
