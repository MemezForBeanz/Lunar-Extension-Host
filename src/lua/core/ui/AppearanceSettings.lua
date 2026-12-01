--- The host's own "Appearance" settings section: palette, light or dark, and motion.
--
-- The palette selector stays in sync with the top-bar Theme menu (both come from
-- `ThemeManager`), and the Dark mode toggle with the moon button: all three follow
-- whatever theme is on screen. A setting the org profile locks shows greyed out with a note,
-- and a change is applied only when the write succeeded.
--
-- @module core.ui.AppearanceSettings

local FlatDropdown = require("core.ui.FlatDropdown")

local M = {}

--- Motion speed choices, as shown and as `motion_scale` values.
M.SPEEDS = { "0.5x (faster)", "0.75x", "1x (default)", "1.5x", "2x (slower)" }
M.SPEED_VALUES = { 0.5, 0.75, 1.0, 1.5, 2.0 }

--- The list position (1-based) of the choice nearest `scale`; 1x when unset.
-- @tparam number|string|nil scale
-- @treturn number
function M.speed_index(scale)
	scale = tonumber(scale) or 1.0
	local best, best_d = 3, math.huge
	for i, v in ipairs(M.SPEED_VALUES) do
		local d = math.abs(v - scale)
		if d < best_d then best, best_d = i, d end
	end
	return best
end

