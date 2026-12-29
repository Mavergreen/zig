#!/bin/sh
# platform: host-agnostic
#   usage: fetch-llvm-dev.sh ARCH HOST_CLANG     print a private static search prefix
#          for Zig. HOST_CLANG comes from Shipyard's pinned fetch_clang22.sh.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
[ $# -eq 2 ] || { echo "usage: fetch-llvm-dev.sh ARCH HOST_CLANG" >&2; exit 2; }
arch=$1; host=$2
. "$HERE/versions.sh"
. "$HERE/msc.sh"
: "${WORK:=$WORK_ROOT/work-src}"
llvm="$host/../llvm22"
runtime="$host/../libcxx22/lib"
lipo="$host/bin/llvm-lipo"
case $arch in
  linux-x86_64)
    clang=$host
    llvm="$llvm/x86_64-unknown-linux-gnu"
    runtime="$runtime/x86_64-unknown-linux-gnu"
    suffix=so.1 ;;
  x86_64|arm64)
    product=clang22; flavor=native
    if [ "$arch" = arm64 ]; then product=clang22-cross; flavor=cross; fi
    clang="$(sh "$SHIPYARD_SCRIPTS/fetch_product_pkg.sh" \
      --asset "mavericks-clang-22-$flavor-$CLANG_VERSION.pkg" \
      "$product" "$CLANG_VERSION" "$WORK/clang-pkgs/$product")"
    suffix=1.dylib ;;
  *) echo "unsupported architecture $arch" >&2; exit 2 ;;
esac
# spec: tests/fetch-llvm-dev-test.sh -- Zig ships the Mavericks runtime on both hosts.
case "$("$lipo" -info "$host/lib/libc++.a")" in
  *' is architecture: x86_64') ;;
  *) echo "expected x86_64 libc++.a in $host/lib" >&2; exit 1 ;;
esac
[ -d "$host/include/c++/v1" ] || { echo "missing libc++ headers" >&2; exit 1; }
out="$WORK/zig-llvm-$arch"
rm -rf "$out"
mkdir -p "$out/bin" "$out/lib/cmake" "$out/include"
copy_llvm() {
  case $arch in
    linux-*) cp "$1" "$2" ;;
    *) "$lipo" "$1" -thin "$arch" -output "$2" ;;
  esac
}
for file in "$llvm"/lib/libLLVM*.a; do
  copy_llvm "$file" "$out/lib/${file##*/}"
done
for file in "$clang"/lib/libclang*.a "$clang"/lib/liblld*.a; do
  case ${file##*/} in libclang_rt*) continue ;; esac
  cp "$file" "$out/lib/"
done
for name in LLVMCore clangAST lldCommon; do
  [ -f "$out/lib/lib$name.a" ] || { echo "missing lib$name.a for $arch" >&2; exit 1; }
done
cp -RP "$llvm/include/llvm" "$llvm/include/llvm-c" "$clang/include/clang" "$clang/include/clang-c" "$clang/include/lld" "$out/include/"
cp -RP "$llvm/lib/cmake/llvm" "$clang/lib/cmake/clang" "$clang/lib/cmake/lld" "$out/lib/cmake/"
copy_llvm "$llvm/bin/llvm-config" "$out/bin/llvm-config"
chmod 755 "$out/bin/llvm-config"
for lib in libc++ libc++abi; do
  copy_llvm "$runtime/$lib.$suffix" "$out/lib/$lib.$suffix"
done
echo "$out"
