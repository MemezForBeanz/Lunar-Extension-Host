--- The left toolbar: an independent view of root tabs, never a group's child strip.
-- @classmod core.ui.ToolRail
local StripView = require("core.ui.TabStripView")
local winbatch = require("core.lib.winbatch")
local ToolRail = {}
ToolRail.__index = ToolRail
ToolRail.WIDE = 176
ToolRail.NARROW = 48
-- Titles show once the rail is this wide (extending: from about a third of the way).
ToolRail.TITLES_FROM = ToolRail.NARROW + 56
-- ms: the extended state's elements ease in after the rail has finished extending
ToolRail.SETTLE_MS = 150
local SETTING = "tool_rail_collapsed"
-- The strip's own rows: "New group" follows the last tab, the chevron sits at the foot.
-- Shortcuts take the ids after them.
local ADD, FOOT = 1, 2

--- What a row should say about its tab's background work. Running wins: it's still going,
-- and a failure that hasn't been seen waits for it.
-- @tparam table items `core.classes.Activity:list()`
-- @param tab the tab's id
-- @treturn string|nil `"running"`, `"failed"` or nil
function ToolRail.statusOf(items, tab)
	local status
	if tab == nil then return nil end
	for _, item in ipairs(items) do
		if item.tab == tab then
			if item.state == "running" then return "running" end
			if item.state == "failed" and not item.viewed then status = "failed" end
		end
	end
	return status
end

local function resolve(v)
	if type(v) == "function" then return v() end
	return v
end

function ToolRail.new(opts)
	local iup = opts.iup
	local self = setmetatable({ _iup = iup, _root = opts.main, _settings = opts.settings,
		_icon = opts.icon, _is_settings = opts.is_settings, _motion = opts.motion,
		_on_width = opts.on_width, _on_settled = opts.on_settled, _anim = {}, _settle = {},
		_shortcuts = {}, _active_entries = {}, _max_extra = FOOT }, ToolRail)
	self._collapsed = not opts.settings or opts.settings:get(SETTING) ~= false
	if self._on_settled then self._on_settled(self._collapsed and 0 or 1) end
	-- the reactive background's `rail_room`: px free between the rail's last entry ("+")
	-- and its foot, read from the rail's layout when the scene draws (its crescent fades
	-- before the entries reach it)
	local ok, Background = pcall(require, "core.ui.Background")
	if ok and Background.signal then
		local rail = self
		Background.signal("rail_room", { read = function() return rail:room() end })
	end
	self._strip = iup.flattabs({ TABTYPE = "LEFT", TABSBREADTH = tostring(ToolRail.NARROW),
		TABSHIDETITLE = "YES", TABSLETTERS = "YES", TABSALIGNMENT = "ALEFT:ACENTER",
		TABSTEXTELLIPSIS = "YES", EXPAND = "VERTICAL", CANFOCUS = "NO", THEMEROLE = "tool_rail" })
	self._view = StripView.new({ iup = iup, root = opts.main, strip = self._strip,
		is_hidden = function(page)
			return self._is_settings(page) or not self._groups or self._groups:toolbarOf(page) ~= "left"
		end })
	local rail = self
	function self._strip:extrabutton_cb(id, pressed)
		if pressed == 0 then
			if id == ADD and rail._groups then
				local name = rail._prompt and rail._prompt()
				if name then
					rail._groups:_batch(function()
						local group = rail._groups:createGroup(rail._root, name, "user")
						if group then rail._groups:setToolbar(group, "left") end
					end)
				end
			elseif id == FOOT then rail:toggle()
			else
				local entry = rail._active_entries[id - FOOT]
				if entry and entry.run then entry.run() end
			end
		end
		return iup.DEFAULT
	end
	self:_size()
	return self
end

function ToolRail:widget() return self._strip end

function ToolRail:_rects()
	local ok, tabs = pcall(require, "core.imgui.widgets.flattabs")
	return ok and tabs.extraRects and tabs.extraRects(self._strip) or {}
end

--- Px free between the last entry ("+", or the last shortcut) and the collapse chevron at
-- the foot (0 before the first layout).
function ToolRail:room()
	local rects = self:_rects()
	local add, foot = rects[ADD], rects[FOOT]
	if not (add and foot) then return 0 end
	local last = add[2] + add[4]
	for id, rect in pairs(rects) do
		if id ~= FOOT then last = math.max(last, rect[2] + rect[4]) end
	end
	return foot[2] - last
end

