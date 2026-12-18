-- scripts/ui_fixtures.lua -- generic UI capture/demo fixture loader and
-- deterministic ToolPage state helper for scripts/ui_capture.lua and scripts/ui_demo.lua.
--
-- Set LUNAR_UI_FIXTURES to a Lua file returning page fixtures (for example,
-- sample data for external organization-pack pages). Each entry may be keyed by
-- normalized tab title (lowercase, spaces replaced with underscores), or mapped
-- via an optional `aliases` table or `for_tab(shell, title)` function. Optional
-- `tool_names`, `tool_output`, `tools_only`, and `on_tool_state(page, state)`
-- hooks customize deterministic working/failed states for external tool pages.
local M = {}

local external
do
	local path = os.getenv("LUNAR_UI_FIXTURES")
	if path and path ~= "" then
		external = assert(dofile(path), "LUNAR_UI_FIXTURES must return a table")
		assert(type(external) == "table", "LUNAR_UI_FIXTURES must return a table")
	end
end

M.tools_only = external and external.tools_only or nil

-- Log text per state for a page title, shown in the page's dock. An external file brings its own.
M.tool_output = {
	["Sample Tool"] = { working = "Reading input...", failed = "Error: incomplete device record",
		summary = "Incomplete device record" },
}

--- The fixture for a tab, by its title, if one is loaded and the page has registered.
function M.for_tab(shell, title)
	local page = shell.pages and shell.pages[title]
	if not page then return nil end
	if external then
		if type(external.for_tab) == "function" then
			local fn = external.for_tab(shell, title)
			if fn then return fn end
		end
		local alias = external.aliases and external.aliases[title]
		local key = alias or title:lower():gsub("%s+", "_")
		if type(external[key]) == "function" then
			return function() external[key](page) end
		end
	end
	local key = title:lower():gsub("%s+", "_")
	if type(M[key]) == "function" then
		return function() M[key](page) end
	end
end

-- Deterministic presentation states: never start jobs or make network requests.
function M.tool_state(page, state)
	if page.opts and tostring(page.opts.id):match("^media%-") then
		if page.mediaCaptureState then page.mediaCaptureState(state) end
		return
	end
	page.captureState = state
	local iup = page.iup
	local Kit = require("core.ui.Kit")
	local names = external and external.tool_names or nil
	local output_map = external and external.tool_output or M.tool_output
	local name = (names and names[page.opts.title]) or "Operation"
	local transcript = output_map and output_map[page.opts.title] or nil
	if transcript and not page.dockContent then
		page:ensureDock{ widget = iup.text{ MULTILINE = "YES", READONLY = "YES", EXPAND = "YES", THEMEROLE = "outputlog" } }
	end
	if not page.capturePlaceholder then
		page.capturePlaceholder = Kit.statusLine(iup, "info", "")
		iup.Append(page.mainHost, page.capturePlaceholder)
	end
	local keep_custom = external and type(external.on_tool_state) == "function" and external.on_tool_state(page, state)
	if page.inspector then page:openInspector(false) end
	-- a dashboard keeps its content when a request fails: the failure is in the header and dock
	local keep = (keep_custom == true) or page.opts.archetype == "dashboard"
	Kit.show(iup, page.main, keep, page.stateLine)
	Kit.show(iup, page.capturePlaceholder, not keep, page.stateLine)
	local working = state == "working"
	local sentence = working and (name .. " in progress") or (name .. " failed. Review the output and retry.")
	Kit.setStatus(iup, page.capturePlaceholder, "idle", working and "Waiting for results..." or "Results will appear here after a completed run.")
	page:setState(working and "working" or "error", sentence)
	page:setRunState(working and "working" or "failed", working and 0.5 or nil)
	if not (page.opts.primary and page.opts.primary.widget) then iup.SetAttribute(page.primary, "TITLE", working and "Stop" or "Retry") end
	if page.opts.primary and page.opts.primary.widget then
		local target = page.primaryIconTarget
		local n = 0
		while iup.GetChild(page.primary, n) do
			local child = iup.GetChild(page.primary, n)
			Kit.show(iup, child, child == target, page.stateLine)
			n = n + 1
		end
		iup.SetAttribute(target, "TITLE", working and "Stop" or "Retry")
		iup.SetAttribute(target, "ACTIVE", "YES")
	end
	if page.dockContent then
		local function write_output(w)
			local class = iup.GetClassName(w)
			if class == "text" then iup.SetAttribute(w, "VALUE", transcript and transcript[state] or (name .. " started.")) end
			local n = 0
			while iup.GetChild(w, n) do write_output(iup.GetChild(w, n)); n = n + 1 end
		end
		write_output(page.dockContent)
		page:setDockSummary(working and "info" or "error", working and "Waiting for output" or (transcript and transcript.summary or "Operation stopped before completion"), not working and function() page:openDock(true) end or nil)
		if working then page:openDock(false) end
	end
end

return M
