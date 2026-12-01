# Theming

Themes are host-owned. Extensions do not paint their own chrome; they build plain
IUP widgets, optionally tag them with a theme role, and let
`core.classes.ThemeManager` style the tree.

## How it works

- `ThemeManager` discovers the themes under `core.classes.Themes` and applies the
  active one to the whole dialog.
- Widgets are walked, their original attributes saved, and theme rules applied by
  class and by `THEMEROLE`. Saving the originals is what makes switching themes
  at runtime reversible.
- On platforms where native theming is available, the manager creates and reuses
  native theme handles rather than setting attributes per widget.

## Roles

Tag a widget so it is themed like the host's own controls:

```lua
local text = iup.text{ BORDER = "NO", VALUE = "" }
local boxed = iup.flatframe{ text, TITLE = "", MARGIN = "2x2", THEMEROLE = "text" }
```

The pattern above (a borderless native control inside a themed `flatframe`) is
how the shipped extensions get flat inputs that match the rest of the app.

## Reacting to theme changes

- `ThemeManager:onApply(fn)` registers a callback fired after each apply.
- `core.ui.ThemeReactor` binds the manager for widgets that need to recolor
  themselves (icons in particular).
- `core.ui.VectorIcon` resolves its color from a theme role, so SVG icons follow
  the theme automatically.

## Newly created widgets

Anything built after startup — asynchronously populated panels, dialogs opened
later — must be announced:

```lua
ctx:notifyTreeChange(widget)
```

Otherwise the new subtree keeps default IUP colors while the rest of the app is
themed.

## Type roles

Headings and helper text come from the theme too, not from literal fonts and
colours at the call site. Use `core.lib.CarbonLayout`'s builders rather than
building labels by hand:

```lua
local L = require("core.lib.CarbonLayout")

L.pageTitle(iup, "Log File Parser")
L.pageSubtitle(iup, "Find FAILED test cases across a run's log files.")
L.sectionTitle(iup, "Quick Select Network Path")
L.hint(iup, "Select a path, then Map Drive to create the mapping.")
```

Each is a `flatlabel` tagged with a theme role (`pagetitle`, `pagesubtitle`,
`sectiontitle`, `hint`), and the rule builders derive each size from the theme's
own font family — so a theme's headings come out in its own typeface without the
palette carrying an entry per heading level. A label with a hardcoded `FGCOLOR`
looks right in exactly the theme it was written against, which is how the shipped
extensions ended up with dark-blue page titles on a dark background.

## Native gradients and rounded corners (IUP fork)

The vendored IUP fork adds three attributes to the five *flat* controls
(`flatbutton`, `flatframe`, `flatlabel`, `flattoggle`, `dropbutton`):

| Attribute | Values | Effect |
|---|---|---|
| `GRADIENTCOLOR` | `"R G B"` | Second stop of a gradient fill; `BGCOLOR` is the first. |
| `GRADIENTDIRECTION` | `"VERTICAL"` / `"HORIZONTAL"` | Defaults to `VERTICAL` when omitted. |
| `CORNERRADIUS` | integer (px) | Rounded border/background corners. |

`ThemeManager:_attrsFromRule` wires rule fields `gradcolor`, `graddir`, and
`radius` to these attributes automatically — only for the five supported classes.
Setting them on a native control (e.g. `button`, `list`) is a no-op that is
avoided entirely by the class guard in `_attrsFromRule`.

