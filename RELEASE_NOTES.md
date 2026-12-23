# Lunar Extension Host release notes

## 1.9.5

Lunar is faster everywhere, most of all with many extensions and very long texts.

- **Faster in use:** with ten extensions, switching tabs takes about 5 ms instead of 13,
  and the slowest page redraws in under 3 ms instead of 6. Lunar kept throwing away its
  compiled code and starting again; now it keeps it.
- **Faster start:** about a quarter less time until the window is ready. Lunar's own code
  and shaders are compiled when it is built, and the graphics device starts while the
  rest loads.
- **Very long texts and lists:** the code editor, text boxes and lists stay quick at
  100,000 lines. Typing in the middle of such a text takes about 6 ms instead of 300.
- **Smaller program:** the Windows program is about 13% smaller. It uses about 12 MB
  more memory with ten extensions.
- **Starting programs no longer holds up the window:** extensions' background programs and
  update installs start on their own thread.
- **Linux moves to the same interface as Windows:** the Linux packages now draw with
  OpenGL (3.3 or newer) instead of GTK. File dialogs come from the desktop
  (xdg-desktop-portal or zenity), and the tray icon needs a panel that shows one; without
  it, closing the window quits Lunar. Video embedded in a page is not available on Linux yet.
- **Fixes:** a main button's icon no longer changes between two versions when the theme
  changes; characters such as emoji that the font can't draw show a placeholder instead of
  an unrelated character; tooltips close on time without redrawing the window meanwhile;
  settings are written only when something changed.

## 1.9.4

- **Private first-start pack offers:** Lunar still offers an organization's pack the
  first time it starts on one of that organization's PCs, but where the pack lives is
  now encrypted. Only PCs joined to the organization's Windows domain can read it.

## 1.9.3

- **Pop-out windows fit your monitor:** they are sized to the screen they open on,
  scroll when their content can't fit, and can be resized a little.
- **The sidebar lists the open group's tools**, with the current one highlighted, in
  place of that group's own tab bar. **Show tab bar** in the group's menu brings the
  bar back. Collapsed, the sidebar shows the tools and main shortcuts as icons.
- **Clearer themes:** the Lunar themes have larger page titles, easier-to-read glass,
  and disabled buttons that look disabled. Switching themes no longer leaves parts
  of the previous theme behind.
- **Lists and scrolling:** rows can show badges and aligned columns, are no longer cut
  off halfway, and fade at the edge when there is more to scroll to.
- Extensions can show their icon in its own colours, and themes can set the colour of
  text and icons on the main button.

## 1.9.2

- Fixed updates that never finished: after **Install and Restart** or **Download and
  Install**, the update icon could spin forever and Windows never asked for
  administrator permission. The download had finished, but Lunar lost track of it
  when it was started from a dialog.

## 1.9.1

- Fixed organization pack updates on Windows. The elevated install step crashed
  ("attempt to index a nil value") whenever the machine's profiles folder already
  existed, so a pack could be installed once but never updated, and the first
  install left a `.<id>.pack-stage` folder behind. The next update removes it.

## 1.9.0

- On Windows PCs joined to a known Active Directory domain, Lunar offers to install
  the organization's tools after verifying the download. Installation needs one
  administrator prompt and restarts Lunar. **Not now** skips that pack version
  on future launches. **Check for Updates** and **Install organization pack...**
  let you revisit the offer. Administrators can set `org_pack_auto_install` to
  `false` in the machine's `policy.json` to turn off automatic discovery.
- Trusted organization pack extensions can issue, replace and revoke bearer tokens
  in the headless host with the `http-tokens` capability. Changes take effect
  immediately. Lunar saves token hashes in the headless state directory and keeps
  accepting administrator-file tokens if the issued-token file cannot be loaded.
- Trusted organization pack extensions that declare `http` and `http-public`
  can register public HTTP routes. Request handlers receive the peer IP in
  `req.remote`.

## 1.8.0

Organization packs install and update themselves from their organization's share.

- **Organization pack updates:** a pack whose `profile.json` names an
  `update.source` (a UNC folder or HTTPS URL holding `pack.json` and the pack zip)
  is checked at startup, every 6 hours and from **Check for Updates**. A newer
  version is downloaded, its size and SHA-256 checked, and installed after one UAC
  prompt. The elevated step runs only Lunar's bundled code from an admin-only
  install, accepts updates only from the installed pack's own source, validates
  every ZIP entry before extracting, and keeps the previous pack until the swap
  succeeds.
