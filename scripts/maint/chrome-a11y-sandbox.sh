#!/bin/bash
# chrome-a11y-sandbox.sh MODE URL [probe args...]
#
# Opens URL in a throwaway Google Chrome inside a headless GNOME Shell on a
# private D-Bus session, waits, then runs probe-meeting-a11y.py against that
# private accessibility bus. Nothing touches your desktop, your Chrome profile
# or your session's a11y bus. Used to measure what Chrome exposes over AT-SPI
# (docs/learnings/meeting-speaker-attribution.md).
#
# MODE:
#   plain  Chrome as installed
#   sr     sets org.a11y.Status.ScreenReaderEnabled=true on the private bus
#   env    ACCESSIBILITY_ENABLED=1 in Chrome's environment
#   flag   --force-renderer-accessibility
#
# Example:
#   scripts/maint/chrome-a11y-sandbox.sh flag file://$PWD/page.html --uri file: --dump
#
# Needs gnome-shell (headless), google-chrome and python3-gi with Atspi 2.0.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
mode=${1:?MODE: plain|sr|env|flag}; url=${2:?URL}; shift 2

if [[ ${1:-} != --inner ]]; then
  T=$(mktemp -d); label=cas$$
  trap 'rm -rf "$T" "${TMPDIR:-/tmp}/$label"' EXIT
  mkdir -p "$T/config/glib-2.0/settings"
  printf '[org/gnome/desktop/interface]\ntoolkit-accessibility=true\n' > "$T/config/glib-2.0/settings/keyfile"
  timeout 120 dbus-run-session -- "$0" "$mode" "$url" --inner "$T" "$label" "$@" 2>"$T/bus.log"
  exit
fi
shift; T=$1; label=$2; shift 2

export GSETTINGS_BACKEND=keyfile XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data XDG_CACHE_HOME=$T/cache
unset DISPLAY WAYLAND_DISPLAY
# Wayland socket paths must fit in 108 bytes: run from a short symlink.
mkdir -p -m 700 "$T/run"; ln -sfn "$T/run" "${TMPDIR:-/tmp}/$label"
export XDG_RUNTIME_DIR=${TMPDIR:-/tmp}/$label
gnome-shell --headless --wayland --no-x11 --virtual-monitor 1600x1000 \
  --wayland-display sandbox > "$T/shell.log" 2>&1 &
shell=$!
for _ in $(seq 1 100); do [[ -S $XDG_RUNTIME_DIR/sandbox ]] && break; sleep 0.2; done

flags=()
case $mode in
  plain) ;;
  sr) busctl --user set-property org.a11y.Bus /org/a11y/bus org.a11y.Status ScreenReaderEnabled b true ;;
  env) export ACCESSIBILITY_ENABLED=1 ;;
  flag) flags+=(--force-renderer-accessibility) ;;
  *) echo "unknown MODE $mode" >&2; kill "$shell"; exit 2 ;;
esac
WAYLAND_DISPLAY=sandbox google-chrome --user-data-dir="$T/chrome" --no-first-run \
  --no-default-browser-check --disable-gpu --ozone-platform=wayland \
  --password-store=basic "${flags[@]}" "$url" > "$T/chrome.log" 2>&1 &
chrome=$!
sleep 8
python3 -I "$here/probe-meeting-a11y.py" "$@" || true
kill "$chrome" 2>/dev/null || true; sleep 1
kill "$shell" 2>/dev/null || true; sleep 1
kill -9 "$chrome" "$shell" 2>/dev/null || true
