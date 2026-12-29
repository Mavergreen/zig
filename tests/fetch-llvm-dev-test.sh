#!/bin/sh
# platform: host-agnostic
#   usage: fetch-llvm-dev-test.sh     offline split toolchain fixture
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
t="$(mktemp -d "${TMPDIR:-/tmp}/fetch-llvm.XXXXXX")"; trap 'rm -rf "$t"' EXIT
. "$ROOT/build/msc.sh"
export MAVERICKS_WORK="$t/w"
cl="$t/clang22"
mkdir -p "$t/scripts" "$cl/bin" "$cl/include/c++/v1"
for script in "$SHIPYARD_SCRIPTS"/*; do
  [ "${script##*/}" = fetch_product_pkg.sh ] || ln -s "$script" "$t/scripts/"
done
export SHIPYARD_SCRIPTS="$t/scripts"
cat > "$t/scripts/fetch_product_pkg.sh" <<'SH'
set -eu
case "$1 $2 $3 $4" in
  "--asset mavericks-clang-22-native-$CLANG_VERSION.pkg clang22 $CLANG_VERSION") arch=x86_64 ;;
  "--asset mavericks-clang-22-cross-$CLANG_VERSION.pkg clang22-cross $CLANG_VERSION") arch=arm64 ;;
  *) exit 2 ;;
esac
[ -z "${REJECT:-}" ] || exit 1
echo "$MAVERICKS_WORK/$arch"
SH
cat > "$cl/bin/llvm-lipo" <<'SH'
case $1 in
  -info) echo "Non-fat file: $2 is architecture: $(cat "$2")" ;;
  *) [ "$2" = -thin ] && [ "$4" = -output ] || exit 1
     echo "$3 $(cat "$1")" > "$5" ;;
esac
SH
chmod +x "$cl/bin/llvm-lipo"
for arch in linux-x86_64 x86_64 arm64; do
  clang="$t/w/$arch"; llvm="$t/llvm22"; rt="$t/libcxx22/lib"
  case $arch in
    linux*) clang="$cl"; llvm="$llvm/x86_64-unknown-linux-gnu"; rt="$rt/x86_64-unknown-linux-gnu"; suffix=so.1 ;;
    *) suffix=1.dylib ;;
  esac
  mkdir -p "$llvm/lib/cmake/llvm" "$llvm/bin" "$llvm/include/llvm" "$llvm/include/llvm-c" "$rt"
  mkdir -p "$clang/lib/cmake/clang" "$clang/lib/cmake/lld" "$clang/include/clang" "$clang/include/clang-c" "$clang/include/lld"
  echo "$arch" > "$clang/lib/libclangAST.a"
  touch "$clang/lib/liblldCommon.a" "$clang/lib/libclang_rt.bad.a" "$llvm/lib/cmake/llvm/LLVMConfig.cmake"
  echo llvm > "$llvm/lib/libLLVMCore.a"
  touch "$llvm/bin/llvm-config" "$rt/libc++.$suffix" "$rt/libc++abi.$suffix"
done
echo x86_64 > "$cl/lib/libc++.a"
run() { sh "$ROOT/build/fetch-llvm-dev.sh" "$1" "$cl"; }
for arch in linux-x86_64 x86_64 arm64; do
  out="$(run "$arch")"
  grep -qx "$arch" "$out/lib/libclangAST.a"
  [ -f "$out/lib/liblldCommon.a" ] && [ -f "$out/lib/cmake/llvm/LLVMConfig.cmake" ] || exit 1
  [ ! -e "$out/lib/libclang_rt.bad.a" ] && [ ! -e "$out/lib/libc++.a" ] || exit 1
  case $arch in
    linux*) grep -qx llvm "$out/lib/libLLVMCore.a" ;;
    *) grep -qx "$arch llvm" "$out/lib/libLLVMCore.a"; [ -x "$out/bin/llvm-config" ] ;;
  esac
done
refuse() { if run "$1" >/dev/null 2>&1; then echo "unexpected success $1"; exit 1; fi; }
refuse linux-arm64
REJECT=yes; export REJECT
refuse arm64
unset REJECT
echo arm64 > "$cl/lib/libc++.a"
refuse x86_64
echo x86_64 > "$cl/lib/libc++.a"
mv "$cl/lib/liblldCommon.a" "$t/missing"
refuse linux-x86_64
echo "OK fetch-llvm-dev-test"
