#!/usr/bin/env bash
# Runs a command against a display server of its own that nobody sees, for
# scripted runs and tests on a machine with no graphical session. Run inside
# the shell of shell.nix:
#
#   bash tools/linux/headless.sh x11 <command...>       a virtual X11 server (Xvfb)
#   bash tools/linux/headless.sh wayland <command...>   a headless Wayland compositor (weston)
#
# The server listens only on a local socket, gets a screen of 1920 by 1200, and
# stops when the command ends. The command's exit code is the script's. With
# ODGX_XKB_LAYOUT set (de, ru, ...), the X11 server's keyboard has that layout;
# the headless compositor has no keyboard, so the variable does nothing there.
set -euo pipefail

kind="$1"
shift
run_dir="$(mktemp -d "${TMPDIR:-/tmp}/odgx-display.XXXXXX")"
chmod 700 "$run_dir"
server=""
cleanup() {
	if [ -n "$server" ]; then kill "$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true; fi
	rm -rf "$run_dir"
}
trap cleanup EXIT

case "$kind" in
x11)
	# The first display number no other server holds.
	for n in $(seq 90 140); do
		[ -e "/tmp/.X11-unix/X$n" ] || [ -e "/tmp/.X$n-lock" ] || break
	done
	Xvfb ":$n" -screen 0 1920x1200x24 -nolisten tcp -noreset >"$run_dir/server.log" 2>&1 &
	server=$!
	for _ in $(seq 100); do [ -e "/tmp/.X11-unix/X$n" ] && break; sleep 0.05; done
	export DISPLAY=":$n" SDL_VIDEO_DRIVER=x11
	if [ -n "${ODGX_XKB_LAYOUT:-}" ]; then setxkbmap -layout "$ODGX_XKB_LAYOUT"; fi
	unset WAYLAND_DISPLAY
	;;
wayland)
	export XDG_RUNTIME_DIR="$run_dir"
	weston --backend=headless --renderer=pixman --socket=odgx --width=1920 --height=1200 --idle-time=0 >"$run_dir/server.log" 2>&1 &
	server=$!
	for _ in $(seq 100); do [ -e "$run_dir/odgx" ] && break; sleep 0.05; done
	export WAYLAND_DISPLAY=odgx SDL_VIDEO_DRIVER=wayland
	unset DISPLAY
	;;
*)
	echo "usage: headless.sh x11|wayland <command...>" >&2
	exit 2
	;;
esac

if ! kill -0 "$server" 2>/dev/null; then
	cat "$run_dir/server.log" >&2
	exit 1
fi
status=0
"$@" || status=$?
exit "$status"