- **Install organization pack...** (in the Ctrl+P command bar or Settings) installs a pack from a
  share or URL on a machine that has none yet.
- **Share sign-in:** when a share refuses access, Lunar offers **Connect to
  server** and saves the sign-in in Windows Credential Manager.
- **Media:** every copy of a title is tried before playback fails, and one page can
  go fullscreen.

## 1.7.0

Lunar is drawn with Dear ImGui, has live Liquid Glass and a reactive background,
and gains a built-in MCP server and diff views in the Code tab.

- **Dear ImGui host:** the whole interface moved from IUP's native widgets to Dear
  ImGui (Direct3D 11 on Windows, SDL/OpenGL on Linux), keeping the same extension
  API. Pages, lists, menus, dialogs and the shell were redesigned on one Carbon
  layout, with consistent spacing, sentence case and status icons. Org packs and
  built-in extensions run unchanged.
- **Liquid Glass and reactive backgrounds:** on hardware Direct3D 11, glass surfaces
  refract and blur the live interface behind them; on WARP, with hardware
  acceleration off, or on Linux, baked glass is used. The Lunar themes have a
  reactive space background that follows the tool rail, and the workspace takes
  back the rail's space when it collapses.
- **Hardware acceleration switch:** Settings > Appearance > Advanced switches between
  the graphics card and the software renderer at once, falls back to the renderer
  that was running if the switch fails, and saves the choice only when it applied.
  It is greyed out while `LUNAR_RENDERER` sets the renderer.
- **Diff views:** extensions can open two files or texts side by side or inline
  (`ctx:openDiff`, or `lunar://code/diff?left=...&right=...`). Changes are aligned
  and highlighted word by word, unchanged runs fold, F7 and Shift+F7 move between
  changes, and both sides keep their language support. See `docs/diff.md`.
- **MCP server (headless):** extensions with the `mcp` capability expose tools to MCP
  clients. `lunar-cli --headless --mcp-stdio` serves them on stdin/stdout, and
  `--mcp` with `--listen` serves `POST /mcp` behind the same bearer tokens and TLS.
  Read tools are listed by default; write tools only for the callers named with
  `--mcp-write`. See `docs/mcp.md`.
- **Fixes:** disabled labels at 5:1 contrast; a scrollbox keeps its offset when it
  yields leading space; a rail toggle reversed mid-slide lands on the right width;
  fullscreen state survives minimize and maximize; glass and scene rendering
  recover from failed draws and device switches; the glass backdrop is built once
  per palette instead of on every resize.
- **Build and CI:** Windows, Linux and Linux ImGui builds run in CI; MSYS2's make is
  installed explicitly.

## 1.6.2

- **Playback fixes:** the fullscreen button now enters the real window fullscreen
  mode, and Escape restores the previous view. Playback keeps its native video
  window through fullscreen and pane moves. Fixed a Windows focus-event crash
  when splitting or moving the playing tab.
- **Show and season grouping:** rescans reconcile episode folders and release-pack
  names into shows with seasons inside. Remake years and distinct series remain
  separate. Existing file identities, analysis, collections and watch progress
  are retained when an episode moves into its corrected show.
- **Website artwork and descriptions:** improved supported website adapters,
  including WCO, 9anime and KissAnime, to read native page metadata, lazy images,
  JSON-LD and posters outside title links. Homepage branding is no longer used as
  a show's metadata. Source URLs, attribution and ordered stream alternatives
  survive catalog imports; original site metadata stays separate from enrichment.
- **Download to an owned library:** choose an episode and an existing local library
  on the connected server in Sources. Supported direct files, resolved website
  episodes and Internet Archive results can be copied into that library. Persisted
  jobs show progress and support cancellation, retry and restart recovery. Partial
  files stay outside the catalog until completion; the normal scanner records the
  completed file and its provenance. HLS manifest downloads are not supported.
- **Classic TV source:** added Internet Archive: Classic TV, filtered to items
  labelled public domain by their Archive metadata. Availability and rights
  labels depend on the individual item. Website playback and downloads still
  depend on the selected video host and available file formats.
- **Memory and rendering:** fixed shared poster caches retaining discarded grids
  and library models. Reduced poster and compressed playback cache budgets and
  skipped unchanged playback controls, icons, tints and service-status updates.
- **Transfer reliability:** streamed redirects discard redirect bodies, downloads
  preserve required request headers, and cancellation, filename collisions and
  failed responses are handled without finalizing partial files. Public catalog
  and download responses exclude private request credentials.
