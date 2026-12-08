#!/bin/sh
# platform: host-agnostic -- fetches and lays out what modern-smoke installs and links against, running none of it
#   usage: layout-test.sh     the layout modern-smoke needs, checked where no Mac is: clang22-cross at
#          components/clang/version, fetched and laid out as link-test does, finds the 10.9 SDK's libSystem and
#          AvailabilityMacros.h through its SDKs link, and laying it out again changes nothing; the Longboat
#          release at components/longboat/version, which installs sdk10-9 for modern-smoke, fetches and verifies.
# spec: shipyard, 2026-12-08 -- what modern-smoke runs that needs no Mac also runs on Linux, so a macOS slot
#       never fails on layout (0.17.1-mavericks.24's first publish run did: a dangling clang22-cross SDKs link)
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/.." && pwd)"
REPO_ROOT="$ROOT"; . "$ROOT/build/versions.sh"
. "$ROOT/build/msc.sh"
. "$HERE/lib/sdk-layout.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/layout-test.XXXXXX")"; trap 'rm -rf "$T"' EXIT
failed=0
fail() { echo "FAIL $1"; failed=$((failed + 1)); }

c22="$(fetched_clang22_cross "$T/mavergreen")" || { echo "FAIL clang22-cross $CLANG_VERSION could not be fetched and laid out"; exit 1; }
for f in usr/lib/libSystem.B.dylib usr/include/AvailabilityMacros.h; do
  [ -f "$c22/SDKs/MacOSX10.9.sdk/$f" ] || fail "clang22_cross_sdk: $c22/SDKs/MacOSX10.9.sdk/$f does not resolve (SDKs -> $(readlink "$c22/SDKs" 2>/dev/null || echo nothing))"
done
again="$(fetched_clang22_cross "$T/mavergreen")" || fail "clang22_cross_again: laying out clang22-cross a second time failed"
[ "${again:-}" = "$c22" ] || fail "clang22_cross_again: the second layout printed '${again:-}', not $c22"
[ -f "$c22/SDKs/MacOSX10.9.sdk/usr/lib/libSystem.B.dylib" ] || fail "clang22_cross_again: the SDK no longer resolves after a second layout"
[ "$failed" -gt 0 ] || echo "ok clang22_cross_sdk"

lb="$(tr -d '[:space:]' < "$ROOT/components/longboat/version")"
sh "$SHIPYARD_SCRIPTS/fetch-release-pkg.sh" longboat "$lb" "longboat-$lb.pkg" "$T/deps" > "$T/lb.out" 2>&1 \
  && echo "ok longboat_pkg $lb" \
  || fail "longboat_pkg: modern-smoke's Longboat $lb did not fetch and verify: $(tail -n 3 "$T/lb.out")"

[ "$failed" -eq 0 ] || exit 1
echo "OK layout-test"
