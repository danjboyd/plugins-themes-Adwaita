#!/bin/bash
# Runs Trellis's standard role-pack check (scripts/pack-check.sh, the pack
# gallery) on this theme's role pack, for every setting Adwaita follows:
# light and dark, high contrast, a warm accent and a larger text size.
#
#   Tests/Scripts/run-pack-check.sh TRELLIS_CHECKOUT [OUT_DIR]
#
# TRELLIS_CHECKOUT is a built Trellis checkout that has scripts/pack-check.sh
# (draft/0.13-agent-screens or later). Build this theme first (make); the
# bundle ./Adwaita.theme is copied into the runner's private home. Runs on
# the GNUstep in /usr/GNUstep, not Trellis's own toolchain. Writes one
# contact sheet per setting under OUT_DIR (default obj/pack-check) and exits
# non-zero if any render has a lint error, fails to load or crashes.
# Process: docs/pack-testing.md in Trellis; review: Docs/TRELLIS_PACK_REVIEW.md.
set -uo pipefail
here=$(cd "$(dirname "$0")/../.." && pwd)
trellis=$(cd "${1:?usage: $0 TRELLIS_CHECKOUT [OUT_DIR]}" && pwd)
out=${2:-$here/obj/pack-check}
bundle=$here/Adwaita.theme
hook=$here/Tests/Trellis/pack-env.sh
[ -x "$trellis/scripts/pack-check.sh" ] || { echo "no scripts/pack-check.sh in $trellis" >&2; exit 2; }
[ -d "$bundle" ] || { echo "no $bundle: run make first" >&2; exit 2; }
mkdir -p "$out"; out=$(cd "$out" && pwd)

# Trellis's run-headless.sh sources its own toolchain unless
# TRELLIS_TOOLCHAIN names one: point it at /usr/GNUstep through a shim
# (GNUstep -> /usr/GNUstep, empty bin and lib).
shim=$out/sys-toolchain
mkdir -p "$shim/bin" "$shim/lib" && ln -sfn /usr/GNUstep "$shim/GNUstep"
export TRELLIS_TOOLCHAIN=$shim

status=0
check() {   # NAME APPEARANCES [VAR=VALUE...]
  local name=$1 apps=$2; shift 2
  env "$@" "$trellis/scripts/pack-check.sh" --theme Adwaita --theme-bundle "$bundle" \
      --env-hook "$hook" --appearances "$apps" --out "$out/$name" > "$out/$name.log" 2>&1
  local rc=$?
  echo "$name: $(grep -E '^pack-check: [0-9]+ renders' "$out/$name.log" | sed 's/^pack-check: //') (exit $rc)"
  [ $rc -eq 0 ] || status=1
}
check default "light dark"
check high-contrast "hc-light hc-dark"
check accent-orange "light dark" ACCENT=orange
check text-125 "light" SCALE=1.25
echo "contact sheets: $out/*/index.html"
exit $status