- **Validation:** added native fullscreen, pane-move and download checks, including
  an owned loopback page/iframe/redirect fixture that verifies exact copied bytes
  and provenance after scanning. Existing catalogs migrate automatically to the
  schema needed for persisted downloads.

## 1.6.1

- **Extension installation:** Windows and Linux setup now offer compatible extensions
  from the project's `extensions/` folder alongside built-in plugins. Each is a
  separate installer choice; Windows MSI deployments can select individual features.
  Portable packages carry the same extension payload. Packaging rejects duplicate
  extension IDs and conflicting payload names.
- **Contained media tools:** Windows Media and Media Server extensions bundle their
  playback, analysis and extraction tools, with automatic private-cache preparation
  when a runtime payload is missing.
- **Media discovery and metadata:** browse supported website catalogs, save selected
  entries, look up public movie and TV metadata, and correct matches through the
  title page. Website playback depends on the selected video host's support.
- **Development:** added a VS Code task that loads project extensions and runs a
  private local media server. Fixed Windows PowerShell task executable paths.
- **Build checks:** resolved media lint warnings and documented redirect origin
  restrictions so CI lint and API reference checks pass.

## 1.6.0

Lunar adds a personal media library, native playback and streaming, with more
control over appearance and background services.

- **Lunar Media:** browse movies, shows and music, open title and episode pages,
  search and filter libraries, and save collections. Local artwork, metadata and
  generated thumbnails enrich your library without an outside metadata service.
- **Playback:** native playback includes a persistent player dock, volume,
  progress, resume and episode queues. Playback Forecast explains device delivery
  choices, and Fits Tonight builds a viewing plan for the time available.
- **Sources and repair:** combine local libraries and supported remote providers,
  inspect available copies and source health, fall back when a copy fails, and
  use catalog repair actions to diagnose and retry problems. Torrent sources
  require accepting a notice before enabling them.
- **Background services:** closing the window hides Lunar to the tray; opening
  Lunar again restores it. Headless extensions can run in a service at sign-in,
  with service status and start/stop controls in Settings.
- **Appearance and navigation:** palettes have separate light and dark modes,
  with a title-bar toggle and optional transitions. New view controls hide the
  tool rail and status bar; the Lunar terminal runs CLI commands in the app.
- **Organization branding:** packs can provide themes, tab icons and corner
  logos, including icons that retain one color across themes.
- **Fixes:** improved layout, theme contrast, media filtering and queued playback;
  corrected Linux build and documentation issues.

## 1.5.0

Lunar gives your tools more room, with independent top and left toolbars, simpler
navigation, and commands, background work and code tools in the same window.

| Download | Use it for |
|---|---|
| `Lunar-Setup-1.5.0.exe` | Windows: the installer (choose extensions) |
| `LunarExtensionHost-1.5.0.msi` | Windows: IT deployment and silent installs (`msiexec /i ... /qn`) |
| `Lunar-portable-1.5.0.zip` | Windows: run without installing |
| `Lunar-Setup-1.5.0-x86_64.run` | Linux: the installer (just for you, or for everyone) |
| `lunar-extension-host_1.5.0_amd64.deb` | Ubuntu, Mint, Debian: `sudo apt install ./<file>` |
| `Lunar-1.5.0-x86_64.AppImage` | Linux: run without installing |

Check downloads against `SHA256SUMS`.

- **GitHub updates:** every installation now checks published GitHub releases at
  startup and every six hours, with a manual check from the update icon or
  **Check for Updates** command. Windows downloads the versioned MSI, verifies its
  published SHA-256, then installs and reopens Lunar after approval. Failed or
  cancelled downloads leave Lunar running. Linux opens the release's package
  downloads. Update shares are no longer used or required.
- **Top and left toolbars:** place tabs or whole groups on either toolbar by
  dragging them or choosing **Move to Top Toolbar** or **Move to Left Toolbar**
  from the right-click menu. The sidebar shows icons or first letters until you
  expand it with the chevron at its foot or Ctrl+B. Ctrl+1 through Ctrl+9 selects
  sidebar entries. Placement and expansion are remembered across restarts.
- **Bottom toolbar:** search and the app menu return to the bottom of the window.
  The menu sits at the far left, search is centered, and Focus Pane is at the
  right. Settings moves to the upper-left gear; Ctrl+, still opens it, and pressing
  the gear again returns to the previous tab. Search and menu popups open above
  the bottom bar.
