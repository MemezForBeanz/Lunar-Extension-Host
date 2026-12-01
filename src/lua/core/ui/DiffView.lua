--- Read-only comparison surface in the Code workbench.
-- The displayed documents contain alignment rows, but language servers receive
-- only the original text. Adapters translate every gesture and diagnostic at
-- the boundary so presentation never changes the document's protocol positions.
-- @classmod core.ui.DiffView
local L = require("core.lib.CarbonLayout")
local Kit = require("core.ui.Kit")
local CodeView = require("core.ui.CodeView")
local CodeBinder = require("core.ui.CodeBinder")
local Model = require("core.ui.DiffModel")
local DiffView = {}
DiffView.__index = DiffView
local sequence = 0
local SIDES = { "left", "right" }

local function adapter(owner, side)
	local source = owner.spec[side]
	local hooks = {}
	local proxy = { rich = owner.views[side].rich, hooks = hooks }
	local function visible() return owner.views[owner.model.mode == "inline" and "right" or side] end
	function proxy:text() return source.text end
	function proxy:lineText(line) return owner.model[side][line + 1] or "" end
	function proxy:caret()
		local row, col = visible():caret()
		return ((owner.model.rows[row + 1] or {})[side] or 1) - 1, col
	end
	function proxy:pointOf(line, column) return visible():pointOf((owner.model.maps[side][line + 1] or 1) - 1, column) end
	function proxy:wordAt(line, column) return visible():wordAt((owner.model.maps[side][line + 1] or 1) - 1, column) end
	function proxy:isReadOnly() return true end
	function proxy:diagnosticsAt(line, column)
		local out = {}
		for _, d in ipairs(self.diagnostics or {}) do
			if (d.line < line or (d.line == line and d.column <= column))
				and ((d.end_line or d.line) > line or ((d.end_line or d.line) == line and (d.end_column or d.column + 1) >= column)) then
				out[#out + 1] = d
			end
		end
		return out
	end
	function proxy:setDiagnostics(list)
		self.diagnostics = list
		owner:diagnostics()
	end
	for _, event in ipairs({ "Change", "Hover", "Char", "Key", "Click", "Scroll", "Blur" }) do
		proxy["on" .. event] = function(_, fn) hooks[event] = fn end
	end
	return proxy
end

--- Create a diff from validated, loaded sides. Workbench owns file I/O and tabs.
function DiffView.new(opts)
	local self = setmetatable({ spec = opts.spec, iup = opts.iup, views = {}, binders = {}, proxies = {}, opts = opts }, DiffView)
	local iup, spec = self.iup, self.spec
	self.projections = {}
	self.sources = { left = spec.left, right = spec.right }
	self.model = Model.new(spec.left.text, spec.right.text, spec.mode)
	local function button(title, action)
		return Kit.button(iup, { title = title, action = action, role = "actionbutton" })
	end
	self.count = iup.flatlabel({ TITLE = #self.model.changes .. " changes", THEMEROLE = "settingslabel_muted" })
	local controls = {
		button("Previous change", function() self:jump(-1) end), button("Next change", function() self:jump(1) end),
		button("Split / inline", function() self:setMode(self.model.mode == "split" and "inline" or "split") end),
	}
	if spec.left.path then controls[#controls + 1] = button("Open left", function() opts.open(spec.left.path) end) end
	if spec.right.path then controls[#controls + 1] = button("Open right", function() opts.open(spec.right.path) end) end
	controls[#controls + 1] = self.count
	local toolbar = L.row(iup, controls)
	self.columns = {}
	for _, side in ipairs(SIDES) do
		local source = spec[side]
		local view = CodeView.new(iup, { language = CodeView.languageOf(source.path or source.name), text = "", read_only = true })
		self.views[side] = view
		iup.SetAttribute(view:control(), "TIP", (spec[side .. "_label"] or source.path or source.name) .. "; read-only diff. F7 next change, Shift+F7 previous. Enter expands unchanged lines.")
		local caption = iup.flatlabel({ TITLE = spec[side .. "_label"] or source.path or source.name,
			THEMEROLE = "settingslabel_muted", ELLIPSIS = "YES", EXPAND = "HORIZONTAL", RASTERSIZE = "1x" })
		local status = iup.flatlabel({ TITLE = "", THEMEROLE = "settingslabel_muted", ELLIPSIS = "YES", EXPAND = "HORIZONTAL", RASTERSIZE = "1x" })
		self.columns[side] = L.stack(iup, { caption, status, view:widget(), EXPAND = "YES" })
		self[side .. "_status"] = status
	end
	self.body = iup.split({ self.columns.left, self.columns.right, EXPAND = "YES", VALUE = "500", AUTOHIDE = "YES", SHOWGRIP = "SASH" })
	self.page = L.stack(iup, { toolbar, self.body, EXPAND = "YES" })
	self:render()
	sequence = sequence + 1
	for _, side in ipairs(SIDES) do
		local source = spec[side]
		local proxy = adapter(self, side)
		self.proxies[side] = proxy
		local virtual_uri = "untitled:lunar-diff-" .. sequence .. "/" .. side .. "/" ..
			(source.name:gsub("([^%w._~-])", function(c) return string.format("%%%02X", c:byte()) end))
		self.binders[side] = CodeBinder.attach({
			iup = iup, view = proxy, path = source.path or source.name,
			uri = not source.path and virtual_uri or nil, snapshot_uri = virtual_uri,
			registry = opts.registry, diagnostics = opts.diagnostics, popup = opts.popup, navigate = opts.navigate,
			on_tokens = function(tokens)
				source.semantic = tokens
				for _, pane in ipairs(SIDES) do self.views[pane]:setSourceRows(self.sources, self.projections[pane]) end
			end,
			on_status = function(_, message)
				iup.SetAttribute(self[side .. "_status"], "TITLE", message or "")
				if not source.path then iup.SetAttribute(self[side .. "_status"], "TITLE", "Virtual document; server support varies. " .. (message or "")) end
				iup.SetAttribute(self[side .. "_status"], "TIP", source.path and message or "Virtual document: server features depend on URI support; syntax highlighting remains available.")
			end,
		})
	end
	self:_hooks()
	return self
end

function DiffView:diagnostics()
	for _, displayed in ipairs(SIDES) do
		local list = {}
		for _, side in ipairs(SIDES) do
			if self.model.mode == "inline" or side == displayed then
				for _, d in ipairs((self.proxies[side] or {}).diagnostics or {}) do
					local row = self.model.maps[side][d.line + 1]
					if row then
						local mapped = {}
						for k, v in pairs(d) do mapped[k] = v end
						mapped.line, mapped.end_line = row - 1, (self.model.maps[side][(d.end_line or d.line) + 1] or row) - 1
						list[#list + 1] = mapped
					end
				end
			end
		end
		self.views[displayed]:setDiagnostics(list)
	end
end

function DiffView:render()
	for _, side in ipairs(SIDES) do
		local text, decorations, projection = {}, {}, {}
		for _, row in ipairs(self.model.rows) do
			local actual = self.model.mode == "inline" and (row.right and "right" or "left") or side
			text[#text + 1] = row.kind == "collapse" and (row.count .. " unchanged lines (Enter or click to expand)") or (self.model[actual][row[actual]] or "")
			projection[#projection + 1] = { side = actual, line = row[actual], length = #text[#text] }
			local range = (self.spec.ranges or {})[actual]
			local number = row[actual]
			decorations[#decorations + 1] = { label = self.model.mode == "inline"
				and string.format("%s %s", row.left or "-", row.right or "-") or tostring(number or ""),
				kind = range and number and number >= range[1] and number <= range[2] and "focus" or row.kind,
				words = row.words and row.words[actual], side = actual }
		end
		self.views[side]:setText(table.concat(text, "\n"))
		self.views[side]:setLineDecorations(decorations)
		self.projections[side] = projection
		self.views[side]:setSourceRows(self.sources, projection)
	end
	Kit.show(self.iup, self.columns.left, self.model.mode == "split", self.body)
	self.iup.SetAttribute(self.body, "VALUE", self.model.mode == "split" and "500" or "0")
	self:diagnostics()
	self.iup.Refresh(self.page or self.body)
end

function DiffView:_hooks()
	for _, displayed in ipairs(SIDES) do
		local view = self.views[displayed]
		local function target(line)
			local row = self.model.rows[(line or 0) + 1] or {}
			local side = self.model.mode == "inline" and (row.right and "right" or "left") or displayed
			return self.proxies[side].hooks, row[side] and row[side] - 1, row
		end
		view:onHover(function(line, column, point)
			local hooks, source = target(line)
			if hooks.Hover then hooks.Hover(line and source, column, point) end
		end)
		view:onClick(function(line, column, status)
			local hooks, source, row = target(line)
			if row.kind == "collapse" then self.model:expand(row.hunk); self:render(); return true end
			return source and hooks.Click and hooks.Click(source, column, status)
		end)
		view:onKey(function(key)
			if key == self.iup.K_F7 then self:jump(1); return true end
			if key == self.iup.K_sF7 then self:jump(-1); return true end
			local line = view:caret()
			local hooks, source, row = target(line)
			if key == self.iup.K_CR and row.kind == "collapse" then self.model:expand(row.hunk); self:render(); return true end
			return source and hooks.Key and hooks.Key(key)
		end)
		view:onCaret(function(line) self.row, self.active_side = line + 1, displayed end)
		view:onScroll(function()
			self.opts.popup:hide()
			if self.scrolling or self.model.mode ~= "split" then return end
			self.scrolling = true
			self.views[displayed == "left" and "right" or "left"]:scrollToLine(view:firstVisibleLine())
			self.scrolling = false
		end)
		view:onBlur(function() self.opts.popup:hide() end)
	end
end

--- Move to a change, wrapping to the other end of the comparison.
function DiffView:jump(delta)
	local row = self.model:next(self.row or 0, delta)
	if not row then return end
	self.row = row
	for _, view in pairs(self.views) do view:goTo(row - 1, 0) end
	self.views.right:focus()
end

--- Change presentation while keeping the selected source hunk in view.
function DiffView:setMode(mode)
	local old = self.model.rows[self.row or 1]
	self.model:setMode(mode)
	self:render()
	for row, item in ipairs(self.model.rows) do if old and item.hunk == old.hunk then
		self.row = row; self.views.right:goTo(row - 1, 0); break
	end end
end

--- Reveal a one-based source position, expanding its context when necessary.
function DiffView:focus(side, line)
	for id, h in ipairs(self.model.hunks) do
		local first, last = side == "left" and h.a_from or h.b_from, side == "left" and h.a_to or h.b_to
		if line >= first and line <= last then self.model:expand(id); break end
	end
	self:render()
	self.row = self.model.maps[side][line] or 1
	for _, view in pairs(self.views) do view:goTo(self.row - 1, 0) end
	self.views[self.model.mode == "inline" and "right" or side]:focus()
end

--- Release both protocol documents before the workbench destroys the page.
function DiffView:detach() for _, binder in pairs(self.binders) do binder:detach() end end

--- Refresh both language notices after a server state change.
function DiffView:refreshStatus() for _, binder in pairs(self.binders) do binder:refreshStatus() end end

--- The workbench's definition command follows the currently focused source.
function DiffView:definition()
	local displayed = self.active_side or "right"
	local line = self.views[displayed]:caret()
	local row = self.model.rows[line + 1] or {}
	local side = self.model.mode == "inline" and (row.right and "right" or "left") or displayed
	if row[side] then self.binders[side]:definition() end
end
return DiffView