--- Tab transition choices: "Theme default", then every kind core.lib.PageTransitions
-- knows (the built-in ones and those extensions registered), as `{ labels, values }`.
function M.transition_choices()
	local labels, values = { "Theme default" }, { "theme" }
	for _, k in ipairs(require("core.lib.PageTransitions").list()) do
		labels[#labels + 1], values[#values + 1] = k.label, k.name
	end
	return labels, values
end

--- The renderer choice for the `hardware_acceleration` setting: "auto" (hardware first,
-- WARP if it cannot start) when on or unset, "warp" when off. LUNAR_RENDERER overrides both.
-- @tparam any value the setting
-- @treturn string
function M.renderer_for(value) return value == false and "warp" or "auto" end

--- The renderer the environment forces (`LUNAR_RENDERER`), or nil. The host then ignores
-- the preference, so the setting can't change anything. Any non-empty value counts, as
-- it does in the host (lunarimgui.cpp checks only that the variable is non-empty).
-- `getenv` is for specs.
M.getenv = os.getenv
function M.renderer_override()
	local v = M.getenv("LUNAR_RENDERER")
	if v and v ~= "" then return v end
	return nil
end

--- Can the host choose its renderer? The D3D11 host can; the SDL host has one renderer.
function M.renderer_supported()
	local ok, api = pcall(require, "lunarimgui")
	return ok and type(api) == "table" and api.renderer_preference ~= nil
end

local function renderer_preference(...)
	local ok, api = pcall(require, "lunarimgui")
	if not (ok and type(api) == "table" and api.renderer_preference) then return nil end
	local called, preference, pending = pcall(api.renderer_preference, ...)
	if called then return preference, pending end
end

--- Request a renderer preference. A live reset, when needed, finishes at the next frame.
-- @treturn boolean whether the host accepted the request
-- @treturn boolean whether the reset is pending
function M.apply_renderer(value, apply)
	local want = M.renderer_for(value)
	local preference, pending = renderer_preference(want, apply == true)
	return preference == want, pending == true
end

--- Build the section and register it with the host.
-- @tparam table opts
-- @tparam table opts.iup the IUP binding
-- @tparam table opts.settings the `SettingsManager`
-- @tparam table opts.host the `HostAPI` (for `addSettings`)
-- @tparam table opts.theme_manager the `ThemeManager` (for its dropdown)
-- @tparam table opts.motion the `MotionDirector`
-- @tparam[opt] table opts.system_theme the `core.lib.SystemTheme` ("Match system theme")
-- @tparam[opt] string opts.org_name shown on locked settings ("Managed by ...")
function M.register(opts)
	local iup, settings, motion = opts.iup, opts.settings, opts.motion
	local Glass = require("core.ui.Glass")
	Glass.setEnabled(rawget(iup, "_IMGUI") and settings:get("glass_effects") ~= false)
	local imgui = rawget(iup, "_IMGUI") and true or false
	-- only where the host can choose: elsewhere the row would show a choice it never applies
	local renderer = imgui and M.renderer_supported()
	if renderer then M.apply_renderer(settings:get("hardware_acceleration"), false) end

	local function manage(widget, key)
		if settings:isLocked(key) then
			iup.SetAttribute(widget, "ACTIVE", "NO")
			iup.SetAttribute(widget, "TIP", "Managed by " .. (opts.org_name or "your organization"))
		end
		return widget
	end

	local function set_and_save(key, value)
		if not settings:set(key, value) then return false end
		settings:save()
		return true
	end

	-- Owner-drawn (core.ui.FlatDropdown), like the Theme selector above it: a
	-- native dropdown follows the OS theme instead of Lunar's.
	local speed_dd = FlatDropdown.new(iup, {
		items = M.SPEEDS,
		value = M.speed_index(settings:get("motion_scale")),
		width = 180,   -- the same as the Theme selector above it, so the column lines up
		font = "Segoe UI, 11",
		name = "appearance_motion_speed",
		on_change = function(index)
			local scale = M.SPEED_VALUES[index]
			if scale and set_and_save("motion_scale", scale) then
				motion:configure({ scale = scale })
			end
		end,
	})
	local speed = speed_dd.widget
	manage(speed, "motion_scale")

	-- The tab transition: the theme's, or one the user picks (core.lib.PageTransitions).
	-- Listed when the section is built; an extension loaded later adds its kind to the
	-- theme's choice and to `motion_tab_transition` set by hand.
	local t_labels, t_values = M.transition_choices()
	local t_index = 1
	for i, v in ipairs(t_values) do if v == (settings:get("motion_tab_transition") or "theme") then t_index = i end end
	local transition_dd = FlatDropdown.new(iup, {
		items = t_labels,
		value = t_index,
		width = 180,
		font = "Segoe UI, 11",
		name = "appearance_tab_transition",
		on_change = function(index)
			local kind = t_values[index]
			if kind and set_and_save("motion_tab_transition", kind) then
				motion:configure({ page_transition = kind })
			end
		end,
	})
	manage(transition_dd.widget, "motion_tab_transition")

	local entries = {
		{
			label = "Theme",
			description = "Choose a palette for all tools.",
			widget = manage(opts.theme_manager:buildDropdown(), "theme"),
		},
	}
	local glass = iup.flattoggle({ TITLE = "", THEMEROLE = "flattoggle", VALUE = settings:get("glass_effects") ~= false and "ON" or "OFF" })
	function glass:valuechanged_cb()
		local on = iup.GetAttribute(glass, "VALUE") == "ON"
		if set_and_save("glass_effects", on) then
			Glass.setEnabled(rawget(iup, "_IMGUI") and on)
			local root = iup.GetDialog and iup.GetDialog(glass)
			if root then iup.Update(root) end
		end
		return iup.DEFAULT
	end
	local function lunar_glass()
		local active = opts.theme_manager:activeTheme()
		return active and active.palette and (active:palette() or {}).glass == true
	end
	local glass_entry = { label = "Glass effects", description = "Frosted chrome and floating surfaces in Lunar themes.",
		widget = manage(glass, "glass_effects"), visible = lunar_glass }
	entries[#entries + 1] = glass_entry
	local themes = opts.theme_manager
	local function is_dark()
		local theme = themes:activeTheme()
		return theme ~= nil and theme:isDark()
	end
	local system_theme = opts.system_theme
	local function mode_index()
		return system_theme and system_theme:enabled() and 1 or (is_dark() and 3 or 2)
	end
	local mode_dd
	mode_dd = FlatDropdown.new(iup, {
		items = { "System", "Light", "Dark" }, value = mode_index(), width = 180,
		name = "appearance_mode",
		on_change = function(index)
			if settings:isLocked("theme") or settings:isLocked("theme_follow_system") then
				mode_dd:setValue(mode_index()); return
			end
			if system_theme then
				if not system_theme:setEnabled(index == 1) then mode_dd:setValue(mode_index()); return end
			elseif index == 1 then mode_dd:setValue(mode_index()); return end
			if index ~= 1 and (index == 3) ~= is_dark() then themes:toggleMode() end
			mode_dd:setValue(mode_index())
		end,
	})
	manage(mode_dd.widget, "theme")
	manage(mode_dd.widget, "theme_follow_system")
	entries[#entries + 1] = { label = "Mode", description = "Follow the system or choose light or dark.", widget = mode_dd.widget }

	local function motion_index()
		if settings:get("motion_enabled") == false then return 2 end
		return settings:get("motion_respect_system") ~= false and 1 or 3
	end
	local motion_dd
	motion_dd = FlatDropdown.new(iup, {
		items = { "System", "Reduced", "Full" }, value = motion_index(), width = 180,
		name = "appearance_motion",
		on_change = function(index)
			if settings:isLocked("motion_enabled") or settings:isLocked("motion_respect_system") then
				motion_dd:setValue(motion_index()); return
			end
			-- Keep the legacy keys authoritative for existing installations and policies.
			settings:set("motion_enabled", index ~= 2)
			settings:set("motion_respect_system", index == 1)
			settings:save()
			motion:configure({ enabled = index ~= 2, respect_system = index == 1 })
		end,
	})
	manage(motion_dd.widget, "motion_enabled")
	manage(motion_dd.widget, "motion_respect_system")
	entries[#entries + 1] = { label = "Motion", description = "Follow the system or choose reduced or full motion.", widget = motion_dd.widget }
	local advanced = {
		{ label = "Motion speed", description = "Scale animation duration.", widget = speed },
		{ label = "Tab transition", description = "Choose how pages change.", widget = transition_dd.widget },
	}
	if renderer then
		-- On: the graphics card (live Liquid Glass), the software renderer if it cannot
		-- start. Off: the software renderer (WARP), with the baked glass. Applies at once.
		local hw = iup.flattoggle({ TITLE = "", THEMEROLE = "flattoggle",
			VALUE = settings:get("hardware_acceleration") ~= false and "ON" or "OFF" })
		local waiting
		local function restore_toggle()
			iup.SetAttribute(hw, "VALUE", settings:get("hardware_acceleration") ~= false and "ON" or "OFF")
		end
		function hw:valuechanged_cb()
			if waiting then return iup.DEFAULT end
			local on = iup.GetAttribute(hw, "VALUE") == "ON"
			if settings:isLocked("hardware_acceleration") or M.renderer_override() then
				restore_toggle()
				return iup.DEFAULT
			end
			local accepted, pending = M.apply_renderer(on, true)
			if accepted and pending then
				iup.SetAttribute(hw, "ACTIVE", "NO")
				waiting = iup.timer({ TIME = "25" })
				function waiting:action_cb()
					local preference, still_pending = renderer_preference()
					if still_pending then return iup.DEFAULT end
					iup.Destroy(self)
					waiting = nil
					iup.SetAttribute(hw, "ACTIVE", "YES")
					if preference == M.renderer_for(on) then set_and_save("hardware_acceleration", on)
					else restore_toggle() end
					return iup.DEFAULT
				end
				waiting.RUN = "YES"
			elseif accepted then
				set_and_save("hardware_acceleration", on)
			else
				restore_toggle()
			end
			return iup.DEFAULT
		end
		local forced = M.renderer_override()
		if forced then
			iup.SetAttribute(hw, "ACTIVE", "NO")
			iup.SetAttribute(hw, "TIP", "Set by LUNAR_RENDERER=" .. forced .. " in the environment")
		end
		advanced[#advanced + 1] = { label = "Hardware acceleration",
			description = forced and ("The environment sets the renderer (LUNAR_RENDERER=" .. forced .. "); "
				.. "unset it to choose here.")
				or "Draw with the graphics card. Off uses the software renderer and simpler glass.",
			widget = manage(hw, "hardware_acceleration") }
	end
	entries[#entries + 1] = { label = "Advanced", children = advanced }

	local section = opts.host:addSettings("Appearance", { entries = entries, icon = "color-palette" })
	local function sync_glass_row()
		for _, row in ipairs(section and section.rows or {}) do
			if row.entry == glass_entry then require("core.ui.Kit").show(iup, row.box, lunar_glass()) end
		end
	end
	sync_glass_row()
	themes:onApply(function() mode_dd:setValue(mode_index()); sync_glass_row() end)
end

return M