- **Nested tabs stay nested:** opening a group on either toolbar reveals a
  horizontal row of its members. Further groups open further rows. Choosing a top
  group keeps the sidebar's contents in place. Moving and ungrouping tabs preserves
  their toolbar placement, and temporarily unavailable extensions retain their
  saved positions.
- **Split panes and Focus Pane:** drag tools into side-by-side or stacked panes,
  then use Focus Pane to work in the active pane alone. Press it again or Esc to
  restore the split. Fixed a native layout issue that could re-show other panes
  while one was focused.
- **Command palette and tasks:** Ctrl+P searches commands, opens `lunar://`
  addresses and runs configured tasks. Results show categories, shortcuts and
  recent commands. The application menu uses the same searchable surface.
- **Code and Problems tabs:** a Scintilla-based code view supports viewing files,
  optional editing and saving. With a compatible language server installed and
  configured, it provides diagnostics, hover information, completions and
  go-to-definition. Extensions can register language servers through the host API.
- **Background activity:** the status bar shows running work and its outcome.
  Open the Activity panel for details, cancel supported jobs, or return to the
  related tool. Sidebar entries also indicate running work and unseen failures.
- **Appearance and Settings:** more consistent typography, spacing, field borders,
  selection states and theme-aware icons. Settings uses a category list and
  breadcrumb navigation, and tool layouts adapt to narrow panes. Resizing is
  faster, pages no longer paint over each other, and the workspace has rounded
  upper-left and lower-left junctions with the toolbars.
- **Organization pack layouts:** flattened unnecessary intermediate extension groups
  so a pack's tools can appear as direct child tabs with standalone names. Existing
  saved layouts are repaired on startup, including old pack names, duplicate groups
  and misplaced organization groups, while preserving tab identities and selection.
- **Extension development:** expanded page-layout helpers, themed list and
  segmented controls, responsive layouts and requirements displays. Added an
  interactive GUI demo and script-launch tasks for checking populated pages.

**Updating:** earlier builds with the broken share-only updater need one manual
upgrade to this version; later releases can then be discovered through GitHub.
Restart Lunar after updating to apply the saved-layout repairs. Updated tab
layouts also require the corresponding updated organization pack.

## 1.2.0

Lunar now runs without a window, as a service, and has a new look.

| Download | Use it for |
|---|---|
| `Lunar-Setup-1.2.0.exe` | Windows: the installer (choose extensions) |
| `LunarExtensionHost-1.2.0.msi` | Windows: IT deployment and silent installs (`msiexec /i ... /qn`) |
| `Lunar-portable-1.2.0.zip` | Windows: run without installing |
| `Lunar-Setup-1.2.0-x86_64.run` | Linux: the installer (just for you, or for everyone) |
| `lunar-extension-host_1.2.0_amd64.deb` | Ubuntu, Mint, Debian: `sudo apt install ./<file>` |
| `Lunar-1.2.0-x86_64.AppImage` | Linux: run without installing |

Check downloads against `SHA256SUMS`.

- **Headless mode:** `lunar-cli --headless` runs extensions with no window, so an
  extension can be a scheduled service. `--require` refuses to start unless a named
  extension loads, and on stop, running jobs get `--stop-grace` seconds to finish.
  The `LUNAR_HEADLESS` CMake option builds only `lunar-cli` on Linux, without GTK.
  Extensions opt in with the manifest's `modes` (host API 3). See `docs/headless.md`.
- **Extensions can serve and store data:** `ctx:addRoute` adds authenticated HTTP
  routes under `/ext/<id>` (`http` capability), and `ctx:openDatabase` opens an
  SQLite database with versioned migrations (`database` capability). A headless
  service can read secrets from root-owned files with `--secrets-dir`.
- **HTTPS listener:** `--listen` takes bearer tokens from `--tokens-file` and serves
  HTTPS with `--tls-cert` and `--tls-key`. Listening beyond localhost requires TLS.
- **Lunar Dark and Lunar Light:** new default themes with dim lines, soft depth and
  selective rounding, paired for Match system theme. Existing installs keep the
  theme they chose.
- **Polished IUP patches:** In every theme, buttons are compact, with primary,
  secondary, hidden-until-hover, link and icon styles, and disabled buttons look
  disabled. In the Lunar themes, the selected tab is a rounded card and lists have
  rounded corners. Focus outlines follow rounded corners.
- **Collapsible tab bars:** hide a group's tab bar with its chevron. Bring it back by
  double-clicking the group's tab, from its right-click menu, or with View > Show
  all tab bars. The choice is saved.