A rule-builder opts a theme into gradients by setting `gradcolor` (the
"to" color; the rule's `bg` is the "from") and optionally `graddir`. The One Dark
Pro theme opts in via `gradEnabled = true` / `gradTop` / `gradBottom` in its
palette, which `fluent_rules` uses to populate `gradcolor` on every button-like
rule; `radius = 6` is also in the palette and is copied to every applicable rule.

Carbon-based themes do not set either field, so they stay intentionally flat and
square even though the same `_attrsFromRule` path handles them.

## Adding a theme

Themes live in `src\lua\core\classes\Themes\`. A theme supplies a name and a rule
table mapping widget classes and roles to attribute sets; `carbon_rules.lua` and
`fluent_rules.lua` are shared rule builders used by the bundled Carbon and
Fluent-style themes. `ThemeManager:themes` lists what was discovered, and
`ThemeManager:buildMenu` / `buildDropdown` produce the selection UI.

A theme may also override `motion()` to change how specific surfaces move — see
[Motion](motion.md#motion-roles). Anything it leaves out keeps the Carbon default,
so a theme only has to say what makes it different.

## Motion

Colour is only half of the Carbon language the app follows; the other half is
movement. Animation durations, easing and choreography are documented separately
in **Motion**, and are configured alongside the theme selector in
Settings → Appearance.

## Light and dark

The Theme selector lists palettes, not themes: a light and a dark theme that give the
same `family` are one entry, and the mode is a separate choice. The moon button in the
title bar, **Dark mode** in Settings > Appearance, and the Theme menu's Toggle Light/Dark
all swap to the other half. With motion on, the window fades and the moon turns into the
sun; with motion off the swap is instant.

```lua
Theme.initialize(self, { id = "acme_light", family = "acme", family_label = "Acme",
    label = "Acme Light", palette = p })
```

A theme with no `family` is a palette of its own, and the toggle can't switch it. Saved
settings still hold a theme id (`theme`, `theme_light`, `theme_dark`), so org locks and
logo maps name real themes.

**Match system theme** follows the operating system's mode (Windows' app mode; on Linux
the desktop's light/dark style), switching live. Flipping the mode by hand turns it off.
Lunar decides whether a theme is dark from its palette's `bg` brightness. A theme
whose background doesn't say it clearly can declare it in its spec:

```lua
Theme.initialize(self, { id = "my_theme", label = "My Theme", dark = true, palette = p })
```


## Reactive backgrounds

A glass theme may put a live scene behind the whole window (`core.ui.Background`): the
frame round the work sheet shows it under a light tint, and the sheet's glass and every
floating surface refract it. Declare it in the palette as `background`; give the light and
dark palettes of a family the same table (or the same `id`) and switching mode animates
the scene instead of swapping it. Lunar's space scene is `Themes/lunar_space.lua`.

```lua
local p = {
    glass = true, glassDark = true,
    background = {
        id = "acme-sky",   -- one scene for both modes: `mode` eases across a switch
        fps = 24,          -- the cap for time-driven redraws (default 24)
        layers = {
            { kind = "fill", top = { signal = "mode", from = "#05070D", to = "#A6C2E4" },
                bottom = "#0A1122" },
            { kind = "stars", count = 200, seed = 3, size = { 0.6, 1.6 },
                twinkle = { amount = 0.4, share = 0.4, period = { 3, 8 } },
                opacity = { signal = "mode", from = 0.4, to = 0, range = { 0, 0.6 } }, parallax = 4 },
            { svg = "<svg ...>...</svg>", size = 300, x = 0.83, y = 0.17,
                rotation = { signal = "time", rate = 2.5, wrap = 360 } },
        },
    },
    glassFrameTint = "7 10 18", glassFrameAlpha = 0.40,   -- the frame: the scene under this
    glassVeilTint = "23 27 33", glassVeilAlpha = 0.74,    -- the sheet: its glass's tint
}
```

**Layers**, drawn in order:

| `kind` | What | Its own keys |
|---|---|---|
| `fill` | the whole window, a vertical gradient | `top`, `bottom` |
| `svg` (or a layer with `svg` / `file`) | one SVG element (NanoSVG: paths, shapes, linear and radial gradients, opacity; no filters) | `svg` (inline) or `file` (under `assets/scene`), or a set chosen by a signal, `svg = { signal = s, set = { ... }, range = { lo, hi } }` (every entry is made when the scene first shows); `size` or `width`/`height` (px), `raster` (rasterize at this multiple: above 1 for a layer scaled up, below 1 for soft glows), `unit = "px"` for `x`/`y` in pixels (negative: from the right or bottom) |
| `stars` | a seeded star field | `count`, `seed`, `size = { min, max }`, `colors`, `twinkle = { amount, share, period = { min, max } }`, `region = { x0, y0, x1, y1 }` (fractions), `frame = { opacity, top, bottom, left }` (stars in those strips of the window, where the frame's labels sit, are capped at `opacity`; `left` may be bound) |
| `video` | the API is in place; with no in-process decoder it shows its `poster` (an `svg` layer table: `{ svg = ... }` or `{ file = ... }`; never the video file). A poster is still: the layer reads only the signals its own properties read | `file`, `poster` |

SVG gradients: give `cx`, `cy`, `r`, `x1`.. in percent (`50%`). NanoSVG reads a unitless
`0.5` as half a user unit, not half the shape's box.

Every layer takes `opacity`, `tint` (a colour multiplied in), `x`, `y` (fractions of the
window by default), `dx`, `dy` (px), `scale`, `rotation` (degrees) and `parallax` (px the
pointer moves it at the window's edge; a star moves by its depth). Each of those is a
constant or a **binding**. Two flags place a layer: `whole = true` shows it whole or not at
all (see "Bodies" below), and `above = true` draws it over the frame's tint instead of into
the scene (chrome-like art the labels never share, such as Lunar's rail crescent: it can be
as bright as its art, and it takes the mode the UI shows at once rather than easing with the
sky).

| Binding | Value |
|---|---|
| `{ signal = s, from = a, to = b, range = { lo, hi }, ease = "smooth" }` | `a`..`b` as `s` goes `lo`..`hi` (numbers or colours) |
| `{ signal = s, stops = { { at, v }, ... } }` | piecewise between stops |
| `{ signal = s, wave = "sine" \| "triangle", period, phase, min, max }` | an oscillation |
| `{ signal = s, rate = r, offset, wrap }` | `offset + s * r`, wrapped (a turn in degrees per second) |
| `{ signal = s, scale = k, offset }` | `offset + s * k` |
| `{ add = { ... } }`, `{ mul = { ... } }` | the sum or product of bindings |
| `function(s) ... end` | anything; list what it reads in the layer's `deps` |

**Signals**: `time` (s), `clock` (time of day 0..1), `mode` (0 dark .. 1 light, eased while
the theme switches), `mouse_x`, `mouse_y` (-1..1 across the window), `width`, `height`,
`rail` (the sidebar, 0 collapsed .. 1 extended, following its motion), `rail_settled` (0 .. 1
over 150 ms once the rail has finished extending, 0 the moment it starts to collapse: for
elements of the extended state), `rail_room` (px free below the rail's entries, read from
the rail's layout) and `fullscreen` (pushed by the main dialog). A new one is one call,
`Background.signal(name, { read = function(ctx) return value end })`, or a pushed value,
`Background.set(name, value)`.

**Cost.** Each layer knows the signals it reads, and the scene is drawn again only when one
of them changed: an idle window with a static scene draws nothing; a time-bound layer
redraws at the scene's `fps` and no faster; a pointer-bound one only when the pointer
moved. On Direct3D 11 the layers render into one texture the floor and the glass sample,
and a frame whose only change is the scene is presented without rebuilding the UI. Each
render is compared with the last sprite by sprite; a floating glass copy is redone only when
a changed sprite (widened by the blur's reach) meets its regions, so a twinkle elsewhere
leaves it alone; a sprite counts once it has moved 1 px or its colour drifted 32 levels since
the copies last saw it (below that, the blurred lip cannot show it). A sprite drawn with
another texture at the same place (an svg `set` entry chosen by a signal) counts too. A twinkling star is drawn even while faint, so the list keeps its shape. SVGs are
rasterized and uploaded once, when the scene first shows; nothing uploads afterwards. With
reduced motion, hardware acceleration off or on WARP, time and the pointer read 0: the scene
is drawn once per window size, mode or rail change, then costs nothing. During a live resize
the last render stretches over the window: on the GPU path it is drawn again at most 30
times a second, off it once the size has held for 150 ms; a size that comes back to the
rendered one within that hold owes no redraw. A theme without a scene stops the scene's idle
drawing at once.

**Mode switch.** Two palettes of one scene switch the UI in one frame (no cross-fade of
pictures, which halves every label's contrast); the sky follows 80 ms later and eases over
0.6 s. While it lags, the frame's tint is raised as far as its labels need over the worst
pixel the sky can show at that moment (`Background.frameAlpha`), and chrome bounds its
luminance like the transport. The raised tint is the most any step of the ease needs,
held for the whole ease, so the frame of the UI drawn as it starts serves every frame of
it: the sky moves under it in scene-only presents. The ease ends with one full frame at or
after its end (the frame's tint and the veil's bounds back to rest). Two palettes share a scene when they hold the same
table (with or without an `id`) or tables with the same `id`.

**Contrast.** Labels on the frame must keep 4.5:1 over the brightest (dark) or darkest
(light) pixel the scene can put under them at any time; give that pixel as
`glassSampleWorst` and `scripts/theme_contrast.lua` checks every label and state over it
under `glassFrameTint`. Derive it from the layer table with `Background.extremes(bg, {
mode = m })`: name the label strips as `bg.labels = { top, bottom, left }`, give a glow its
gradient (`glow = { colour, alpha, mid }`: it counts at the nearest point of the strips),
other art its brightest pixel (`peak = { colour, alpha }`), and mark art that never lies
under labels `labels = false`. Lunar's `SAMPLES` are made this way, so they follow the art. Keep bright bodies away from where labels sit, or fade them out
there with a signal (Lunar's crescent fades when the rail's entries would reach it).

**Bodies and the pages' panels.** A body (Lunar's moon and sun) shows whole or not at all:
never an arc in the gap between two panels. Give it `whole = true` and keep its art and glow
inside its box. After each frame of the UI the opaque fills laid over the scene (at least
24 px each way, on the main window's base layer; a page sliding in counts where it will
rest, a page leaving not at all; a cached canvas replayed counts inside its own clips) are
tested against the box exactly (a gap of any width between two panels makes it partial),
where the layer will be at the mode the sky is easing to: wholly clear or wholly covered, it
shows; partly covered, it fades out over 150 ms, and back in when that changes (at once off
the GPU path, and with no fade the first time). A change with no fade is in the frame that
finds it: the scene is emitted again before that frame ends, at the size the target holds
(during a live resize the floor and the glass already map the held render, whose own redraw
stays due); off the GPU path the body's sprite, already on the frame's list, is recoloured. Still place it where most pages leave it whole: px from the edges the
pages are laid out from (`unit = "px"`, negative `x` from the right). Lunar's band is
y 325..483 at 192 px from the right (`lunar_space.M.BODY`); below 1400 px wide both bodies
fade out (gone by 1150).

## Panels over a reactive background

The rule Lunar follows, and a theme with a background should too:

* **Large structural panels let the scene through.** The work sheet and the page surfaces
  are a veil of glass (`glass = "veil"`): the scene blurred, refracted at the edge, under the
  panel's tint (`glassVeilAlpha`), the result's luminance bounded (dark at most 0.0622,
  light at least 0.62) so text on it keeps its contrast whatever the scene shows. Only the
  sheet is a veil (one glass pass); page surfaces inside it show it (`content`). A
  clear veil (`glassVeilClear`, Lunar's) runs the lens on the sheet's rim band only: its
  body is a plain fill over the floor that composes to the same tint, with the bounded
  shader body only over `Background.hot` rects (art whose brightest pixel could pass the
  bound: give `hot = k`, the part of its box round its centre where it is that bright).
  That holds while such a fill exists (the frame's tint is less opaque than the veil, no
  mode switch's sky is lagging, and the fill's colour is in range) and the sheet is more
  than 64 px wide and tall; otherwise, and always for a frosted veil, the shader runs over
  the whole sheet. Star fields behind the sheet must stay inside the bound by their
  opacity (Lunar: 0.50). `glassVeilRim` draws a 1 px rim that parts the sheet from the
  frame. Children
  painting the panel's own colour draw nothing, so tab strips, settings panels and page
  bodies show the veil.
* **Dense, important content stays opaque.** Lists, tables, grids, row lists, editors,
  the terminal and cards holding a form sit on an opaque fill (`glassContentWell`,
  default `layer01`). Every dialog and floating surface's text well is opaque too, in its
  own colour (`glassTextWell`, default `layer03`).
* Off the GPU path (WARP, hardware acceleration off) the veil is the opaque card.

## Disabled labels

IUP's flat controls fade a disabled label halfway toward the control's fill (patch 0005),
which takes muted text far under 4.5:1. A theme gives the label instead: `inactivetext` in a
button role's rule becomes the control's `TEXTINACTIVECOLOR`, which the flat button draws
exactly (its icon still fades). Lunar and the Fluent themes derive it with
`fluent_rules.disabledText(textMuted, fill)`: muted text moved toward the fill while it keeps
5:1 (a small label's anti-aliased strokes measure about 0.2 under its colour), so a disabled
label reads quieter than muted text and stays legible. `scripts/theme_contrast.lua` checks
the label as drawn. Carbon keeps its `text-disabled` token (25% of text-primary), as IBM's
spec sets it.

## One language for interactive states

In Lunar every interactive state is the same frosted chip: hover and pressed/selected
(`glassStateHover`, `glassStateSelected`; slate by night, cool pearl by day) on buttons,
icon and toolbar buttons, tabs, the rail, list rows and settings navigation, with the same
corner radius (`radius`) and the same 110 ms ease in and out. The chip is translucent
enough to take the colour of what it lies on and opaque enough that labels keep 4.5:1 over
the brightest star the frame can show. The primary action keeps its own opaque gradient.
Keyboard focus is a 2 px ring in the control's own shape (`focuscolor` on the role): round
on rounded buttons, round on the current tab of a strip that has focus.

Button sizes come from content: a text button is its label plus the theme's padding; an
icon-only button in a role with `iconsquare` is a square at its `controlheight`; a side
strip's image-only buttons (the rail's "+" and chevron) draw a square pill however wide the
strip. Nothing stretches unless its layout asks it to.
