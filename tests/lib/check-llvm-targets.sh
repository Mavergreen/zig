#!/bin/sh
# platform: host-agnostic
#   usage: check-llvm-targets.sh PREFIX/bin/zig hello.zig
set -eu
ZIG=$1
t="$(mktemp -d "${TMPDIR:-/tmp}/zig-targets.XXXXXX")"; trap 'rm -rf "$t"' EXIT
cp "$2" "$t/hello.zig"
fail() { echo "FAIL $1"; exit 1; }
marker="$(dirname "$ZIG")/../lib/mavergreen/LLVM-TARGETS"
# spec: PORT.md 0004 -- older releases have no marker and no RISCV backend.
targets=X86
if [ -f "$marker" ]; then
  targets="$(cat "$marker")"
  case " $targets " in *" X86 "*) : ;; *) fail "missing X86 in $marker" ;; esac
fi
check_riscv() {
  if (cd "$t" && "$ZIG" build-obj "$@" -target riscv64-linux -femit-bin=riscv.o hello.zig) > "$t/out" 2>&1; then
    case " $targets " in
      *" RISCV "*) [ -s "$t/riscv.o" ] || fail "no RISC-V object" ;;
      *) fail "unexpected RISC-V backend for $targets" ;;
    esac
  else
    case " $targets " in *" RISCV "*) fail "advertised RISC-V build failed: $(cat "$t/out")" ;; esac
    msg="$(grep 'built with LLVM targets' "$t/out" || true)"
    case "$msg" in
      *"this Zig for Mavericks was built with LLVM targets "*"; riscv64 is not one of them"*) : ;;
      *) fail "llvm_only_target_message: the refusal must name the built targets and riscv64, got: $(cat "$t/out")" ;;
    esac
    list="${msg#*built with LLVM targets }"; list="${list%%;*}"
    case " $list " in *" X86 "*) : ;; *) fail "llvm_only_target_message: the built targets must include X86, got '$list'" ;; esac
    case " $list " in *" RISCV "*) fail "llvm_only_target_message: RISCV cannot be both built and refused ('$list')" ;; esac
  fi
}
case " $targets " in *" RISCV "*) : ;; *) check_riscv ;; esac
check_riscv -fllvm -OReleaseSmall
(cd "$t" && "$ZIG" build-obj -fllvm -target x86_64-macos -OReleaseSmall -femit-bin=x86.o hello.zig) \
  || fail "llvm_built_target: an x86_64 target must build through LLVM"
[ -s "$t/x86.o" ] || fail "llvm_built_target: no object for x86_64-macos"
echo "OK llvm-targets-test"