- **Status bar fix:** it no longer clips off the bottom of a maximized window.
- **New top bar:** on Windows 11 the bar is the title bar, with the app menu, tab groups,
  the command field (Ctrl+P) and the window buttons, and Snap still works. Windows 10 and
  Linux keep their system title bar above the same bar.
- **Settings is a gear:** at the right of the bar, or Ctrl+,. Press it again to go back.
- **New app icon.**


## 1.1.0

Lunar now runs on Linux, and installs the same way on both platforms.

| Download | Use it for |
|---|---|
| `Lunar-Setup-1.1.0.exe` | Windows: the installer (choose extensions) |
| `LunarExtensionHost-1.1.0.msi` | Windows: IT deployment and silent installs (`msiexec /i ... /qn`) |
| `Lunar-portable-1.1.0.zip` | Windows: run without installing |
| `Lunar-Setup-1.1.0-x86_64.run` | Linux: the installer (just for you, or for everyone) |
| `lunar-extension-host_1.1.0_amd64.deb` | Ubuntu, Mint, Debian: `sudo apt install ./<file>` |
| `Lunar-1.1.0-x86_64.AppImage` | Linux: run without installing |

Check downloads against `SHA256SUMS`.

- **Linux support (X11 and XWayland):** the full app on GTK 3, including interface
  motion: tab transitions, drag feedback, modal entrances and the dimmed page
  behind dialogs. Native Wayland sessions run without motion.
- **Installers:** a graphical setup for Windows (`Lunar-Setup-<version>.exe`) and
  Linux (`Lunar-Setup-<version>-x86_64.run`) that lets you choose which
  extensions to install. On Windows it runs the MSI, which is still available on
  its own for IT and silent installs. Linux also gets a `.deb` and an AppImage.
- **The app is called Lunar everywhere:** the Windows executable is `Lunar.exe`,
  Task Manager and the taskbar show "Lunar", and on Linux the `lunar` command shows
  as "Lunar" with the Lunar icon.
- **Match system theme:** an Appearance setting that uses your light theme in
  light mode and your dark theme in dark mode, following Windows and the Linux
  desktop as they change.
- **Motion:** the dimmed page behind dialogs, tab transitions and drag feedback are
  drawn by a new native compositor, which is cheaper and works on both platforms.
- **Dropdowns** in Settings are drawn by Lunar instead of the system, so they follow
  the theme; they work with the keyboard like a regular dropdown.
- **Extensions:** each extension gets its own module namespace, so reloading one
  picks up changed files and two extensions can't clash over a module name.
  Processes an extension starts are stopped when it unloads.
- **Security and robustness:** release builds no longer fall back to the working
  directory to find their files; an org profile without `fs.secure` is treated as
  untrusted; teardown finishes even if one extension's cleanup fails; Windows
  file and path APIs are fully Unicode (UTF-8 throughout). See
  `docs/trust-model.md`.
- **Building:** CI builds, tests and packages Windows and Linux on every push, and
  tagged releases are staged as draft GitHub releases with checksums.

**Updating from 1.0.0:** the update installs normally, but 1.0.0's updater tries to
reopen the old `LunarExtensionHost.exe` afterwards, which no longer exists. Reopen
Lunar from the Start menu once; later updates reopen it automatically.

## 1.0.0

The first public release.

- **Extension host:** tabs, menus, settings, status bar items, timers and
  `lunar://` routes, all owned by the extension that created them and removed
  when it unloads. Manifests declare the host API version and supported
  platforms.
- **Org packs:** an admin-installed profile can set and lock settings and ship
  its own extensions, which open together in the organization's tab group.
  Packs are trusted only from an admin-only folder.
- **Tab groups:** drag tabs to reorder them or combine them into groups; the
  arrangement is saved.
- **Themes:** Carbon-based light and dark themes plus Classic and One Dark Pro;
  extensions can register their own.
- **Motion:** tab transitions, modal entrances and progress animations that
  follow the system's reduced-motion setting.
- **Network:** `ctx:http` makes HTTP(S) requests without blocking the window;
  HTTPS checks the certificate chain and the host name by default.
- **Native services:** a process runner with a JSON-lines event protocol, the OS
  credential store for secrets, and signing in to file servers.
- **Building:** `scripts\bootstrap.ps1` restores every dependency from pinned,
  hash-checked sources, so a fresh checkout builds and tests on its own.
