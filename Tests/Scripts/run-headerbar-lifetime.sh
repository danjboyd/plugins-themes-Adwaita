#!/usr/bin/env bash
# Copyright (C) 2026 Daniel Boyd
#
# This file is part of the GNUstep Adwaita theme.
#
# This library is free software; you can redistribute it and/or
# modify it under the terms of the GNU Lesser General Public
# License as published by the Free Software Foundation; either
# version 2 of the License, or (at your option) any later version.
#
# This library is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
# Lesser General Public License for more details.
#
# You should have received a copy of the GNU Lesser General Public
# License along with this library; see the file COPYING.LIB.
# If not, see <http://www.gnu.org/licenses/>.
#
# The header bar's frame view and its window's lifetime: a frame view kept
# past its window, closes, reopen and maximise, detach and reattach
# (Tests/Lifetime/HeaderBarLifetime.m; from gnustep-tools-xctest).
#
#   Tests/Scripts/run-headerbar-lifetime.sh [THEME_BUNDLE] [CASES...]
#
# THEME_BUNDLE defaults to ./Adwaita.theme (run make first). Each case runs
# in its own process on a private Xvfb (xvfb-run -a) with openbox and a
# private D-Bus session, with private GNUstep defaults, once plain and once
# with NSZombieEnabled. A case fails on a non-zero exit (a crash is 139), a
# FAIL line, or a message to a freed object: with zombies on, the stale-view
# cases exit 0 even without the fix, and only that line shows the bug.
# Needs Xvfb (xvfb-run), openbox and dbus-run-session.
# Not covered: a window freed during a call into the frame view (inside
# -resetCursorRects, say). The crash AIManager's Home window reported
# (-resetCursorRects -> -isMaximized) isn't shown to be this one, so its
# workaround there stays until it is.
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
THEME=$(realpath "${1:-$ROOT/Adwaita.theme}"); shift $(( $# > 0 ? 1 : 0 ))
CASES=${*:-plain button reopen detach embed cursor maximized shadow layout hit}
[ -d "$THEME" ] || { echo "no theme bundle at $THEME (run make)" >&2; exit 2; }
for tool in xvfb-run openbox dbus-run-session; do
  command -v $tool >/dev/null || { echo "needs $tool" >&2; exit 2; }
done
# GNUstep's environment: an already set up shell's, else /usr/GNUstep's.
if ! command -v gnustep-config >/dev/null; then
  set +u; . "${GNUSTEP_MAKEFILES:-/usr/GNUstep/System/Library/Makefiles}/GNUstep.sh"; set -u
fi
OUT=$ROOT/obj/headerbar-lifetime; mkdir -p "$OUT"
clang $(gnustep-config --objc-flags) -O0 -w -o "$OUT/HeaderBarLifetime" \
  "$ROOT/Tests/Lifetime/HeaderBarLifetime.m" $(gnustep-config --gui-libs) || exit 2
# Private GNUstep defaults (GNUstep ignores a conf that isn't mode 600).
PRIV=$(mktemp -d); trap 'rm -rf --one-file-system "${PRIV:?}"' EXIT
mkdir -p "$PRIV/defaults" "$PRIV/home"
grep -v -E '^GNUSTEP_USER_' /etc/GNUstep/GNUstep.conf > "$PRIV/GNUstep.conf"
printf 'GNUSTEP_USER_DEFAULTS_DIR=%s\nGNUSTEP_USER_DIR=%s\n' "$PRIV/defaults" "$PRIV/home" >> "$PRIV/GNUstep.conf"
chmod 600 "$PRIV/GNUstep.conf"
cat > "$PRIV/case.sh" <<'CASE'
ulimit -c 0; openbox >/dev/null 2>&1 & sleep 0.7
timeout 40 "$@"; rc=$?; kill %1; exit $rc
CASE
status=0
for z in off on; do
  for c in $CASES; do
    zenv=(); [ $z = on ] && zenv=(NSZombieEnabled=YES)
    log=$OUT/$c.zombies-$z.log
    env -u WAYLAND_DISPLAY -u DBUS_SESSION_BUS_ADDRESS GNUSTEP_CONFIG_FILE="$PRIV/GNUstep.conf" "${zenv[@]}" \
      dbus-run-session -- xvfb-run -a -s "-screen 0 1024x768x24" \
      bash "$PRIV/case.sh" "$OUT/HeaderBarLifetime" "$c" -GSTheme "$THEME" > "$log" 2>&1
    rc=$?
    why=""
    [ $rc -ne 0 ] && why="exit $rc"
    grep -q '^FAIL' "$log" && why="$why FAIL"
    grep -q 'message sent to deallocated' "$log" && why="$why message to a freed object"
    if [ -n "$why" ]; then echo "FAIL $c (zombies $z):$why ($log)"; status=1
    else echo "ok   $c (zombies $z)"; fi
  done
done
exit $status
