#!/bin/sh
# platform: host-agnostic -- a host zig cross-builds the arm64 macOS Zig against the pinned 11.3 SDK
#   usage: build-arm64.sh     builds the patched Zig $ZIG_VERSION for arm64 macOS (aarch64-macos.11.0, cpu baseline,
#          ReleaseFast, static LLVM from fetch-llvm-dev.sh arm64, the pinned 11.3 SDK as its libc) with a host zig,
#          stages it with the family's in-tree layout at $CROSS_STAGE_ROOT$CROSS_PREFIX, records
#          lib/mavergreen/BUILD-INFO, and prints the staged prefix. The host zig is HOST_ZIG when set, else
#          build-host-zig.sh's Linux stage, $HOST_STAGE_ROOT/zig. On an arm64 Mac build-host-zig.sh stages this same
#          product itself; this script is how any other host makes it. It refuses Mac OS X 10.9, where an aarch64
#          build by the x86_64 zig once grew without bound and froze the box.
#          The build directory is $MAVERICKS_BUILD_ROOT/zig-arm64 (default ${TMPDIR}/mm-build).
#          RECAULK_LIB is as for build-host-zig.sh: an unreleased Recaulk to try, never for a release.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$HERE/.." && pwd)"
started="$(date +%s)"

ZIG_VARIANT=cross; export ZIG_VARIANT
. "$HERE/versions.sh"; . "$HERE/msc.sh"; . "$HERE/lib-zig.sh"
STAGE="$CROSS_STAGE_ROOT$CROSS_PREFIX"
BUILD="${MAVERICKS_BUILD_ROOT:-${TMPDIR:-/tmp}/mm-build}/zig-arm64"

if [ "$(sh "$SHIPYARD_SCRIPTS/mavericks_mode.sh")" = mavericks ]; then
  echo "FATAL: build-arm64.sh does not run on Mac OS X 10.9: build the arm64 zig on Linux or an arm64 Mac" >&2; exit 1
fi
BUILDER="${HOST_ZIG:-$HOST_STAGE_ROOT/zig/bin/zig}"
[ -x "$BUILDER" ] || { echo "FATAL: no host zig at $BUILDER (run build/build-host-zig.sh on Linux, or set HOST_ZIG)" >&2; exit 1; }
got="$("$BUILDER" version)"
[ "$got" = "$ZIG_VERSION" ] || { echo "FATAL: host zig $BUILDER says '$got', not $ZIG_VERSION" >&2; exit 1; }

SRC="$(sh "$HERE/fetch-zig-src.sh")"
sh "$SHIPYARD_SCRIPTS/apply_patches.sh" "$SRC" "$REPO_ROOT/patches" >&2
BUILD_INFO="$(build_info cross)"
LLVM="$(sh "$HERE/fetch-llvm-dev.sh" arm64)"
LIBCXX_FROM="$LLVM"
[ -f "$LIBCXX_FROM/lib/x86_64-apple-darwin/libc++.a" ] && [ -d "$LIBCXX_FROM/include/c++/v1" ] \
  || { echo "FATAL: $LIBCXX_FROM has no x86_64 libc++.a and include/c++/v1" >&2; exit 1; }
CL="$(sh "$SHIPYARD_SCRIPTS/fetch_clang22.sh" "$REPO_ROOT/components/clang")" \
  || { echo "FATAL: no clang22 $CLANG_VERSION for this host" >&2; exit 1; }
: "${LIPO:=$CL/bin/llvm-lipo}"; export LIPO
RECAULK_A="$(fetch_recaulk)"
RECAULK_INCLUDE="${RECAULK_A%/lib/librecaulk.a}/include/recaulk"
SDK="$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh" --arch arm64)"

LLVM_CMAKE="$LLVM/lib/cmake/llvm/LLVMConfig.cmake"
[ -f "$LLVM_CMAKE" ] || { echo "FATAL: $LLVM has no lib/cmake/llvm/LLVMConfig.cmake" >&2; exit 1; }
LLVM_TARGETS="$(llvm_set "$LLVM_CMAKE" LLVM_TARGETS_TO_BUILD | tr ';' ' ')"
[ -n "$LLVM_TARGETS" ] || { echo "FATAL: $LLVM_CMAKE sets no LLVM_TARGETS_TO_BUILD" >&2; exit 1; }
ZLIB="$(llvm_on "$LLVM_CMAKE" LLVM_ENABLE_ZLIB)"

rm -rf "$BUILD" "$STAGE"
mkdir -p "$BUILD"
LIBC_FILE="$BUILD/libc-arm64.txt"
darwin_libc_file "$SDK" > "$LIBC_FILE"
ZIG_GLOBAL_CACHE_DIR="$BUILD/zig-global-cache"; ZIG_LOCAL_CACHE_DIR="$BUILD/zig-local-cache"
export ZIG_GLOBAL_CACHE_DIR ZIG_LOCAL_CACHE_DIR
unset SDKROOT
# platform: an explicit aarch64-macos.11.0 is not the native target, so Zig would take its own bundled libc and
#           SDKSettings.json; a libc file makes the pinned 11.3 SDK the libc installation and its SDKSettings.json
#           the recorded sdk. zig build's --libc would also reach the configurer it builds for this host, so
#           -Dcompiler-libc (PORT.md 0009) gives it to the compiler alone. No --sysroot: it would re-root
#           --search-prefix's -L under the SDK, so the SDK's usr is a search prefix of its own, for the -lz an
#           LLVM built with zlib needs
set -- "-Dcompiler-libc=$LIBC_FILE" --search-prefix "$LLVM"
[ "$ZLIB" = false ] || set -- "$@" --search-prefix "$SDK/usr"
# platform: GitHub's runners have 7 GiB or more; Zig refuses its compiler step (max_rss 8 GB) on less unless told --maxrss
# spec: PORT.md 0004-llvm-targets-x86-aarch64.patch -- the langref's examples build for wasm32, a target this LLVM lacks
(cd "$SRC" && "$BUILDER" build -Doptimize=ReleaseFast -Dtarget=aarch64-macos.11.0 -Dcpu=baseline -Denable-llvm -Dstatic-llvm \
  "$@" -Dversion-string="$ZIG_VERSION" --prefix "$STAGE" \
  --maxrss 8000000000 -Dno-langref "-Dllvm-targets=$LLVM_TARGETS" \
  -Dllvm-has-zlib="$ZLIB" -Dllvm-has-zstd="$(llvm_on "$LLVM_CMAKE" LLVM_ENABLE_ZSTD)") >&2 || exit 1

[ -f "$STAGE/bin/zig" ] && [ -d "$STAGE/lib/zig/std" ] || { echo "FATAL: zig build left no bin/zig and lib/zig/ in $STAGE" >&2; exit 1; }
lay_out_mavergreen "$STAGE/lib/mavergreen"
ln -s ../sdk10-9/SDKs "$STAGE/SDKs"
echo "$BUILD_INFO" > "$STAGE/lib/mavergreen/BUILD-INFO"

echo "build-arm64: zig $ZIG_VERSION for aarch64-macos.11.0 built by $BUILDER, staged in $(( $(date +%s) - started ))s" >&2
echo "$STAGE"
