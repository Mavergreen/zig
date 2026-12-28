#!/bin/sh
# platform: macOS-only -- runs the staged host zig, built for macOS
#   usage: llvm-targets-test.sh     tests the zig build-host-zig.sh staged for this machine, laid out beside a 10.9
#          SDK by tests/lib/staged-zig.sh (ZIG names an installed zig instead); SKIP (77) when nothing is staged
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/.." && pwd)"
. "$ROOT/build/versions.sh"
. "$HERE/lib/staged-zig.sh"
staged_zig_init llvm-targets-test
ZIG="$(staged_zig_prefix "$T/mavergreen")"
sh "$HERE/lib/check-llvm-targets.sh" "$ZIG" "$HERE/fixtures/hello.zig"
