#!/usr/bin/env bash
# scripts/linux_desktop_check.sh — Lunar's Linux desktop integration against stand-ins.
#
#   scripts/linux_desktop_check.sh <lunar executable> [report dir]
#
# Runs scripts/linux_desktop_check.lua twice on a private X display and D-Bus session:
# with no tray host, then with one that opens the icon's menu and picks its entries. File
# dialogs go to a stand-in zenity. Needs xvfb, dbus, x11-utils, libayatana-appindicator3-1,
# python3-dbus and python3-gi.
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
lunar="$(readlink -f "$1")"
report="${2:-/tmp}/desktop-check.txt"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

cat > "$work/zenity" <<'Z'
#!/bin/sh
[ "$1" = "--version" ] && { echo 4.0.0; exit 0; }
printf '%s\n' "$@" > "$ZENITY_LOG"
case "$(cat "$ZENITY_ANSWER")" in
	one) echo "/tmp/one file.txt" ;;
	two) printf '/tmp/a.txt\n/tmp/b.txt\n' ;;
	cancel) exit 1 ;;
	*) exit 5 ;;
esac
Z
chmod +x "$work/zenity"
export ZENITY_LOG="$work/args" ZENITY_ANSWER="$work/answer"
export PATH="$work:$PATH" SDL_FILE_DIALOG_DRIVER=zenity SDL_VIDEO_DRIVER=x11 LIBGL_ALWAYS_SOFTWARE=1

: > "$report"
status=0
run() { timeout -k 5 60 xvfb-run -a dbus-run-session -- "$@" 2>&1 | tee -a "$report" || status=1; }
run "$lunar" "$repo/scripts/linux_desktop_check.lua" bare
# shellcheck disable=SC2016
run bash -c '/usr/bin/python3 "$1" & host=$!; "$2" "$3" tray; code=$?; kill $host; exit $code' _ \
	"$repo/scripts/linux_tray_host.py" "$lunar" "$repo/scripts/linux_desktop_check.lua"
exit "$status"
