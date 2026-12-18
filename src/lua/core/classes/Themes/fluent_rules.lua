-- fluent_rules.lua
-- Shared, token-driven rules() builder for the Microsoft Fluent 2 -styled themes
-- (currently One Dark Pro). Like carbon_rules, this is a plain module -- NOT a Theme
-- subclass -- so ThemeManager's auto-discovery skips it.
--
-- Fluent 2's structural language differs from Carbon in a few deliberate ways that are
-- encoded here:
--   * Buttons follow Fluent's default/primary split: generic action buttons are
--     "Secondary/Default" (neutral surface fill + subtle border, lighter surface on
--     hover), while the primary log-parser button is a solid accent "Primary" button
--     (accent fill, text-on-accent, deeper accent on hover).
--   * Selection uses an accent-tinted layer with accent text (Fluent list selection).
--   * Neutral, low-contrast borders with a stronger border token for emphasis.
--
-- GRADIENTS: gradients are now rendered NATIVELY by the forked IUP flat controls
-- (iup_draw.c honors GRADIENTCOLOR/GRADIENTDIRECTION/CORNERRADIUS). A rule opts a
-- control into a gradient fill by carrying `gradcolor` (the second, "to" color; the
-- rule's `bg` is the first, "from" color) and optionally `graddir`
-- ("VERTICAL"|"HORIZONTAL", default VERTICAL). ThemeManager:_attrsFromRule turns these
-- into the native GRADIENTCOLOR/GRADIENTDIRECTION attributes. When the palette does not
-- opt into gradients (gradEnabled ~= true) the gradcolor fields collapse to nil and the
-- controls render as solid fills -- so the SAME rules table drives both the Fluent/One
-- Dark Pro gradient look and the flat Carbon-style themes. This replaces the retired
-- canvas-based Gradient* widgets entirely.
--
-- Expected palette tokens (all "R G B" strings unless noted):
--   bg, surface, surface2, text, textMuted, accent, accentHover, accentText,
--   border, borderStrong, error/success/warning/info, warningText, font,
--   gradEnabled (bool), gradTop, gradBottom, radius (number).

local M = {}

function M.rgb(hex)
    hex = hex:gsub("#", "")
    return string.format("%d %d %d",
        tonumber(hex:sub(1, 2), 16),
        tonumber(hex:sub(3, 4), 16),
        tonumber(hex:sub(5, 6), 16))
end

-- Lighten (f > 0, toward white) or darken (f < 0) an "R G B" string by fraction f.
-- Mirrors the retired core.ui.Gradient.shade so the native button gradients keep the
-- same subtle tone the canvas buttons used.
local function shade(rgbstr, f)
    local rr, gg, bb = tostring(rgbstr):match("(%d+)%s+(%d+)%s+(%d+)")
    if not rr then return rgbstr end
    local function adj(v)
        v = tonumber(v)
        if f >= 0 then v = v + (255 - v) * f else v = v * (1 + f) end
        v = math.floor(v + 0.5)
        if v < 0 then v = 0 elseif v > 255 then v = 255 end
        return v
    end
    return string.format("%d %d %d", adj(rr), adj(gg), adj(bb))
end
M.shade = shade

local function lin(v) v = v / 255; return v <= 0.04045 and v / 12.92 or ((v + 0.055) / 1.055) ^ 2.4 end
local function lum(c)
    local r, g, b = tostring(c):match("(%d+)%s+(%d+)%s+(%d+)")
    return 0.2126 * lin(tonumber(r)) + 0.7152 * lin(tonumber(g)) + 0.0722 * lin(tonumber(b))
end

--- A disabled control's label: `fg` (the muted text) moved toward the control's fill `bg`
-- as far as it can go while it keeps `want` (default 5):1 there, so it reads as
-- disabled (quieter than muted text, beside a faded icon and a flat fill) and stays
-- legible (5, not 4.5: a small label's anti-aliased strokes measure ~0.2 under its colour).
-- The flat controls draw it as given (TEXTINACTIVECOLOR), not faded again.
function M.disabledText(fg, bg, want)
    want = want or 5
    local fr, fgg, fb = tostring(fg):match("(%d+)%s+(%d+)%s+(%d+)")
    local br, bgg, bb = tostring(bg):match("(%d+)%s+(%d+)%s+(%d+)")
    if not (fr and br) then return fg end
    local lb = lum(bg)
    local function ratio(c)
        local x = lum(c)
        if x < lb then return (lb + 0.05) / (x + 0.05) end
        return (x + 0.05) / (lb + 0.05)
    end
    local best = fg
    if ratio(fg) < want then
        -- the muted text itself is too faint there: away from the fill until it reads
        local to = lb < 0.18 and 255 or 0
        for i = 1, 100 do
            local t = i / 100
            local function ch(a) return math.floor(tonumber(a) * (1 - t) + to * t + 0.5) end
            best = string.format("%d %d %d", ch(fr), ch(fgg), ch(fb))
            if ratio(best) >= want then break end
        end
        return best
    end
    for i = 1, 50 do
        local t = i / 100
        local function ch(a, b) return math.floor(tonumber(a) * (1 - t) + tonumber(b) * t + 0.5) end
        local c = string.format("%d %d %d", ch(fr, br), ch(fgg, bgg), ch(fb, bb))
        if ratio(c) < want then break end
        best = c
    end
    return best
end

-- Re-size a theme's IUP font string, keeping its family. See the equivalent in
-- carbon_rules.lua for why headings derive from the palette font rather than
-- naming a second typeface.
local function sized(font, points, bold)
    local family = tostring(font or "Segoe UI"):match("^%s*([^,]+)") or "Segoe UI"
    return string.format("%s, %s%d", family, bold and "Bold " or "", points)
end

--- Add the roles of the command bar, the palette and the snap preview to a rule table
-- that does not define its own. Shared so a theme built on Carbon or Fluent tokens
-- gets them without restating them.
-- @tparam table rules the rule table to extend
-- @tparam table p the palette
--- Roles for controls that sit straight on a page instead of in a well, and a dropdown
-- quiet enough to sit beside a primary action.
function M.addPlainRoles(rules, page)
    local function derive(name, from, changes)
        local rule = {}
        for key, value in pairs(rules[from]) do rule[key] = value end
        for key, value in pairs(changes) do rule[key] = value end
        rules[name] = rule
    end
    local reading = (rules.flatgrid.font or ""):gsub("%d+%s*$", "11")
    -- The bar takes the page colour at rest and shows under the pointer.
    derive("flatgrid_plain", "flatgrid", { bg = page, font = reading, scrollinset = 6, scrollfg = page })
    derive("flatrows_plain", "flatrows", { bg = page, scrollbg = page, border = page, font = reading,
        radius = rules.flatrows.radius and 0 or nil })
    -- Reading text a step above the host's body size, for pages meant to be looked at.
    rules.reading = { fg = rules.flatgrid.fg, font = reading, padding = "0x0" }
    rules.reading_muted = { fg = rules.flatgrid.secondary, font = reading, padding = "0x0" }
    derive("flatseek_plain", "flatseek", { bg = page })
    local quiet = rules.actionbutton.bg
    derive("dropbutton_quiet", "dropbutton", { bg = quiet, border = rules.actionbutton.border or quiet })
end

--- The workspace sheet and its corner bands (core.ui.WorkspaceFrame). Outside glass
-- themes they are exactly the class rules they would otherwise fall back to.
function M.addWorkspaceRoles(rules)
    local function copy(from)
        local rule = {}
        for key, value in pairs(rules[from] or {}) do rule[key] = value end
        return rule
    end
    rules.workspace_sheet = rules.workspace_sheet or copy("vbox")
    rules.workspace_band = rules.workspace_band or copy("canvas")
end

function M.addShellRoles(rules, p)
    M.addWorkspaceRoles(rules)
    local floor = p.layer02 or p.surface2 or p.surface or p.bg
    local well = p.layer01 or p.surface or p.bg
    local border = p.borderSubtle01 or p.border
    local strong = p.borderStrong01 or p.borderStrong or border
    local hover = p.layerHover01 or p.surface2 or floor
    local selected = p.layerSelected01 or p.surface2 or floor
    local font = p.font
    local defaults = {
        text_focus = { bg = well, fg = p.text, font = font, border = p.accent },
        settingscard = { bg = floor, border = border },
        transport_capsule = { bg = floor, border = border },
        settings_name = { fg = p.text, font = font },
        settings_nav = { bg = floor, fg = p.textMuted, font = font, border = floor, borderwidth = 0, hover = hover },
        settings_nav_on = { bg = selected, fg = p.text, font = font, border = selected, borderwidth = 0 },
        settings_description = { fg = p.textMuted, font = font },
        empty_title = { fg = p.text, font = font },
        empty_hint = { fg = p.textMuted, font = font },
        statusbar_button = {
            bg = floor, fg = p.textMuted, border = floor, borderwidth = 0,
            hover = hover, pressed = selected,
        },
        settings_crumb = { fg = p.text, font = font, padding = "0x0" },
        settings_nav_group = { fg = p.textMuted, font = font, padding = "12x8" },
        codeview_corner = { bg = floor, fg = p.textMuted, border = floor, borderwidth = 0 },
        palette_rows = { bg = floor, fg = p.text, secondary = p.textMuted, font = font,
            border = floor, borderwidth = 0, scrollbg = floor,
            selbg = selected, seltext = p.text, selalpha = "0" },
        palette_text = { bg = floor, fg = p.text, font = font },
        palette_prompt = { bg = floor, fg = p.textMuted, font = font },
        well = { bg = well, fg = p.text, font = font, border = border },
        danger_solid = {
            bg = p.error, fg = p.accentText or p.text, font = font, border = p.error,
            borderwidth = 1, showborder = true, padding = "12x5",
            hover = p.error, hovertext = p.accentText or p.text,
        },
        text_cue = { bg = well, fg = p.textMuted, font = font },
        palette_hint = { bg = floor, fg = p.textMuted, font = font },
        palette_frame = { bg = floor, fg = p.text, font = font, border = strong },
        palette_list = {
            bg = floor, fg = p.text, font = font, border = floor, borderwidth = 0,
            scrollbg = floor, scrollfg = strong,
            selbg = selected, seltext = p.text, selalpha = "255",
        },
        snap_preview = { bg = p.accent, fg = p.accent, border = p.accent },
    }
    for role, rule in pairs(defaults) do
        if not rules[role] then rules[role] = rule end
    end
end

function M.build(p)
    local accentHover = p.accentHover or p.accent
    -- Native gradient endpoints. `gradOn` is set only by gradient themes (One Dark Pro).
    -- Default/secondary buttons get a subtle vertical darkening toward their lower edge
    -- (top = surface, bottom = slightly darker) so they read as softly raised without
    -- losing the neutral surface identity; the Primary button gets the full signature
    -- blue -> purple accent sweep (top = gradTop, bottom = gradBottom).
    local gradOn      = (p.gradEnabled == true) and p.gradTop and p.gradBottom
    local defGrad     = gradOn and shade(p.surface, -0.10) or nil     -- secondary/default bottom
    local priTop      = gradOn and p.gradTop or p.accent              -- primary top / bg
    local priGrad     = gradOn and p.gradBottom or nil               -- primary bottom
    local priBorder   = gradOn and p.gradBottom or p.accent
    -- Native IUP flat scrollbars can only render SOLID colors (no per-pixel gradient),
    -- but they DO expose separate normal/hover/pressed thumb colors. When the theme opts
    -- into gradients, drive those three states from the gradient endpoints so the thumb
    -- reads as part of the same blue->purple family (normal = gradient start, hover =
    -- gradient end, pressed = deeper accent) instead of a single flat accent swatch.
    local sfg = (p.gradEnabled and p.gradTop) or p.accent
    local shi = (p.gradEnabled and p.gradBottom) or p.accent
    local spr = (p.gradEnabled and (p.accentHover or p.gradBottom)) or accentHover
    local rules = {
        -- Shell header: the band naming the product, brand semibold beside the
        -- product name (see carbon_rules for the reasoning).
        shellheader   = { bg = p.bg, fg = p.text, border = p.border, borderwidth = 1 },
        shellbrand    = { bg = p.bg, fg = p.text, font = sized(p.font, 11, true), padding = "0x0" },
        shellproduct  = { bg = p.bg, fg = p.text, font = sized(p.font, 11), padding = "0x0" },
        shellmeta     = { bg = p.bg, fg = p.textMuted, font = sized(p.font, 9), padding = "0x0" },

        -- Notifications (core.ui.Toast): a raised surface with a bar in the kind's
        -- status colour. The toast sets its own fonts.
        toast_bg_info     = { bg = p.surface, fg = p.text },
        toast_bg_success  = { bg = p.surface, fg = p.text },
        toast_bg_warning  = { bg = p.surface, fg = p.text },
        toast_bg_error    = { bg = p.surface, fg = p.text },
        toast_bar_info    = { bg = p.info },
        toast_bar_success = { bg = p.success },
        toast_bar_warning = { bg = p.warning },
        toast_bar_error   = { bg = p.error },
        toast_title       = { bg = p.surface, fg = p.text },
        toast_body        = { bg = p.surface, fg = p.textMuted },
        toast_close       = { bg = p.surface, fg = p.textMuted, border = p.surface, borderwidth = 0,
            hover = p.surface2, hovertext = p.text },

        dialog        = { bg = p.bg,      fg = p.text, font = p.font, border = p.border },
        canvas        = { bg = p.bg,      fg = p.text, border = p.border },
        vbox          = { bg = p.bg,      fg = p.text, font = p.font },
        hbox          = { bg = p.bg,      fg = p.text, font = p.font },
        zbox          = { bg = p.bg,      fg = p.text, font = p.font },
        cbox          = { bg = p.bg,      fg = p.text, font = p.font },
        gridbox       = { bg = p.bg,      fg = p.text, font = p.font },
        split         = { bg = p.bg,      fg = p.text, border = p.border, sash = p.accent or p.border },
        frame         = { bg = p.bg,      fg = p.text, font = p.font, border = p.border },
        flatframe     = { bg = p.bg,      fg = p.text, font = p.font, border = p.border, radius = p.radius },
        flatseparator = { bg = p.bg, border = p.border },
        tabs          = { bg = p.bg,      fg = p.text, font = p.font, border = p.border },
        -- hover/selbg drive the tab strip's trailing "extra" buttons (the host's
        -- "+ new tab group"). Without them IupFlatTabs falls back to its own
        -- IUP_FLAT_HIGHCOLOR/PRESSCOLOR, which are blue regardless of theme.
        flattabs      = {
            bg = p.surface, fg = p.text, font = p.font,
            border = p.border, borderwidth = 1,
            hover = p.surface2, selbg = p.borderStrong or p.border,
        },
        scrollbox     = { bg = p.surface, fg = p.text, border = p.border },
        flatscrollbox = { bg = p.surface, fg = p.text, border = p.border, borderwidth = 1,
            scrollbg = p.surface, scrollfg = sfg, scrollhi = shi, scrollpress = spr },
        -- Invisible scroll host that HostAPI:addTab wraps every tab in, so content
        -- taller than the window scrolls instead of being clipped off the bottom.
        -- It must disappear visually: dialog background, no border.
        tabscroll     = { bg = p.bg, fg = p.text, border = p.bg, borderwidth = 0,
            scrollbg = p.bg, scrollfg = sfg, scrollhi = shi, scrollpress = spr },
        label         = { fg = p.text,    font = p.font },
        -- Type scale (see carbon_rules.lua).
        pagetitle           = { fg = p.text,      font = sized(p.font, 16, true) },
        pagesubtitle        = { fg = p.textMuted, font = sized(p.font, 10) },
        sectiontitle        = { fg = p.text,      font = sized(p.font, 11, true) },
        hint                = { fg = p.textMuted, font = sized(p.font, 9) },

        -- Semantic text roles (see carbon_rules.lua).
        error_label   = { fg = p.error,   font = p.font },
        success_label = { fg = p.success, font = p.font },
        warning_label = { fg = p.warning, font = p.font },
        info_label    = { fg = p.info,    font = p.font },
        mono          = { fg = p.text,      font = "Consolas, 10" },
        mono_hint     = { fg = p.textMuted, font = "Consolas, 9" },

        -- Bottom status bar (see carbon_rules.lua).
        statusbar      = { bg = p.bg, fg = p.textMuted, border = p.border },
        statusbar_text = { bg = p.bg, fg = p.textMuted, font = sized(p.font, 9) },

        -- Hyperlink button: accent text, no fill or border (see carbon_rules).
        link_btn = {
            bg = p.surface, fg = p.accent, font = p.font,
            border = p.surface, borderwidth = 0, padding = "2x1",
            hover = p.surface, hovertext = p.accentHover or p.accent,
            pressed = p.surface, pressedtext = p.textMuted,
        },

        -- Icon button: square quiet target for glyph-only actions.
        icon_btn = {
            bg = p.surface, fg = p.textMuted, font = p.font,
            border = p.surface, borderwidth = 0, padding = "4x4", radius = p.radius,
            hover = p.surface2, hovertext = p.text,
            pressed = shade(p.surface2, -0.08), pressedtext = p.text,
        },

        -- Fluent's "subtle" button: transparent at rest, surface fill on hover.
        ghost_btn = {
            bg = p.surface, fg = p.textMuted, font = p.font,
            border = p.surface, borderwidth = 0, padding = "8x3", radius = p.radius,
            hover = p.surface2, hovertext = p.text,
            pressed = shade(p.surface2, -0.08), pressedtext = p.text,
        },
        settingslabel       = { fg = p.text,      font = p.font },
        settingslabel_muted = { fg = p.textMuted, font = p.font },
        -- the frame takes the theme's line colour, not IUP's default grey (FRAMECOLOR)
        settingspanel = { bg = p.surface, border = p.border },
        -- Collapsible section header in the Settings tab: a borderless full-width
        -- button that reads as a heading until hovered.
        settingsheader = {
            bg = p.surface, fg = p.text, font = p.font,
            border = p.surface, borderwidth = 0,
            hover = p.surface2, hovertext = p.text,
        },
        -- The label of a settings row that has a description to reveal.
        settingsrow = {
            bg = p.surface, fg = p.text, font = p.font,
            border = p.surface, borderwidth = 0,
            hover = p.surface2, hovertext = p.accent,
        },
        separator     = { bg = p.bg, border = p.border },
        button        = { fg = p.text, font = p.font },
        flatbutton    = { bg = p.surface, gradcolor = defGrad, radius = p.radius, fg = p.text, font = p.font },
        -- Fluent "Default/Secondary" button: neutral surface fill, subtle border,
        -- lighter surface on hover (no color inversion). Native gradient: subtle
        -- vertical darkening toward the lower edge under gradient themes.
        actionbutton  = {
            bg = p.surface, gradcolor = defGrad, radius = p.radius, fg = p.text, font = p.font,
            padding = "12x5", border = p.borderStrong, borderwidth = 1, showborder = true,
            hover = p.surface2, hovertext = p.text,
        },
        -- Fluent "Primary" button: signature accent gradient sweep (blue -> purple),
        -- text-on-accent, deeper accent on hover.
        primary_btn = {
            bg = priTop, gradcolor = priGrad, radius = p.radius, fg = p.accentText, font = p.font,
            padding = "12x5", border = priBorder, borderwidth = 1, showborder = true,
            hover = accentHover, hovertext = p.accentText,
        },
        warning_btn = {
            bg = p.surface, gradcolor = defGrad, radius = p.radius, fg = p.text, font = p.font,
            padding = "12x5", border = p.borderStrong, borderwidth = 1, showborder = true,
            hover = p.warning, hovertext = p.warningText,
        },
        danger_btn = {
            bg = p.surface, gradcolor = defGrad, radius = p.radius, fg = p.text, font = p.font,
            padding = "12x5", border = p.borderStrong, borderwidth = 1, showborder = true,
            hover = p.error, hovertext = p.accentText,
        },
        info_btn = {
            bg = p.surface, gradcolor = defGrad, radius = p.radius, fg = p.text, font = p.font,
            padding = "12x5", border = p.borderStrong, borderwidth = 1, showborder = true,
            hover = p.info, hovertext = p.accentText,
        },
        dropbutton    = {
            bg = p.surface, gradcolor = defGrad, radius = p.radius, fg = p.text, font = p.font,
            padding = "12x5", border = p.borderStrong, borderwidth = 1, showborder = true,
            hover = p.surface2, hovertext = p.text,
        },
        -- Thin gradient accent strip in the chrome (native flatlabel with a horizontal
        -- sweep). Collapses to a solid bg on non-gradient themes.
        accentstrip   = {
            bg = (gradOn and p.gradTop) or p.bg,
            gradcolor = (gradOn and p.gradBottom) or nil,
            graddir = "HORIZONTAL",
            radius = p.radius,
        },
        dropdown_list = {
            bg = p.surface, fg = p.text, font = p.font,
            border = p.border, borderwidth = 1,
            scrollbg = p.surface, scrollfg = sfg, scrollhi = shi, scrollpress = spr,
            selbg = p.surface2, seltext = p.accent, selalpha = "255",
        },
        list_bordered = {
            bg = p.surface, fg = p.text, font = p.font, border = p.border, borderwidth = 1,
            scrollbg = p.surface, scrollfg = sfg, scrollhi = shi, scrollpress = spr,
            selbg = p.surface, seltext = p.accent, selalpha = "0",
        },
        list_plain    = {
            bg = p.surface, fg = p.text, font = p.font, border = p.surface, borderwidth = 0,
            scrollbg = p.surface, scrollfg = sfg, scrollhi = shi, scrollpress = spr,
            selbg = p.surface, seltext = p.accent, selalpha = "0",
        },
        outputlog     = {
            font = "Consolas, 9",
            bg = p.surface, fg = p.text, border = p.border,
            scrollbg = p.surface, scrollfg = sfg, scrollhi = shi, scrollpress = spr,
        },
        outputlog_scroll = {
            bg = p.surface, fg = p.text, border = p.border, borderwidth = 1,
            scrollbg = p.surface, scrollfg = sfg, scrollhi = shi, scrollpress = spr,
        },
        toggle        = { fg = p.text, font = p.font },
        flattoggle    = { bg = p.surface, fg = p.accent, font = p.font, radius = p.radius },
        flattoggle_noborder = { bg = p.surface, fg = p.accent, font = p.font, border = p.surface, borderwidth = 0, radius = p.radius },
        text          = { bg = p.surface, fg = p.text, font = p.font, border = p.border },
        multiline     = { bg = p.surface, fg = p.text, font = p.font, border = p.border },
        list          = { bg = p.surface, fg = p.text, font = p.font, border = p.border },
        flatlist      = {
            bg = p.surface, fg = p.text, font = p.font,
            border = p.border, borderwidth = 1,
            selbg = p.accent, seltext = p.accentText, selalpha = "255",
        },
        flatrows = { bg = p.surface, fg = p.text, secondary = p.textMuted, font = p.font,
            errorcolor = p.error, warningcolor = p.warning, infocolor = p.info, successcolor = p.success,
            border = p.border, itemradius = 4, itemmarker = p.accent,
            selbg = p.accent, seltext = p.accentText, hover = p.surface2, scrollsize = 8, scrollinset = 2, scrollfg = p.border, scrollhi = p.textMuted, scrollpress = p.accent },
        flatgrid = { bg = p.surface, fg = p.text, secondary = p.textMuted, font = p.font,
            itemradius = 4, itemmarker = p.accent, hover = p.border, placeholder = p.surface2, scrollsize = 8, scrollinset = 2, scrollfg = p.border, scrollhi = p.textMuted, scrollpress = p.accent },
        flatseek = { bg = p.surface, track = p.border, buffer = p.textMuted, played = p.accent, mark = p.textMuted },
        flatsegmented = { bg = p.surface, fg = p.text, font = p.font,
            border = p.border, selbg = p.accent, seltext = p.accentText },
        progressbar   = { bg = p.surface, fg = p.accent, border = p.border },
        gauge         = { bg = p.surface, fg = p.accent, border = p.border },
    }
    -- Roles replace class rules: preserve the entire bordered-list definition.
    rules.list_mono = {}
    for key, value in pairs(rules.list_bordered) do rules.list_mono[key] = value end
    rules.list_mono.font = "Consolas, 9"
    for _, role in ipairs({ "flatbutton", "primary_btn", "actionbutton", "ghost_btn",
                            "danger_btn", "warning_btn", "info_btn", "link_btn", "icon_btn" }) do
        rules[role].inactivebg = p.layer01 or p.surface or p.bg
        rules[role].inactivefg = p.textMuted
        rules[role].inactivetext = M.disabledText(p.textMuted, rules[role].inactivebg)
    end
    M.addShellRoles(rules, p)
    M.addPlainRoles(rules, p.surface or p.bg)
    rules.flattabs_sub = rules.flattabs
    local floor = p.layer02 or p.surface2 or p.surface or p.bg
    -- A disclosure ("Technical details") is a quiet button whose text starts at the
    -- content edge it opens under.
    rules.disclosure_btn = {}
    for key, value in pairs(rules.actionbutton) do rules.disclosure_btn[key] = value end
    return require("core.classes.Themes.shell_rules")(rules, p, {
        well = p.layer01 or p.surface or p.bg,
        hover = p.layerHover01 or p.surface2 or floor,
        selected = p.layerSelected01 or p.surface2 or floor,
        border = p.borderSubtle01 or p.border,
        radius = 4, font = p.font, small_font = p.font,
    })
end

return M
