#!/bin/sh
# platform: host-agnostic
# spec: tests/llvm-targets-test.sh -- check both shapes of the supplemental LLVM archive.
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
t="$(mktemp -d "${TMPDIR:-/tmp}/zig-backends.XXXXXX")"; trap 'rm -rf "$t"' EXIT
cd "$t"
mkdir -p bin lib/mavergreen
cat > bin/zig <<'TOOL'
#!/bin/sh
case "$*" in
  *riscv64-linux*)
    if [ "$BACKEND" = default_bug ]; then
      case "$*" in *-fllvm*) BACKEND=no ;; *) BACKEND=yes ;; esac
    fi
    case "$BACKEND" in
      yes) echo object > riscv.o ;;
      no) echo 'this Zig for Mavericks was built with LLVM targets X86 AArch64; riscv64 is not one of them' >&2; exit 1 ;;
      *) echo unrelated >&2; exit 1 ;;
    esac ;;
  *x86_64-macos*) echo object > x86.o ;;
  *) exit 1 ;;
esac
TOOL
chmod +x bin/zig
probe() { BACKEND=$1 sh "$here/lib/check-llvm-targets.sh" "$t/bin/zig" "$here/fixtures/hello.zig"; }
refuse() { if probe "$1" >log 2>&1; then echo "accepted wrong backend $1"; exit 1; fi; }
probe no
refuse yes
refuse default_bug
refuse error
. "$here/../build/lib-zig.sh"
LLVM=$t/dev
LIBCXX_FROM=$t/arm
RECAULK_A=$t/librecaulk.a
RECAULK_INCLUDE=$t/recaulk
mkdir -p "$LLVM/lib/cmake/llvm" "$LIBCXX_FROM/lib/x86_64-apple-darwin" "$LIBCXX_FROM/include/c++/v1" "$RECAULK_INCLUDE"
touch "$RECAULK_A" "$LIBCXX_FROM/lib/x86_64-apple-darwin/libc++.a"
echo 'set(LLVM_TARGETS_TO_BUILD X86;AArch64;RISCV)' > "$LLVM/lib/cmake/llvm/LLVMConfig.cmake"
lay_out_mavergreen "$t/lib/mavergreen"
grep -qx 'X86 AArch64 RISCV' lib/mavergreen/LLVM-TARGETS
probe yes
refuse no
refuse error
echo 'X86 AArch64' > lib/mavergreen/LLVM-TARGETS
probe no
refuse yes
echo 'PASS: full and restricted LLVM targets'
