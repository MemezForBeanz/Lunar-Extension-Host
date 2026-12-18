-- Shared Lunar rules. Glass palettes opt in; legacy palettes keep their mapping.
local fluent = require("core.classes.Themes.fluent_rules")
local shade = fluent.shade

local M = {}

M.rgb = fluent.rgb

-- Carbon's productive type scale, same rationale as carbon_rules.sized: one
-- family, several sizes/weights, never a second typeface.
local function sized(font, points, bold)
    local family = tostring(font or "Segoe UI"):match("^%s*([^,]+)") or "Segoe UI"
    return string.format("%s, %s%d", family, bold and "Bold " or "", points)
end
M.sized = sized

-- WCAG contrast of two `"r g b"` colours.
local function contrast(a, b)
    local function luminance(colour)
        local total, weights = 0, { 0.2126, 0.7152, 0.0722 }
        local i = 0
        for value in tostring(colour):gmatch("%d+") do
            i = i + 1
            local c = tonumber(value) / 255
            total = total + (weights[i] or 0) * (c <= 0.03928 and c / 12.92 or ((c + 0.055) / 1.055) ^ 2.4)
        end
        return total
    end
    local x, y = luminance(a), luminance(b)
    return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05)
end
M.contrast = contrast

--- Build the full widget rule table from a Lunar palette.
-- Covers every role carbon_rules.build emits (so no widget is left unstyled on
-- a theme switch) plus the roles introduced with this language: `ghost_btn`,
-- `statusbar`, `statusbar_text`, `error_label`, `success_label`,
-- `warning_label`, `info_label`, `mono`, `mono_hint`.
-- @tparam table p Palette table; see the module header for the token list.
-- @treturn table Widget class/role -> style mapping.
function M.build(p)
    local hover    = p.layerHover01    or p.surface2
    local selected = p.layerSelected01 or p.surface2
    local elevated = p.layer03 or p.layer02         or p.surface2
    local layer1   = p.layer01         or p.surface
    local border   = p.borderSubtle01  or p.border
    local borderS  = p.borderStrong01  or p.borderStrong or border

    local R  = p.radius or 6        -- interactive controls
    local RF = p.radiusFrame or 8   -- container surfaces
    -- The lit corners: a step past the strong border, so they read as light on
    -- the edge and not as a brighter outline.
    local sheen = p.sheen or shade(borderS, 0.22)
    -- Where content sits: a step recessed from the page, so a list or a field reads by
    -- its fill and the outline can stay faint.
    local well = p.well or p.bg
    local field_bg = p.fieldBg or well
    -- A field has to be findable: 3:1 against the page (WCAG 1.4.11), where a structural
    -- line stays dim.
    local field_edge = p.fieldBorder or borderS
    local chosen = p.accentSoft or selected
    -- The flat scrollbar: a quiet rounded thumb on no track, no arrows. The
    -- accent is for what the user can act on, so it is kept for the pressed
    -- thumb instead of every scrollbar at rest.
    local function scroll(rule)
        rule.scrollsize  = 8
        rule.scrollinset = rule.radius and math.floor(rule.radius / 2) + 1 or 2
        -- a palette may give the thumb more presence than an edge (it must be found at rest)
        rule.scrollfg    = p.scrollThumb or borderS
        rule.scrollhi    = p.textMuted
        rule.scrollpress = p.accent
        return rule
    end

    -- Buttons at VS Code / Obsidian scale, not Carbon's 40px target: a ~15px
    -- body line plus 5px above and below lands on a ~27px control, and 12px
    -- sides keep the label snug instead of floating in a slab. The label is
    -- the body font -- text and control are proportionate again, which is the
    -- real fix for "undersized text on oversized buttons".
    local BTN_FONT = sized(p.font, p.glass and 10 or 11)
    local BTN_PAD  = "12x5"
    local ROW_PAD  = "14x4"   -- one list row height, wherever a list is
    local accent_hover   = p.accentHover   or shade(p.accent, 0.12)
    local accent_pressed = p.accentPressed or shade(p.accent, -0.14)

    -- A semantic button is a standard button at rest; only its text carries the
    -- meaning, and the colour fills in on hover. Coloured outlines at rest made every
    -- toolbar a row of competing signals.
    local function semantic(color, text_on)
        return {
            bg = elevated, fg = color, font = BTN_FONT,
            border = border, borderwidth = 1, showborder = true,
            padding = BTN_PAD, radius = R,
            hover = color, hovertext = text_on,
            pressed = shade(color, -0.15), pressedtext = text_on,
        }
    end

    -- Semibold, where the face has one, rather than a bold synthesised from the body cut.
    -- A theme with its own typeface names the cut to use.
    local HEADING = p.headingFont or "Segoe UI Semibold"
    -- One knob for both states, so the off track is whichever edge colour it stands out on.
    local switch_knob = p.accentText or p.text
    local switch_off = contrast(switch_knob, borderS) >= 3 and borderS or p.textMuted

    local rules = {
        -- Type scale (identical to carbon_rules: heading-04 / heading-03 /
        -- body-compact-01 / label-01).
        pagetitle     = { fg = p.text,      font = sized(HEADING, 18), padding = "0x0" },
        pagesubtitle  = { fg = p.textMuted, font = sized(p.font, 11), padding = "0x0" },
        sectiontitle  = { fg = p.text,      font = sized(HEADING, 15), padding = "0x0" },
        hint          = { fg = p.textMuted, font = sized(p.font, 10), padding = "0x0" },

        -- Semantic text roles: state colored by meaning, never by literal.
        error_label   = { fg = p.error,   font = p.font },
        success_label = { fg = p.success, font = p.font },
        warning_label = { fg = p.warning, font = p.font },
        info_label    = { fg = p.info,    font = p.font },
        mono          = { fg = p.text,      font = "IBM Plex Mono, 10" },
        mono_hint     = { fg = p.textMuted, font = "IBM Plex Mono, 9" },

        -- Shell. The one soft gradient surface: the app's floor shades gently
        -- darker toward the content, Obsidian-style depth without a drawn line.
        shellheader   = { bg = p.bg, fg = p.text, border = border, borderwidth = 1,
                          gradcolor = p.gradShell or shade(p.bg, -0.05) },
        shellbrand    = { bg = p.bg, fg = p.text, font = sized(p.font, 10, true), padding = "0x0" },
        shellproduct  = { bg = p.bg, fg = p.textMuted, font = sized(p.font, 10), padding = "0x0" },
        shellmeta     = { bg = p.bg, fg = p.textMuted, font = sized(p.font, 9), padding = "0x0" },
        -- The 4px band under the header: the signature sweep, violet into
        -- slate, horizontal because the band is only a few pixels tall.
        accentstrip   = { bg = p.gradTop or p.accent, gradcolor = p.gradBottom or p.bg,
                          graddir = "HORIZONTAL" },

        -- The bottom status bar, finally a themed surface instead of a
        -- hardcoded gray: the shell's floor color with muted text.
        statusbar      = { bg = p.bg, fg = p.textMuted, border = border },
        statusbar_text = { bg = p.bg, fg = p.textMuted, font = sized(p.font, 9) },

        -- Toasts: elevated surface, semantic bar on the left edge.
        toast_bg_info     = { bg = elevated, fg = p.text },
        toast_bg_success  = { bg = elevated, fg = p.text },
        toast_bg_warning  = { bg = elevated, fg = p.text },
        toast_bg_error    = { bg = elevated, fg = p.text },
        toast_bar_info    = { bg = p.info },
        toast_bar_success = { bg = p.success },
        toast_bar_warning = { bg = p.warning },
        toast_bar_error   = { bg = p.error },
        toast_title       = { bg = elevated, fg = p.text, font = sized(HEADING, 10) },
        toast_body        = { bg = elevated, fg = p.textMuted, font = sized(p.font, 10) },
        toast_close       = { bg = elevated, fg = p.textMuted, border = elevated, borderwidth = 0,
            hover = hover, hovertext = p.text, pressed = selected },

        -- Containers and structure: dim 1px lines on the app background.
        dialog        = { bg = p.bg,     fg = p.text, font = p.font, border = border },
        canvas        = { bg = p.bg,     fg = p.text, border = border },
        vbox          = { bg = p.bg,     fg = p.text, font = p.font },
        hbox          = { bg = p.bg,     fg = p.text, font = p.font },
        zbox          = { bg = p.bg,     fg = p.text, font = p.font },
        cbox          = { bg = p.bg,     fg = p.text, font = p.font },
        gridbox       = { bg = p.bg,     fg = p.text, font = p.font },
        split         = { bg = p.bg,     fg = p.text, border = border, sash = p.accent, barsize = 17 },
        frame         = { bg = p.bg,     fg = p.text, font = p.font, border = border },
        flatframe     = { bg = layer1,   fg = p.text, font = p.font, border = border, radius = RF,
                          sheen = sheen, titlealign = "ALEFT", titlepad = "12x4" },
        flatseparator = { bg = p.bg, border = border },
        tabs          = { bg = p.bg,     fg = p.text, font = p.font, border = border },
        -- The tab strip: a well one step DARKER than the app floor, so the
        -- selected tab -- filled with the page surface and rounded on top --
        -- reads as a raised card the way Obsidian's active tab does. Keyboard
        -- focus is a rounded ring in the tab's own shape (flattabs), not IUP's
        -- dotted square.
        flattabs      = {
            bg = layer1, fg = p.text, font = p.font,
            tabsbg = p.gradShellWell or shade(p.bg, -0.35), tabsfg = p.textMuted,
            border = border, borderwidth = 1,
            hover = hover, selbg = selected,
            radius = R, focuscolor = p.accent, showlines = false,
            tabspadding = "12x6",
        },
        -- The bar inside a group: the tool level, so it sits on the page itself and only
        -- the chosen label changes, where the app-level bar above it is a dark well.
        flattabs_sub = {
            bg = layer1, fg = p.text, font = p.font, activeline = p.accent,
            tabsbg = layer1, tabsfg = p.textMuted,
            border = border, borderwidth = 1,
            hover = hover, selbg = selected,
            radius = R, focuscolor = p.accent, showlines = false,
            tabspadding = "12x6",
        },
        scrollbox     = { bg = layer1, fg = p.text, border = border },
        flatscrollbox = scroll({ bg = layer1, fg = p.text, border = border, borderwidth = 1, scrollbg = layer1 }),
        -- the fade is the surface a detail card ends on: its gradient's foot on glass
        tabscroll     = scroll({ bg = layer1, fg = p.text, border = layer1, borderwidth = 0, scrollbg = layer1,
            scrollfade = p.glass and (p.glassDark and "27 34 51" or "242 247 254") or layer1 }),
        label         = { fg = p.text, font = p.font },
        settingslabel       = { fg = p.text,      font = p.font },
        settingslabel_muted = { fg = p.textMuted, font = p.font },
        settingspanel = { bg = layer1, border = layer1, borderwidth = 0, radius = 0 },
        settingscard  = { bg = layer1, border = border, radius = RF, sheen = sheen },
        settings_name = { fg = p.text, font = sized(HEADING, 10), padding = "0x0" },
        settings_description = { fg = p.textMuted, font = sized(p.font, 10), padding = "0x0" },
        settings_nav  = {
            bg = layer1, fg = p.textMuted, font = p.font, border = layer1, borderwidth = 0,
            padding = "12x6", radius = R, hover = hover, hovertext = p.text, pressed = selected,
        },
        settings_nav_on = {
            bg = selected, fg = p.text, font = p.font, border = selected, borderwidth = 0,
            padding = "12x6", radius = R, hover = selected, hovertext = p.text, pressed = selected,
        },
        settings_crumb = { fg = p.text, font = sized(HEADING, 12), padding = "0x0" },
        settings_nav_group = { fg = p.textFaint or p.textMuted, font = sized(p.font, 9), padding = "12x8" },
        empty_title   = { fg = p.text, font = sized(HEADING, 11), padding = "0x0" },
        empty_hint    = { fg = p.textMuted, font = sized(p.font, 9), padding = "0x0" },
        settingsheader = {
            bg = layer1, fg = p.text, font = sized(HEADING, 12),
            border = layer1, borderwidth = 0, radius = R,
            hover = hover, hovertext = p.text, pressed = selected,
        },
        settingsrow = {
            bg = layer1, fg = p.text, font = p.font,
            border = layer1, borderwidth = 0, radius = R,
            hover = hover, hovertext = p.accent, pressed = selected,
        },
        separator     = { bg = p.bg, border = border },

        -- Buttons (see the hierarchy in the module header).
        button        = { fg = p.text, font = p.font },
        flatbutton    = { bg = layer1, fg = p.text, font = p.font, radius = R },
        primary_btn   = {
            bg = p.accent, fg = p.accentText, font = BTN_FONT,
            border = p.accent, borderwidth = 1, showborder = true,
            padding = BTN_PAD, radius = R,
            hover = accent_hover,   hovertext = p.accentText,
            pressed = accent_pressed, pressedtext = p.accentText,
        },
        actionbutton  = {
            bg = elevated, fg = p.text, font = BTN_FONT,
            border = border, borderwidth = 1, showborder = true,
            padding = BTN_PAD, radius = R,
            hover = hover, hovertext = p.text,
            pressed = selected, pressedtext = p.text,
        },
        ghost_btn     = {
            bg = layer1, fg = p.textMuted, font = p.font,
            border = layer1, borderwidth = 0,
            padding = "8x3", radius = R,
            hover = hover, hovertext = p.text,
            pressed = selected, pressedtext = p.text,
        },
        -- Hyperlink button (VS Code's link, Obsidian's clickable text): accent
        -- text, never a fill or border; hover brightens, press deepens.
        link_btn      = {
            bg = layer1, fg = p.accent, font = p.font,
            border = layer1, borderwidth = 0, padding = "2x1",
            hover = layer1, hovertext = accent_hover,
            pressed = layer1, pressedtext = accent_pressed,
        },
        -- Icon button: a square, quiet target for glyph-only actions ("...",
        -- close, chevrons) -- invisible at rest, a soft rounded fill on hover.
        icon_btn      = {
            bg = layer1, fg = p.textMuted, font = p.font,
            border = layer1, borderwidth = 0, padding = "4x4", radius = R,
            hover = hover, hovertext = p.text,
            pressed = selected, pressedtext = p.text,
        },
        danger_btn    = semantic(p.error, p.accentText),
        -- The one irreversible action on a page: a solid fill, so it outranks its neighbours.
        danger_solid  = {
            -- a dark palette's error is a pale text colour: as a fill it takes its own red
            bg = p.dangerFill or p.error, fg = p.dangerText or p.accentText, font = BTN_FONT,
            border = p.dangerFill or p.error, borderwidth = 1, showborder = true,
            padding = BTN_PAD, radius = R,
            hover = shade(p.dangerFill or p.error, 0.1), hovertext = p.dangerText or p.accentText,
            pressed = shade(p.dangerFill or p.error, -0.15), pressedtext = p.dangerText or p.accentText,
        },
        warning_btn   = {
            bg = elevated, fg = p.text, font = BTN_FONT,
            border = border, borderwidth = 1, showborder = true,
            padding = BTN_PAD, radius = R,
            hover = hover, hovertext = p.text,
            pressed = selected, pressedtext = p.text,
        },
        info_btn      = {
            bg = elevated, fg = p.text, font = BTN_FONT,
            border = border, borderwidth = 1, showborder = true,
            padding = BTN_PAD, radius = R,
            hover = hover, hovertext = p.text,
            pressed = selected, pressedtext = p.text,
        },
        dropbutton    = {
            bg = field_bg, fg = p.text, font = p.font,
            border = field_edge, borderwidth = 1, showborder = true, radius = R,
            padding = "10x4",
            hover = hover, hovertext = p.text,
            pressed = selected, pressedtext = p.text,
        },
        dropdown_list = {
            bg = elevated, fg = p.text, font = p.font,
            itemmarker = p.accent,
            border = border, borderwidth = 1, radius = R,
            scrollbg = elevated, scrollfg = borderS,
            selbg = chosen, seltext = p.text, selalpha = "0",
        },

        -- Lists and data panes: square by design (rule 2).
        list_bordered = scroll({
            bg = well, fg = p.text, font = p.font, border = border, borderwidth = 1, radius = RF,
            scrollbg = well, sheen = sheen, itemradius = R, padding = ROW_PAD, itemmarker = p.accent,
            selbg = chosen, seltext = p.text, selalpha = "0",
        }),
        list_plain    = scroll({
            bg = layer1, fg = p.text, font = p.font, border = layer1, borderwidth = 0,
            scrollbg = layer1, itemradius = R, padding = ROW_PAD, itemmarker = p.accent,
            selbg = chosen, seltext = p.text, selalpha = "0",
        }),
        outputlog     = {
            font = "IBM Plex Mono, 10",
            bg = layer1, fg = p.text, border = layer1,
            scrollbg = layer1, scrollfg = borderS,
        },
        outputlog_scroll = scroll({
            bg = layer1, fg = p.text, border = layer1, borderwidth = 0,
            scrollbg = layer1,
        }),
        list_bordered_scroll = scroll({
            bg = well, fg = p.text, border = well, borderwidth = 0,
            scrollbg = well,
        }),
        toggle        = { fg = p.text, font = p.font },
        flattoggle    = { bg = layer1, fg = p.text, font = p.font, radius = R,
            checkbg = well, checkfg = p.textMuted, checkhl = p.text, checkon = p.accentBright or p.accent,
            switchon = p.accent, switchoff = switch_off, switchknob = switch_knob },
        flattoggle_noborder = { bg = layer1, fg = p.text, font = p.font,
            border = layer1, borderwidth = 0, radius = R,
            checkbg = well, checkfg = p.textMuted, checkhl = p.text, checkon = p.accentBright or p.accent,
            switchon = p.accent, switchoff = switch_off, switchknob = switch_knob },

        -- Fields: a dim box on the raised surface; the strong border marks the
        -- input edge the way VS Code's inputs read against their panels. The
        -- flatframe wrappers extensions put around text fields take `text` as
        -- their THEMEROLE, so the radius here rounds the wrapper (flatframe
        -- honours it) while the native field inside ignores it.
        text      = { bg = field_bg, fg = p.text, placeholder = p.placeholder or p.textMuted, font = p.font, border = field_edge, radius = R, padding = "4x2" },
        multiline = { bg = field_bg, fg = p.text, font = p.font, border = field_edge, radius = R, focuscolor = p.accent, padding = "0x6" },
        list      = { bg = layer1, fg = p.text, font = p.font, border = borderS, padding = "0x6" },
        flatlist      = scroll({
            bg = well, fg = p.text, font = p.font,
            border = border, borderwidth = 1, radius = RF, sheen = sheen,
            scrollbg = well, itemradius = R, padding = ROW_PAD, itemmarker = p.accent,
            selbg = chosen, seltext = p.text, selalpha = "0",
        }),
        flatrows = scroll({ bg = well, fg = p.text, secondary = p.textMuted, font = p.font, titlefont = sized(HEADING, 10),
            errorcolor = p.error, warningcolor = p.warning, infocolor = p.info, successcolor = p.success,
            border = border, radius = RF, itemradius = R, itemmarker = p.accent,
            selbg = chosen, seltext = p.text, hover = hover, scrollbg = well }),
        flatgrid = scroll({ bg = well, fg = p.text, secondary = p.textMuted, font = p.font,
            itemradius = R, itemmarker = p.accentBright or p.accent, hover = borderS, placeholder = layer1 }),
        flatseek = { bg = well, track = borderS, buffer = p.textMuted, played = p.accentBright or p.accent, mark = p.textMuted },
        flatsegmented = { bg = layer1, fg = p.textMuted, font = p.font,
            border = border, radius = R, selbg = chosen, seltext = p.text },
        -- A field edge in focus. core.ui.FlatField swaps its frame to this role.
        -- A container for content: a recessed fill with the same edge everywhere.
        well = { bg = layer1, fg = p.text, font = p.font, border = border, radius = RF, sheen = sheen },
        text_cue = { bg = field_bg, fg = p.textMuted, font = p.font },
        text_focus = { bg = field_bg, fg = p.text, font = p.font, border = p.accent, radius = R },
        -- The bottom bar's command bar: reads as a recessed field, not a button.
        statusbar_button = {
            bg = p.bg, fg = p.textMuted, border = p.bg, borderwidth = 0, radius = R,
            hover = hover, pressed = selected,
        },
        palette_text = { bg = elevated, fg = p.text, font = sized(p.font, 11) },
        palette_prompt = { bg = elevated, fg = p.textMuted, font = sized(p.font, 11), padding = "0x0" },
        palette_hint = { bg = elevated, fg = p.textMuted, font = sized(p.font, 9) },
        snap_preview = { bg = p.accent, fg = p.accent, border = p.accent },
        palette_frame = { bg = elevated, fg = p.text, font = p.font, border = borderS,
                          radius = RF, sheen = sheen },
        palette_list = scroll({
            bg = elevated, fg = p.text, font = p.font, border = elevated, borderwidth = 0,
            radius = R, scrollbg = elevated, itemradius = R, itemmarker = p.accent,
            selbg = chosen, seltext = p.text, selalpha = "0",
        }),
        codeview_corner = { bg = layer1, fg = p.textMuted, border = layer1, borderwidth = 0 },
        palette_rows = scroll({ bg = elevated, fg = p.text, secondary = p.textMuted, font = p.font,
            border = elevated, borderwidth = 0, radius = R, scrollbg = elevated, itemradius = R,
            itemmarker = p.accent, selbg = chosen, seltext = p.text, selalpha = "0", hover = hover }),
        progressbar   = { bg = layer1, fg = p.accent, border = border },
        -- An idle gauge is invisible: the track matches the page, so only real progress shows.
        gauge         = { bg = layer1, fg = p.accent, border = layer1, notext = true },
    }
    -- Roles replace class rules: preserve the entire bordered-list definition.
    rules.list_mono = {}
    for key, value in pairs(rules.list_bordered) do rules.list_mono[key] = value end
    rules.list_mono.font = "Consolas, 9"
    require("core.classes.Themes.fluent_rules").addPlainRoles(rules, p.surface or p.bg)
    local dis_bg = p.inactiveBg or elevated
    local dis_border = p.inactiveBorder or border
    for _, role in ipairs({ "flatbutton", "primary_btn", "actionbutton", "ghost_btn",
                            "danger_btn", "danger_solid", "warning_btn", "info_btn", "link_btn", "icon_btn" }) do
        rules[role].inactivebg = dis_bg
        rules[role].inactiveborder = dis_border
        rules[role].inactivefg = p.textMuted
        rules[role].inactivetext = require("core.classes.Themes.fluent_rules").disabledText(p.textMuted, dis_bg, p.inactiveWant)
    end
    -- U3 page-template roles: opaque work surfaces, shared by every tool.
    local page_bg = p.layer02 or p.surface or p.bg
    for _, role in ipairs({ "page_surface", "page_header", "page_toolbar", "page_column", "page_inspector", "page_dock" }) do
        rules[role] = { bg = page_bg, fg = p.text, font = p.font, borderwidth = 0, showborder = false, radius = 0 }
    end
    -- End U3 page-template roles.
    rules = require("core.classes.Themes.shell_rules")(rules, p, {
        well = well, hover = hover, selected = selected, border = border, radius = R,
        font = p.font, small_font = sized(p.font, 9),
    })
    -- The bottom dock's player card; glass palettes turn it into the inset transport capsule.
    rules.transport_capsule = {}
    for key, value in pairs(rules.settingscard) do rules.transport_capsule[key] = value end
    -- Fix shared switch semantics: the off track must differ from the primary fill.
    for _, role in ipairs({ "flattoggle", "flattoggle_noborder" }) do
        rules[role].switchoff = p.fieldBorder or switch_off
    end
    if p.glass then
        local surface = p.layer02
        for _, role in ipairs({ "flattabs", "flattabs_sub", "settingspanel", "settingscard", "settingsheader", "settingsrow", "flatlist", "flatrows", "flatgrid", "list_plain", "well" }) do
            rules[role].bg = surface
        end
        rules.settings_nav_group.fg = p.textMuted
        -- The work sheet (core.ui.WorkspaceFrame): matte, 14 px corners, inset from the
        -- chrome by the reveal so the backdrop shows around it on every page. Its corner
        -- bands draw nothing, so the backdrop shows continuously round the rounded corners.
        local sheet_radius = p.radiusSheet or 14
        rules.workspace_sheet = { bg = surface, glass = "card", radius = sheet_radius }
        rules.workspace_band = { bg = surface, glass = "none" }
        rules.page_surface.radius = sheet_radius
        rules.page_surface.glass = "card"
        rules.page_surface.border = border
        rules.page_surface.borderwidth = 1
        rules.pagetitle.font = sized(HEADING, 19)
        -- two steps over the 10 pt body, so a section's heading leads what is under it
        rules.sectiontitle.font = sized(HEADING, 14)
        for _, role in ipairs({ "actionbutton", "warning_btn", "info_btn" }) do
            rules[role].borderwidth, rules[role].showborder = 0, false
        end
        for _, role in ipairs({ "danger_btn", "warning_btn", "info_btn" }) do
            local r = rules[role]
            r.fg = role == "danger_btn" and p.error or (role == "warning_btn" and p.warning or p.info)
            r.hover, r.pressed, r.hovertext, r.pressedtext = hover, selected, r.fg, r.fg
        end
        -- off, the irreversible button is plainly off: a red edge read as "ready" (round 21)
        -- Reject beside Approve: unmistakable crimson-tinted glass fill and rose rim on dark glass
        if p.glassDark then
            local d = rules.danger_btn
            d.bg = "112 24 38 118"
            d.fg = "255 176 185"
            d.border, d.borderwidth, d.showborder = "255 152 163 145", 1, true
            d.hover, d.hovertext = "138 30 48 150", "255 224 228"
            d.pressed, d.pressedtext = "116 24 38 185", "255 224 228"
        else
            rules.danger_btn.border, rules.danger_btn.borderwidth, rules.danger_btn.showborder = p.error, 1, true
        end
        if not p.glassDark then
            local b = rules.actionbutton
            b.bg, b.border, b.borderwidth, b.showborder = "235 240 248", "184 195 210", 1, true
        else
            -- on the cards and the veil a bare fill is barely lighter than what it lies on;
            -- a whisper translucent hairline gives crisp separation without heavy grey boxes
            local b = rules.actionbutton
            b.border, b.borderwidth, b.showborder = "255 255 255 30", 1, true
        end
        rules.link_btn.fg, rules.link_btn.hovertext, rules.link_btn.pressedtext = p.text, p.text, p.text
        for _, role in ipairs({ "flattabs", "flattabs_sub" }) do
            rules[role].tabsbg, rules[role].activeline = surface, p.accent
        end
        rules.flatgrid.hover = hover
        for _, role in ipairs({ "statusbar", "statusbar_text", "titlebar_window", "titlebar_tabs", "tool_rail", "shellheader" }) do
            rules[role].bg, rules[role].glass = p.layer01, "chrome"
            rules[role].gradcolor = nil
        end
        -- The rail is two glass caps (round its entries and "+", round the chevron) with the
        -- bare backdrop and its crescent between them.
        rules.tool_rail.glass, rules.tool_rail.radius = "caps", 14
        rules.dialog.glass = "floor"
        -- The close button too: a solid fill on the frosted toast read as a grey square.
        rules.toast_title.glass, rules.toast_body.glass, rules.toast_close.glass = "content", "content", "content"
        rules.palette_prompt.glass, rules.palette_hint.glass = "content", "content"
        local floating_radius = p.radiusFloating or 16
        rules.contextmenu = { radius = floating_radius }
        rules.dropdown_list.padding, rules.dropdown_list.itemradius = ROW_PAD, R
        for _, role in ipairs({ "dropdown_list", "palette_frame", "toast_bg_info", "toast_bg_success", "toast_bg_warning", "toast_bg_error" }) do
            rules[role].glass, rules[role].radius = "floating", floating_radius
            -- Dense text sits on the opaque well inside the lip; one rim, no frame line.
            if p.glassTextWell then rules[role].bg = p.glassTextWell end
        end
        if p.glassTextWell then
            local well_bg = p.glassTextWell
            for _, role in ipairs({ "palette_text", "palette_prompt", "palette_hint", "palette_list", "palette_rows",
                                    "toast_title", "toast_body", "toast_close" }) do
                rules[role].bg = well_bg
                if rules[role].scrollbg then rules[role].scrollbg = well_bg end
                if rules[role].border == elevated then rules[role].border = well_bg end
            end
            rules.dropdown_list.scrollbg = well_bg
            -- Interactive fills on the wells stay within the contrast the wells allow.
            local wh, ws = p.glassWellHover or hover, p.glassWellSelected or selected
            for _, role in ipairs({ "palette_list", "palette_rows", "dropdown_list" }) do
                local r = rules[role]
                r.selbg = ws
                if r.hover then r.hover = wh end
                if r.pressed then r.pressed = ws end
            end
        end
        -- The see-through lip: wider on the big panels, narrow on a tooltip.
        rules.palette_frame.lip = 10
        -- The GPU glass splits colour a quarter px at the big panels' rims (the palette and
        -- Activity); menus, dropdowns, toasts and tooltips, whose rims lie over text, none.
        rules.palette_frame.chroma = 0.25
        rules.dropdown_list.lip = 8
        for _, kind in ipairs({ "info", "success", "warning", "error" }) do rules["toast_bg_" .. kind].lip = 8 end
        rules.contextmenu.lip = 8
        -- The inset transport: chrome glass, a capsule (half-height corners).
        -- On the GPU it is live glass: the nearest artwork shows through it (core.ui.Glass).
        rules.transport_capsule = { bg = p.layer01, border = p.layer01, borderwidth = 0, radius = 999,
            glass = "chrome", live = true }
        -- The search field is a capsule too.
        rules.commandbar.radius, rules.commandbar_text.radius = 14, 14
        -- One 14 px rounded fill in every state at every width: the field paints no square
        -- of the title strip's colour behind its pill (the strip's glass shows there).
        rules.commandbar.glass = "content"
        -- By day the faint structural line vanishes on the sky: the search field keeps an edge.
        if not p.glassDark then rules.commandbar.border, rules.flatrows.outline = borderS, true end
        -- The button fills the pill: painting its parent's colour as a square showed a dark
        -- rectangle round the capsule, so it leaves the fill to the pill.
        rules.commandbar_text.glass = "content"
        -- Primary action: an opaque gradient, the one inverted-luminance element in its region.
        if p.primaryTop then
            local b = rules.primary_btn
            b.bg, b.gradcolor, b.graddir = p.primaryTop, p.primaryBottom, "VERTICAL"
            b.fg, b.hovertext, b.pressedtext = p.primaryText, p.primaryText, p.primaryText
            b.hover, b.pressed = p.primaryHover, p.primaryPressed
            b.border, b.borderwidth, b.showborder = p.primaryBottom, 0, false
            -- off, it is as pale as the card under it: the same edge as the button beside it
            b.inactiveborderwidth = 1
        end
        rules.statusbar_button.bg = p.layer01
        rules.statusbar_text.fg = p.textMuted
        rules.titlebar_tabs.tabsbg = p.layer01
        rules.titlebar_tabs.selbg = selected
        rules.titlebar_button.bg = p.layer01
        -- Only the enclosing chrome gets rims, not the text and tab rectangles.
        rules.statusbar_text.glass, rules.titlebar_tabs.glass = "chrome_content", "chrome_content"
        rules.titlebar_button.glass, rules.statusbar_button.glass = "chrome_content", "chrome_content"
        for _, role in ipairs({ "primary_btn", "actionbutton", "ghost_btn", "danger_btn", "warning_btn", "info_btn", "icon_btn", "dropbutton", "text" }) do
            rules[role].focuscolor = p.accent
            rules[role].controlheight = 32
            -- an icon-only button is a 32 px square, not its padding's width
            rules[role].iconsquare = true
        end
    end
    if p.glass and p.background then
        -- Over a reactive background (core.ui.Background) the title strip, rail and status bar are
        -- not separate glass pieces: they lie on the frame, the scene under one tint, so
        -- they read as one connected chrome round the sheet. The sheet and the page
        -- surfaces are a veil of glass over the scene (docs/theming.md, "Panels over a
        -- reactive background"): large structural panels let it through; dense content
        -- (lists, tables, grids, editors, forms, the terminal) sits on an opaque well.
        for _, role in ipairs({ "statusbar", "titlebar_window", "shellheader" }) do
            rules[role].glass = "chrome_content"
        end
        rules.tool_rail.glass, rules.tool_rail.radius = "chrome_content", nil
        rules.tool_rail.rail_bg = p.glassDark and "58 74 108 82" or "250 252 255 165"
        rules.tool_rail.rail_border = p.glassDark and "255 255 255 30" or "255 255 255 210"
        -- one veil: the sheet; the page surfaces inside it show it (no second glass pass)
        rules.workspace_sheet.glass = "veil"
        rules.page_surface.glass = "content"
        -- navigation rows rest on the veil (only their states fill)
        for _, role in ipairs({ "settings_nav", "settings_nav_on", "settingsheader", "settingsrow" }) do
            if rules[role] then rules[role].bg, rules[role].border = p.layer02, p.layer02 end
        end
        local opaque = p.glassContentWell or p.layer01
        for _, role in ipairs({ "flatlist", "flatrows", "flatgrid", "list_plain", "well", "settingscard" }) do
            if rules[role] then
                rules[role].bg = opaque
                if rules[role].scrollbg then rules[role].scrollbg = opaque end
            end
        end
        -- Frosted translucent Liquid Glass cards and lists over the reactive space sky:
        -- deep space nebulae and stars softly breathe through while text keeps >10:1 contrast.
        local card = rules.settingscard
        card.bg = p.glassDark and "66 84 122 92" or "255 255 255 218"
        card.gradcolor = p.glassDark and "36 47 72 96" or "242 247 254 234"
        card.border = p.glassDark and "255 255 255 14" or "168 184 206 160"
        card.sheen = p.glassDark and "210 226 255 78" or "255 255 255 185"
        card.radius = 12
        -- Quiet nested containers: tonal elevation carries hierarchy, hairlines stay whisper-subtle.
        rules.well.bg = p.glassDark and "120 146 196 20" or "252 253 255"
        rules.well.border = p.glassDark and "255 255 255 0" or "168 184 206 140"
        rules.well.sheen = nil
        rules.flatframe.border = p.glassDark and "255 255 255 14" or "168 184 206 140"
        rules.flatframe.sheen = nil
        rules.flatlist.border = p.glassDark and "255 255 255 12" or "168 184 206 140"
        rules.flatlist.sheen = nil
        if p.glassDark then
            rules.flatrows.bg = "58 74 108 64"
            rules.flatrows.scrollbg = "58 74 108 0"
            rules.flatrows.border = "255 255 255 0"
            rules.flatrows.outline = true
        else
            rules.flatrows.border = "168 184 206 160"
        end
        -- One glass language for every interactive state (buttons, icon and toolbar
        -- buttons, tabs, the rail, rows, settings navigation): hover and pressed/selected
        -- are the same frosted chip (slate by night, cool pearl by day), mostly opaque so
        -- labels keep 4.5:1 over the brightest star the frame can show, translucent enough
        -- that it takes the colour of what it lies on; the same radius and the same 110 ms
        -- ease. The primary action keeps its own opaque gradient (the one inverted element).
        -- Fills that were the old opaque hover/selected greys (or the wells') become the pair.
        local lift = p.glassStateHover or (p.glassDark and "44 52 64 150" or "196 210 228 100")
        local press = p.glassStateSelected or (p.glassDark and "54 62 76 205" or "182 198 220 150")
        local old_hover = { [tostring(hover)] = true, [tostring(p.glassWellHover)] = true }
        local old_press = { [tostring(selected)] = true, [tostring(p.glassWellSelected)] = true,
            [tostring(p.accentSoft)] = true }
        for role, r in pairs(rules) do
            if role ~= "primary_btn" and type(r) == "table" then
                -- matched on the original value, so a `lift` equal to an old pressed grey
                -- is not then replaced again by `press`
                local was = r.hover and tostring(r.hover)
                if was and old_hover[was] then r.hover = lift
                elseif was and old_press[was] then r.hover = press end
                if r.pressed and (old_press[tostring(r.pressed)] or old_hover[tostring(r.pressed)]) then r.pressed = press end
                if r.selbg and (old_press[tostring(r.selbg)] or old_hover[tostring(r.selbg)]) then r.selbg = press end
                if r.itemradius then r.itemradius = R end
            end
        end
        for _, role in ipairs({ "flattabs", "flattabs_sub", "titlebar_tabs", "tool_rail" }) do
            if rules[role] then rules[role].radius = R end
        end
        -- Finder-style soft translucent active/hover pills on the sidebar
        rules.tool_rail.hover = p.glassDark and "52 64 84 115" or "190 206 226 105"
        rules.tool_rail.selbg = p.glassDark and "64 78 102 160" or "176 196 222 150"
        rules.tool_rail.selrow = rules.tool_rail.selbg
        -- a row under the pointer is fainter than the chosen one, or a list seems to hold two
        rules.flatrows.hover = p.glassRowHover or (p.glassDark and "48 60 80 92" or "196 210 228 60")
        if p.glassDark then
            rules.flatrows.selbg = "66 80 104 165"
        end
        -- Segmented control: frosted translucent track with a luminous active pill.
        if p.glassDark then
            -- controls are glass too: an opaque fill on a lit card reads as a hole in it
            if rules.icon_btn then rules.icon_btn.bg, rules.icon_btn.border = "150 176 224 0", "255 255 255 0" end
            if rules.tabscroll then rules.tabscroll.scrollbg = "58 74 108 0" end
            for _, role in ipairs({ "actionbutton", "disclosure_btn" }) do
                if rules[role] then rules[role].bg, rules[role].border = "150 176 224 30", "255 255 255 24" end
            end
            rules.flatsegmented.bg = "12 16 24 140"
            rules.flatsegmented.border = "255 255 255 26"
            rules.flatsegmented.selbg = "58 70 92 175"
            rules.flatsegmented.selborder = "255 255 255 50"
            rules.flatsegmented.seltext = p.text
        else
            rules.flatsegmented.bg = "224 231 241"
            rules.flatsegmented.border = "194 205 220"
            rules.flatsegmented.selbg = "255 255 255"
            rules.flatsegmented.selborder = "158 171 188"
            rules.flatsegmented.seltext = p.text
        end
    end
    -- A disclosure ("Technical details") is a quiet button whose text starts at the
    -- content edge it opens under.
    rules.disclosure_btn = {}
    for key, value in pairs(rules.actionbutton) do rules.disclosure_btn[key] = value end
    fluent.addWorkspaceRoles(rules)
    return rules
end

return M
