#!/bin/sh
# platform: macOS-only -- runs the staged host zig's std against this Mac's keychains and a trust root it lays out
#   usage: [ZIG_LIB_DIR=<lib>] trust-test.sh     tests that the std of the zig build-host-zig.sh staged for this
#          machine (ZIG names an installed zig instead) rescans from ca-certs' compiled trust when a trust root is
#          there: the uid build over the system one, and a broken build is TrustStoreBroken with one "trusting
#          nothing" line; that with no trust root it writes one "ca-certs is not installed" line, however often it
#          rescans, and reads the keychain roots, as upstream Zig does; and that a keychain whose certificate table
#          has more slots than records yields every record (0006). Drives zig test tests/fixtures/trust_test.zig, whose roots are
#          temporary directories, never the installed ca-certs. ZIG_LIB_DIR, when set, is passed as
#          --zig-lib-dir. SKIP (77) when nothing is staged.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/.." && pwd)"
. "$ROOT/build/versions.sh"
. "$HERE/lib/staged-zig.sh"
staged_zig_init trust-test
ZIG="$(staged_zig_prefix "$T/mavergreen")"
cp "$HERE/fixtures/trust_test.zig" "$HERE/fixtures/trust_flight.zig" "$T/"
cp -R "$HERE/fixtures/trust-certs" "$T/"

TESTS="keychain_sparse_records mac_rescan_at_absent_root mac_rescan_at_absent_root_again mac_rescan_at_present_root mac_rescan_at_uid_root mac_rescan_at_broken_root"
rc=0; (cd "$T" && "$ZIG" test ${ZIG_LIB_DIR:+--zig-lib-dir "$ZIG_LIB_DIR"} trust_test.zig) >"$T/out" 2>&1 || rc=$?
if [ "$rc" -ne 0 ] || ! grep -q "^All $(echo $TESTS | wc -w | tr -d ' ') tests passed\.$" "$T/out"; then
  cat "$T/out"; echo "FAIL trust-test: zig test tests/fixtures/trust_test.zig must pass all of: $TESTS"; exit 1
fi
for t in $TESTS; do echo "ok $t"; done
n="$(grep -c 'zig: ca-certs is not installed (no ' "$T/out" || true)"
[ "$n" -eq 1 ] || { cat "$T/out"; echo "FAIL absent_root_reports_once: only the absent root may report ca-certs not installed, and once per process however often it is rescanned; got $n"; exit 1; }
echo "ok absent_root_reports_once"
n="$(grep -c '; trusting nothing' "$T/out" || true)"
[ "$n" -eq 1 ] || { cat "$T/out"; echo "FAIL broken_root_reports_once: only the broken root may report trusting nothing, once; got $n"; exit 1; }
echo "ok broken_root_reports_once"
echo "OK trust-test"
