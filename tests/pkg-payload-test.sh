#!/bin/sh
# platform: host-agnostic -- shipyard's pkg_read.sh reads the package
#   usage: pkg-payload-test.sh [zig|zig-cross]...     checks each named product's dist/<short>-<FULL>.pkg (default:
#          both; PKG_DIR overrides dist/): the product component's payload is only usr/local/mavergreen/<short>/,
#          the registry's updater app and its LaunchAgent; the manifest names the product and group zig; the
#          preinstall refuses a target volume without sdk10-9, then one without ca-certs, and accepts one with both;
#          dev.mavergreen.base is the archive's first component. A product with no pkg is a SKIP line; SKIP (77)
#          when no product was checked.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/.." && pwd)"
. "$ROOT/build/msc.sh"
D="${PKG_DIR:-$ROOT/dist}"
[ $# -gt 0 ] || set -- zig zig-cross
t="$(mktemp -d "${TMPDIR:-/tmp}/pkgpayload.XXXXXX")"; trap 'rm -rf "$t"' EXIT
name() { sh "$SHIPYARD_SCRIPTS/product-name.sh" "$1" "$2"; }
failed=0; n=0
fail() { echo "FAIL $short: $1"; failed=$((failed + 1)); }
allowed() {
  case "$1" in
    .|usr|usr/local|usr/local/mavergreen|Library|"Library/Application Support"|"Library/Application Support/Mavergreen"|Library/LaunchAgents) return 0 ;;
    "usr/local/mavergreen/$short"|"usr/local/mavergreen/$short/"*|"$app"|"$app/"*|"Library/LaunchAgents/$label.plist") return 0 ;;
  esac
  return 1
}

check_pkg() {
  pkg="$1"
  id="$(name identifier "$short")"; app="$(name updater-app "$short")"; label="$(name agent-label "$short")"
  rm -rf "$t/x" "$t/pl" "$t/vol"
  rd() { sh "$SHIPYARD_SCRIPTS/pkg_read.sh" "$@"; }
  rd expand "$pkg" "$t/x" >/dev/null || { fail "pkg_read.sh cannot expand $(basename "$pkg")"; return; }
  first="$(sed -n '/<choices-outline>/,/<\/choices-outline>/s/.*<line choice="\([^"]*\)"\/>.*/\1/p' "$t/x/Distribution" | head -n 1)"
  [ "$first" = dev.mavergreen.base ] || fail "dev.mavergreen.base must be the first component, not '$first'"
  comp=""
  for c in "$t/x"/*.pkg; do
    grep -q "identifier=\"$id\"" "$c/PackageInfo" 2>/dev/null && comp="$(basename "$c")"
  done
  [ -n "$comp" ] || { fail "no component with identifier $id in $(basename "$pkg")"; return; }
  rd list "$t/x" "$id" | cut -f1 | sed 's#^\./##' > "$t/list"
  while IFS= read -r p; do allowed "$p" || printf '%s\n' "$p"; done < "$t/list" > "$t/stray"
  stray="$(cat "$t/stray")"
  [ -z "$stray" ] || fail "the payload must hold only usr/local/mavergreen/$short/, $app and its LaunchAgent; it also has: $(printf '%s\n' "$stray" | head -n 5 | tr '\n' ' ')"
  for p in "usr/local/mavergreen/$short/mavergreen.plist" "usr/local/mavergreen/$short/bin/zig" "usr/local/mavergreen/$short/lib/zig/std" \
    "usr/local/mavergreen/$short/lib/mavergreen/x86_64-macos/librecaulk.a" "usr/local/mavergreen/$short/lib/mavergreen/x86_64-macos/libc++.a" \
    "usr/local/mavergreen/$short/lib/mavergreen/include/c++/v1" "usr/local/mavergreen/$short/lib/mavergreen/include/recaulk" \
    "usr/local/mavergreen/$short/SDKs" "$app/Contents/Info.plist" "Library/LaunchAgents/$label.plist"; do
    grep -qxF "$p" "$t/list" || fail "the payload has no $p"
  done
  pl="$t/pl"
  rd payload "$t/x" "$id" "$pl" "./usr/local/mavergreen/$short/SDKs" >/dev/null || fail "pkg_read.sh cannot unpack $short's SDKs link"
  l="$(readlink "$pl/usr/local/mavergreen/$short/SDKs" 2>/dev/null || true)"
  [ "$l" = ../sdk10-9/SDKs ] || fail "usr/local/mavergreen/$short/SDKs must link to ../sdk10-9/SDKs, not '$l'"
  for kv in "product=$short" "group=zig" "identifier=$id" "name=Zig for Mavericks"; do
    got="$(rd plist "$t/x" "${kv%%=*}" 2>/dev/null || true)"
    [ "$got" = "${kv#*=}" ] || fail "the manifest's ${kv%%=*} must be '${kv#*=}', not '$got'"
  done
  pre="$t/x/$comp/Scripts/preinstall"
  [ -f "$pre" ] || { fail "no preinstall in $comp"; return; }
  mkdir -p "$t/vol/usr/local/mavergreen"
  if sh "$pre" "$pkg" "$t/vol/" "$t/vol/" > "$t/pre.out" 2>&1; then
    fail "the preinstall must refuse a volume without sdk10-9"
  else
    grep -q 'needs sdk10-9 installed first' "$t/pre.out" || fail "the preinstall's refusal must name sdk10-9: $(cat "$t/pre.out")"
  fi
  mkdir -p "$t/vol/usr/local/mavergreen/sdk10-9"; : > "$t/vol/usr/local/mavergreen/sdk10-9/mavergreen.plist"
  if sh "$pre" "$pkg" "$t/vol/" "$t/vol/" > "$t/pre.out" 2>&1; then
    fail "the preinstall must refuse a volume without ca-certs"
  else
    grep -q 'needs ca-certs installed first' "$t/pre.out" || fail "the preinstall's refusal must name ca-certs: $(cat "$t/pre.out")"
  fi
  mkdir -p "$t/vol/usr/local/mavergreen/ca-certs"; : > "$t/vol/usr/local/mavergreen/ca-certs/mavergreen.plist"
  sh "$pre" "$pkg" "$t/vol/" "$t/vol/" > "$t/pre.out" 2>&1 || fail "the preinstall must accept a volume with sdk10-9 and ca-certs: $(cat "$t/pre.out")"
}

for short in "$@"; do
  case "$short" in zig|zig-cross) ;; *) echo "usage: pkg-payload-test.sh [zig|zig-cross]..." >&2; exit 2 ;; esac
  pkg=""
  for p in "$D/$short"-[0-9]*.pkg; do [ -f "$p" ] && pkg="$p"; done
  [ -n "$pkg" ] || { echo "SKIP $short: no $D/$short-<version>.pkg (build/package-$( [ "$short" = zig ] && echo native || echo cross )-pkg.sh)"; continue; }
  n=$((n + 1)); before="$failed"
  check_pkg "$pkg"
  [ "$failed" -eq "$before" ] && echo "ok $short $(basename "$pkg")"
done
[ "$failed" -eq 0 ] || exit 1
[ "$n" -gt 0 ] || { echo "SKIP pkg-payload-test: no pkg built"; exit 77; }
echo "OK pkg-payload-test ($n)"
