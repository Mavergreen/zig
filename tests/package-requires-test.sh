#!/bin/sh
# platform: host-agnostic
#   usage: package-requires-test.sh     both pkgs require sdk10-9 (their SDKs link resolves into it) and ca-certs
#          (Zig's TLS on macOS trusts what it compiles), and package_variant hands each required product to stage_product.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/.." && pwd)"
fail() { echo "FAIL $1"; exit 1; }
[ -f "$ROOT/build/package-lib.sh" ] || fail "build/package-lib.sh is missing"
. "$ROOT/build/package-lib.sh"
command -v variant_requires >/dev/null 2>&1 || fail "package-lib.sh must define variant_requires"
for v in native cross; do
  [ "$(variant_requires "$v")" = "sdk10-9 ca-certs" ] \
    || fail "both pkgs require ca-certs: Zig's TLS on macOS trusts what ca-certs compiles (PORT.md 0005); the $v pkg must require exactly 'sdk10-9 ca-certs': got '$(variant_requires "$v")'"
done
body="$(sed -n '/^package_variant() {/,/^}/p' "$ROOT/build/package-lib.sh")"
case "$body" in *'variant_requires "$v"'*'--requires'*) : ;; *) fail "package_variant passes each of variant_requires' products to stage_product as --requires" ;; esac
echo "OK package-requires-test"