--- @tparam table opts `{ groups, order, activity, prompt, shortcuts }`; `shortcuts` is a list
-- of `{ icon, title, tip, run }` shown under "New group" while the rail has no tabs of its own,
-- and `on_shortcuts(shown)` is told when they come and go
function ToolRail:connect(opts)
	self._on_layout = opts.on_layout
	self._groups, self._activity, self._prompt = opts.groups, opts.activity, opts.prompt
	self._shortcuts, self._on_shortcuts = opts.shortcuts or {}, opts.on_shortcuts
	-- the tools of the group in front, over everything else: `tools()` returns its name and a list
	-- of `{ title, image, selected, run }` (nil: none here); `on_tools(listed)` is told on
	-- every change, so the group's own tab bar can stand in for them
	self._tools, self._on_tools = opts.tools, opts.on_tools
	-- the header over "New group" and the shortcuts after it, while the rail is wide
	self._add_section = opts.add_section
	self._view:setOrder(opts.order)
	self:_size()
	if self._activity then self._activity:subscribe(function() self:showStatus() end) end
end

--- The width the rail is drawn at now (between the two while it moves).
function ToolRail:width()
	return self._width or (self._collapsed and ToolRail.NARROW or ToolRail.WIDE)
end

-- Lay the rail out at its current width times the bars' reveal: the workspace beside it
-- takes the rest, so it follows every frame of the motion.
function ToolRail:_apply()
	local iup, strip = self._iup, self._strip
	local full = self:width()
	local width = math.floor(full * (self._reveal or 1) + 0.5)
	iup.SetAttribute(strip, "FLOATING", width == 0 and "YES" or "NO")
	iup.SetAttribute(strip, "VISIBLE", width == 0 and "NO" or "YES")
	iup.SetAttribute(strip, "TABSBREADTH", tostring(math.max(1, width)))
	iup.SetAttribute(strip, "RASTERSIZE", width .. "x")
	iup.SetAttribute(strip, "MINSIZE", width .. "x1")
	iup.SetAttribute(strip, "MAXSIZE", width .. "x65535")
	local wide = width >= ToolRail.TITLES_FROM
	iup.SetAttribute(strip, "TABSHIDETITLE", wide and "NO" or "YES")
	iup.SetAttributeId(strip, "EXTRATITLE", ADD, wide and "New group" or "")
	iup.SetAttributeId(strip, "EXTRATITLE", FOOT, wide and "Collapse" or "")
	self._wide = wide
	self:_applyShortcuts()
	if self._on_width then
		local k = (full - ToolRail.NARROW) / (ToolRail.WIDE - ToolRail.NARROW)
		self._on_width(math.max(0, math.min(1, k)) * (self._reveal or 1))
	end
end

