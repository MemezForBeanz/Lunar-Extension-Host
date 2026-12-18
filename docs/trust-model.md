# Trust model

Lunar trusts extensions the way an operating system trusts installed programs:
by where they were installed, not by what they do. **There is no sandbox.**

## What an extension can do

Every extension runs in the host's single Lua state, with the user's own
privileges. It can:

- read and change the host's globals, modules and widgets, and other extensions'
  state (the per-extension `require` keeps module *names* apart; it is not a
  boundary);
- call any C function through LuaJIT `ffi`, load native modules, and use the
  file system, the network and child processes;
- read any setting, including another extension's, and call the OS credential
  store directly.

Install an extension only if you would run it as a program.

## Where trusted code comes from

The host decides what code to load, in this order, before any of it runs:

1. **Built-in extensions:** the `plugins\` folder next to the executable.
2. **The selected org pack's `extensions\` folder**, only when the pack is in
   the system profiles folder (`%ProgramData%\Lunar Extension Host\profiles`,
   `/etc/lunar/profiles`) *and* that folder, the pack and every file in it can be
   changed only by administrators (root on Linux). A pack that fails the check is
   ignored and Help > Window Diagnostics says why. If the platform can't perform
   the check at all, nothing there is trusted.

A **release build** loads code only from those places. It ignores the current
directory, `LUA_PATH` and `LUA_CPATH`, and if it can't determine its own folder
it refuses to start rather than falling back to the working directory.

A **development build** (`LUNAR_DEV_BUILD=ON`) also loads the repository's
`plugins\` and honors `LUNAR_PROFILE`. Packs found through `LUNAR_PROFILE_DIR` are
*untrusted*: their settings apply, but their locks don't. Their extensions load
only in development builds.

The VS Code task **Run Lunar with all org packs (dev)** sets `LUNAR_PROFILE="*"`
and asks only for `LUNAR_PROFILE_DIR`. This dev-only override loads every valid
pack from that directory, sorted by id; installed packs are excluded. Each pack
gets its tool group suffixed with its id, so equal group names stay separate.
There is no org logo or org identity, and no legacy settings migration. Defaults
share one settings namespace: the first pack wins duplicate keys (with a warning),
and saved user settings still take precedence. Extension ids also use first-wins
ordering with logged collisions; built-in extensions precede all packs. Invalid
packs are skipped with diagnostics. An empty or missing directory selects no packs.
Release builds ignore `LUNAR_PROFILE`, including `*`; their trust rules are unchanged.

## What the host checks, and what it doesn't

Before an extension's code runs, the host validates its manifest, refuses an
unsupported platform or a newer `host_api`, and refuses a duplicate id. While it
runs, the host records everything it registers (tabs, menus, timers, HTTP
requests, jobs and processes) and removes all of it on unload. These are
**correctness** guarantees, not security ones:

- `ctx:getSecret` and `ctx:setSecret` namespace secrets by extension id so
  extensions don't collide. Another extension could still read them.
- An org pack's `locked` settings stop users from changing values through the
  UI. They are configuration, not enforcement: extension code, or a user who can
  edit their own files, can work around them. Anything that must be enforced,
  such as access to a backend, belongs on the server.
- Choosing an org pack by DNS domain selects configuration. It doesn't
  authenticate the machine or the user.

## For organizations shipping a pack

A pack's extensions run with every user's privileges on every machine that
installs it. Treat a pack like an installer: build it from reviewed sources,
install it so only administrators can change it (owner Administrators or SYSTEM
with no other writers on Windows; root-owned, not group- or world-writable on
Linux), and keep credentials out of `profile.json`.

### Publishing updates

On Windows, **Install organization pack...** in Settings and Ctrl+P installs a pack
from a UNC folder or an HTTPS folder (or an administrator installs it under
`%ProgramData%\Lunar Extension Host\profiles\`). Lunar can also offer a pack on first
start: `src/lua/core/lib/OrgSources.lua` holds one encrypted entry per Active Directory
domain, with the pack's id and source. The key is derived from the domain's SID, which
every PC joined to it has and which isn't published, so the repository and the program
show neither the organization nor the address. The entry keeps an address private; it is
not a credential, and anyone inside the domain can open it. The elevated installer opens
the entry again itself rather than trusting the request. Make an entry with
`scripts\seal-org-source.ps1` on a PC of the domain. `"org_pack_auto_install": false` in
`policy.json` turns the offer off. Once installed and trusted,
Lunar checks the selected pack's optional `update.source` on startup, every six
hours, and when a user invokes **Check for Updates**. Set a nonnegative integer
`version` in the pack's `profile.json` and increase it for every release. An
omitted version defaults to zero. Windows SMB access may require a separate
account. **Connect to <server>** uses Windows Credential Manager and retries in
the user's Windows session.

Publish the ZIP before replacing `pack.json`, and retain versioned ZIPs for
clients that have already read their metadata. A schema-1 manifest looks like
this, with `sha256` set to the SHA-256 of the ZIP and `size` set to its exact
length in bytes.

```json
{
  "schema": 1,
  "id": "example",
  "version": 3,
  "file": "example-3.zip",
  "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
  "size": 24012,
  "min_lunar": "1.8.0",
  "published_at": "2026-12-03T18:30:00Z"
}
```

The ZIP contains `profile.json` at its root and runtime files under
`extensions/`, `assets/` and `certs/`. Its profile must have the same id and
version as the manifest. Write access to the source means code execution on
every machine that installs the pack. Grant write access only to the pack owner.
The digest checks that the download matches the manifest. The administrator who
approves installation is trusting the publisher and its future releases.

Lunar downloads under the user's account, checks size and SHA-256, and asks for
consent before restarting. A detached launcher waits for Lunar to exit, requests
elevation with Windows UAC, and invokes the bundled helper in the protected
Lunar installation. The helper verifies the protected machine-data and profiles
folders, hashes a private copy of the archive, checks all entry names and types
before extraction, and verifies the resulting profile and permissions before
activating it. It preserves the previous pack until the replacement is in
place. `policy.json` stays under administrator control. Lunar opens again after
the install attempt, including when the user declines the UAC prompt. The
updater is unavailable on Linux and for development packs.
