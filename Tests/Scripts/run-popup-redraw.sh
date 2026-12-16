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
#
# A pop-up button's repaints (#1650, from AIManager's Snooze pop-up): the
# theme used to set the cell's font (and hide GNUstep's arrow image) while
# drawing, which marked the button for display again, so it repainted
# whenever anything else in its window updated.
#
#   Tests/Scripts/run-popup-redraw.sh [THEME_BUNDLE]
#
# THEME_BUNDLE defaults to ./Adwaita.theme (run make first). Each run is its
# own process on a private Xvfb (xvfb-run -a) with openbox, a private D-Bus
# session and private GNUstep defaults.
#  - Tests/PopUp/PopUpRedraw.m (from gnustep-tools-xctest): a settled pop-up
#    must neither be invalidated nor drawn for 3 s while a caret blinks or a
#    label updates elsewhere in its window; and each real change (selection,
#    title, enabled state, font, item image) draws it once, then not again.
#  - Tests/PopUp/PopUpDrawState.m: the theme's title state survives a pop-up
#    drawn inside another's draw and a draw that raises, and a choice from
#    the open menu selects the item and sends the action once; an icon-only
#    pull-down that asked for no arrow draws no chevron, its icon centred.
# Needs Xvfb (xvfb-run), openbox and dbus-run-session. Not covered: mouse
# clicks, pop-up cells in tables, right-to-left, Wayland, Windows.
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
THEME=$(realpath "${1:-$ROOT/Adwaita.theme}")
[ -d "$THEME" ] || { echo "no theme bundle at $THEME (run make)" >&2; exit 2; }
for tool in xvfb-run openbox dbus-run-session; do
  command -v $tool >/dev/null || { echo "needs $tool" >&2; exit 2; }
done
if ! command -v gnustep-config >/dev/null; then
  set +u; . "${GNUSTEP_MAKEFILES:-/usr/GNUstep/System/Library/Makefiles}/GNUstep.sh"; set -u
fi
OUT=$ROOT/obj/popup-redraw; mkdir -p "$OUT"
for t in PopUpRedraw PopUpDrawState; do
  clang $(gnustep-config --objc-flags) -O0 -w -rdynamic -o "$OUT/$t" \
    "$ROOT/Tests/PopUp/$t.m" $(gnustep-config --gui-libs) -ldl || exit 2
done
PRIV=$(mktemp -d); trap 'rm -rf --one-file-system "${PRIV:?}"' EXIT
mkdir -p "$PRIV/defaults" "$PRIV/home"
grep -v -E '^GNUSTEP_USER_' /etc/GNUstep/GNUstep.conf > "$PRIV/GNUstep.conf"
printf 'GNUSTEP_USER_DEFAULTS_DIR=%s\nGNUSTEP_USER_DIR=%s\n' "$PRIV/defaults" "$PRIV/home" >> "$PRIV/GNUstep.conf"
chmod 600 "$PRIV/GNUstep.conf"
cat > "$PRIV/case.sh" <<'CASE'
ulimit -c 0; openbox >/dev/null 2>&1 & sleep 0.7
timeout 60 "$@"; rc=$?; kill %1; exit $rc
CASE
status=0
run() {  # NAME ENV... -- ARGS...
  local name=$1; shift; local envs=(); while [ "$1" != -- ]; do envs+=("$1"); shift; done; shift
  local log=$OUT/$name.log
  env -u WAYLAND_DISPLAY -u DBUS_SESSION_BUS_ADDRESS GNUSTEP_CONFIG_FILE="$PRIV/GNUstep.conf" \
    HOME="$PRIV/home" GNUSTEP_HOME="$PRIV/home" "${envs[@]}" \
    dbus-run-session -- xvfb-run -a -s "-screen 0 1024x768x24" \
    bash "$PRIV/case.sh" "$@" -GSTheme "$THEME" > "$log" 2>&1
  local rc=$?
  if [ $rc -ne 0 ] || grep -q '^FAIL' "$log"; then echo "FAIL $name (exit $rc; $log)"; status=1
  else echo "ok   $name"; fi
}
for c in caret tick arrowtick tickbox pulltick clear; do
  run "idle-$c" -- "$OUT/PopUpRedraw" $c 3
done
# Not a pull-down: its title is fixed, so selecting doesn't change its look.
for c in plain arrow icon flat focus; do
  run "changes-$c" CHANGES=1 -- "$OUT/PopUpRedraw" $c 1
done
run draw-state -- "$OUT/PopUpDrawState"
exit $status