-- The shortcuts to show: all of them while the rail is wide, else those that are not
-- `expanded_only` (the collapsed rail stays a short column of icons). The tab groups have
-- their place in the title bar, so the sidebar never lists them again.
function ToolRail:_buildEntries(compact_only)
	local entries = {}
	for _, shortcut in ipairs(self._shortcuts) do
		if (not compact_only and self._wide) or not shortcut.expanded_only then
			entries[#entries + 1] = shortcut
		end
	end
	return entries
end

-- Whether every entry fits between "New group" and the foot: follow rows that run out of
-- room are drawn over each other, so a short rail trims expanded entries or shows none.
function ToolRail:_entriesFit(entries)
	local rects = self:_rects()
	local add, foot = rects[ADD], rects[FOOT]
	if not (add and foot) then return true end
	local top = add[2]
	for id, rect in pairs(rects) do if id ~= FOOT then top = math.min(top, rect[2]) end end
	local free = foot[2] - (top + add[4])
	if free < 0 then return true end   -- below 0: not laid out yet
	local extra_sec = 0
	if self._wide then
		if self._add_section then extra_sec = 30 end
		for _, entry in ipairs(entries) do
			if entry.section and entry.section ~= "" then extra_sec = extra_sec + 30 end
		end
	end
	return free >= #entries * add[4] + extra_sec
end

function ToolRail:_shortcutsFit()
	return self:_entriesFit(self._shortcuts)
end

-- The shortcuts fill a rail that has no tabs, as icons alone while it is collapsed; anything
-- put in the sidebar replaces them. "New group" keeps its place either way.
function ToolRail:_applyShortcuts()
	local iup, strip = self._iup, self._strip
	local entries, show = {}, false
	local show_workspace_sec = false
	-- the open group's tools lead, if they fit along with the rest
	local tools = {}
	if self._empty and self._tools then
		local name, list = self._tools()
		for i, tool in ipairs(list or {}) do
			tools[i] = { title = tool.title, tip = tool.title, image = tool.image, selected = tool.selected, run = tool.run,
				section = i == 1 and name or nil }
		end
	end
	local function with_tools(list)
		local out = {}
		for _, t in ipairs(tools) do out[#out + 1] = t end
		for _, e in ipairs(list) do out[#out + 1] = e end
		return out
	end
	local listed = false
	if #tools > 0 then
		for _, rest in ipairs({ self:_buildEntries(false), self:_buildEntries(true), {} }) do
			local all = with_tools(rest)
			if self:_entriesFit(all) then
				entries, show, listed = all, true, true
				show_workspace_sec = self._wide and self._add_section ~= nil
				break
			end
		end
	end
	if self._empty and not listed then
		local full = self:_buildEntries(false)
		if self:_entriesFit(full) then
			entries, show = full, true
			show_workspace_sec = self._wide and self._add_section ~= nil
		elseif self._wide then
			local compact = self:_buildEntries(true)
			if self:_entriesFit(compact) then entries, show = compact, true end
		end
	end
	self._active_entries = show and entries or {}
	self._active_tools = listed and #tools or 0
	iup.SetAttributeId(strip, "EXTRASECTION", ADD, show_workspace_sec and self._add_section or nil)
	iup.SetAttributeId(strip, "EXTRAGAP", ADD, listed and not self._wide and "YES" or nil)
	local order = {}
	for i = 1, self._active_tools do order[i] = FOOT + i end
	order[#order + 1] = ADD
	for i = self._active_tools + 1, #self._active_entries do order[#order + 1] = FOOT + i end
	-- the strip's own selection colour goes while its tabs aren't in front: a chosen entry keeps it
	iup.SetAttribute(strip, "EXTRASELCOLOR", self._view and self._view:selectedColor() or nil)
	iup.SetAttribute(strip, "EXTRAORDER", listed and table.concat(order, ",") or nil)
	for i, entry in ipairs(self._active_entries) do
		local id = FOOT + i
		iup.SetAttributeId(strip, "EXTRAFOLLOW", id, "YES")
		iup.SetAttributeId(strip, "EXTRATITLE", id, self._wide and (resolve(entry.title) or "") or "")
		iup.SetAttributeId(strip, "EXTRATIP", id, resolve(entry.tip) or "")
		local image = entry.image or entry.icon and self._icon(resolve(entry.icon), 16)
		if image then iup.SetAttributeId(strip, "EXTRAIMAGE", id, image) end
		iup.SetAttributeId(strip, "EXTRASECTION", id, (self._wide and entry.section) or nil)
		iup.SetAttributeId(strip, "EXTRAGAP", id, (not self._wide and entry.section and not (listed and i == 1)) and "YES" or nil)
		-- where the entry's place is open (Settings, a focused pane) it shows chosen, wide or not
		iup.SetAttributeId(strip, "EXTRAVALUE", id, resolve(entry.selected) and "YES" or "NO")
		for _, key in ipairs({ "EXTRAFORECOLOR", "EXTRAHIGHCOLOR", "EXTRAPRESSCOLOR", "EXTRABORDERCOLOR" }) do
			iup.SetAttributeId(strip, key, id, iup.GetAttributeId(strip, key, ADD))
		end
	end
	local top_id = FOOT + #self._active_entries
	for id = top_id + 1, self._max_extra or FOOT do
		iup.SetAttributeId(strip, "EXTRASECTION", id, nil)
		iup.SetAttributeId(strip, "EXTRAGAP", id, nil)
		iup.SetAttributeId(strip, "EXTRAVALUE", id, "NO")
	end
	if top_id > (self._max_extra or FOOT) then self._max_extra = top_id end
	if self._on_tools then self._on_tools(listed) end
	if self._on_shortcuts and self._shown ~= show then self._shown = show; self._on_shortcuts(show and true or false) end
	local count = tostring(top_id)
	if iup.GetAttribute(strip, "EXTRABUTTONS") ~= count then
		iup.SetAttribute(strip, "EXTRABUTTONS", count)
	end
	iup.Update(strip)
end

function ToolRail:_size()
	local iup, strip = self._iup, self._strip
	-- "+" right under the last rail entry; the collapse chevron stays at the foot
	iup.SetAttribute(strip, "EXTRAFOLLOW1", "YES")
	for id, name in ipairs({ "add", self._collapsed and "chevron--right" or "chevron--left" }) do
		local image = self._icon(name, 16)
		if image then iup.SetAttributeId(strip, "EXTRAIMAGE", id, image) end
	end
	iup.SetAttributeId(strip, "EXTRATIP", ADD, "New sidebar group")
	iup.SetAttributeId(strip, "EXTRATIP", FOOT, self._collapsed and "Expand sidebar (Ctrl+B)" or "Collapse sidebar (Ctrl+B)")
	self:_apply()
end

--- Change occupied width without changing the remembered expand/collapse choice.
function ToolRail:setReveal(progress)
	self._reveal = progress
	self:_apply()
end

function ToolRail:refresh()
	if not self._groups then return end
	self._empty = true
	for _, shown in ipairs((self._view:sync(self._groups:_children(self._root)))) do
		if shown then self._empty = false; break end
	end
	self:_applyShortcuts()
	self:showStatus()
end

function ToolRail:showStatus()
	if not (self._activity and self._groups) then return end
	local iup, strip = self._iup, self._strip
	local items, palette = self._activity:list(), require("core.ui.ThemeReactor").palette()
	local function status(page)
		if not self._groups:isGroupStrip(page) then
			return ToolRail.statusOf(items, iup.GetAttribute(page, "HOSTTABOWNERID"))
		end
		local result
		for _, child in ipairs(self._groups:_children(page)) do
			local value = status(child)
			if value == "running" then return value end
			result = result or value
		end
		return result
	end
	for i, page in ipairs(self._groups:_children(self._root)) do
		local value = status(page)
		iup.SetAttributeId(strip, "TABDOTCOLOR", i - 1,
			value == "running" and palette.accent or value == "failed" and palette.error or nil)
		local title = iup.GetAttributeId(strip, "TABTITLE", i - 1) or ""
		iup.SetAttributeId(strip, "TABTIP", i - 1, title .. (value and (": " .. value) or ""))
	end
	iup.Update(strip)
end

-- A narrow window borrows the rail's space without overwriting the user's
-- preferred width. An explicit toggle always takes precedence.
function ToolRail:fit(width)
	local compact = width < 960
	if compact == self._compact then return end
	self._compact = compact
	if compact and not self._collapsed then
		self._restore = true
		self:toggle(true)
	elseif not compact and self._restore then
		self._restore = nil
		self:toggle(true)
	end
end

--- Extend or collapse. The rail moves between its widths with the shared motion (the
-- workspace, the sheet and the dock resize with it in the same frames; the background's
-- crescent follows through `on_width`); without motion it jumps.
function ToolRail:toggle(transient)
	local from = self:width()
	self._collapsed = not self._collapsed
	if not transient then self._restore = nil end
	if self._settings and not transient then
		self._settings:set(SETTING, self._collapsed)
		self._settings:save()
	end
	local to = self._collapsed and ToolRail.NARROW or ToolRail.WIDE
	local iup = self._iup
	local function frame(v)
		self._width = v
		winbatch.batch(iup, self._strip, function()
			self:_apply()
			iup.Refresh(self._strip)
		end)
	end
	self._width = from
	self:_size()
	self:refresh()
	-- the extended state's own elements (the crescent) come in only once the rail is fully
	-- extended, over SETTLE_MS, and go the moment it starts to collapse
	local settled = self._on_settled
	local function resized()
		-- Toggling the sidebar changes page widths without resizing the window.
		if self._on_layout then self._on_layout() end
		if self._collapsed or not settled then return end
		if self._motion then
			self._motion:animate({ target = self._settle, from = 0, to = 1, duration = ToolRail.SETTLE_MS,
				curve = "entrance", on_frame = settled })
		else settled(1) end
	end
	if settled then
		if self._motion then self._motion:cancel({ target = self._settle }) end
		settled(0)
	end
	if self._motion and from ~= to then
		self._motion:animate({ target = self._anim, from = from, to = to, distance = math.abs(to - from),
			curve = "standard", on_frame = frame,
			on_done = function(completed)
				self._width = nil
				if completed then resized() end
			end })
	else
		-- a toggle reversed before the last one's first frame lands on its own width: the
		-- earlier slide must not run on past it
		if self._motion then self._motion:cancel({ target = self._anim }) end
		self._width = nil
		frame(to)
		self._width = nil
		resized()
	end
end

function ToolRail:themeChanged()
	self._view:themeChanged()
	self:_size()
end

function ToolRail:jump(n)
	if not self._groups then return false end
	for _, page in ipairs(self._groups:_children(self._root)) do
		if not self._is_settings(page) and self._groups:toolbarOf(page) == "left" then
			n = n - 1
			if n == 0 then
				self._groups:setActiveRoot(self._root)
				return self._groups:reveal(page)
			end
		end
	end
	return false
end

return ToolRail
