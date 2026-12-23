# Linux ImGui host

Lunar on Linux is an SDL3/OpenGL3 host, and the one the packages carry. It uses the same
Lua UI, motion, themes, extension API, and tab/window controllers as Windows. SDL owns the
native windows; Fontconfig resolves system and bundled fonts. The renderer requires desktop
OpenGL 3.3.

## Build

Install a C/C++ toolchain, CMake, Ninja, Python 3, pkg-config, LuaJIT 2.1,
OpenSSL development files, Fontconfig, GLib, GdkPixbuf, and OpenGL development
files. Install SDL3 3.2 or newer if your distribution supplies it; otherwise
CMake downloads and builds the pinned SDL 3.2.20 source archive. Building SDL
also requires the development files for your X11 and/or Wayland desktop.

On Ubuntu 24.04, the dependency list and bootstrap commands are recorded in
`.github/workflows/ci.yml`. `scripts/dev.sh bootstrap` restores the Lua modules.

```sh
cmake --preset linux-dev
cmake --build --preset linux-dev
build/linux/bin/lunar
```

The default LuaJIT prefix is `/usr/local`; use
`-DLUNAR_LUAJIT_PREFIX=/usr` when building against distro LuaJIT headers and its
static archive. Release builds use `linux-release`.

## File dialogs and the tray icon

File and folder dialogs are the desktop's own, through xdg-desktop-portal or, without it,
`zenity`. With neither, Lunar says so. The chooser can't be given a suggested file name.

The tray icon needs `libayatana-appindicator3` (or `libappindicator3`) and a panel that
shows StatusNotifier icons: KDE, Cinnamon, Xfce, and GNOME with the AppIndicator extension
(Ubuntu has it). Its menu has **Open Lunar** and **Quit Lunar**. Where there is no such
panel, closing the window quits Lunar instead of hiding it where nobody could find it.

`scripts/linux_desktop_check.sh` checks both against a stand-in panel and chooser.

## Verification

Run in an isolated desktop/display so probes cannot affect your clipboard or
other application windows:

```sh
SDL_VIDEO_DRIVER=x11 LIBGL_ALWAYS_SOFTWARE=1 xvfb-run -a \
  build/linux/bin/lunar scripts/backend_conformance.lua /tmp/conformance.json

mkdir -p /tmp/lunar-probe
LUNAR_PROFILE_DIR=/path/to/orgpacks LUNAR_PROFILE='*' \
  build/linux/bin/lunar scripts/imgui_linux_smoke.lua /tmp/lunar-probe
```

The full-shell probe requires at least two organization packs. It checks group
identity when switching packs, collapse/restore, and extension/group pop-out
and return, and saves BMP captures. It drives Lua control events; it does not
replace physical mouse/keyboard and compositor integration testing.

`scripts/imgui_linux_input.lua` separately checks real X11 pointer, button,
arrow-key and text events using `xdotool`. CI runs this on a private Xvfb
display. `scripts/sdl_cover_check.lua` checks, on the same display, that the
background's whole-or-hidden bodies keep their vertices on the direct-draw floor
and take their alpha on the present that finds a change (it fails when LuaJIT
cannot resolve `lunar_ui_vtx_count` or `lunar_ui_vtx_color`); CI runs it too, and
`luajit scripts/sdl_cover_check.lua --null` runs it on the headless backend. The
implementation was also built on Alpine Linux 3.22 and exercised
with Mesa under Xvfb and a headless Weston Wayland session, including the
full-shell/org-pack probe on both display systems.

The additional native subprocess harness did not pass completely in the Alpine
VM: three host-death cleanup checks failed (grandchild PID reporting, grandchild
cleanup, and cleanup with a stopped supervisor). Other process checks passed.
This is unresolved and must be investigated before treating Linux as release-ready.

## Desktop integration still to complete

* Embedded video surfaces and desktop compositor/media effects.
* IME candidate placement and mixed-monitor fractional-scale coverage.
* Broader distribution/GPU testing of the packages.

Wayland lets the compositor place top-level windows. The backend does not
force popup positions there and reports `global_coordinates = false` through
`window("capabilities")`. Its main-relative coordinates are internal layout
coordinates, not global desktop positions. Cross-window tab dragging needs
native drag-and-drop integration before it can be considered supported on
Wayland; within-window reorder/group animations use the existing Lua code.

Compared with the GTK packages up to 1.9.4, embedded video surfaces are missing.
