#!/bin/sh
# platform: macOS-only -- ca-certs installs the consumer table only on a Mac
#   usage: ZIG=<zig> [ZIG_LIB_DIR=<lib>] trust-consumer-test.sh [TRUST_CASES]
#          std's TLS client against ca-certs' consumer table (CONSUMER.md), through
#          tests/fixtures/trust_probe.zig (built once with ZIG; ZIG_LIB_DIR, when set, is passed as
#          --zig-lib-dir) and trust_flight.zig's in-memory flight. TRUST_CASES is the table (default:
#          the installed /usr/local/mavergreen/ca-certs/share/ca-certs/trust-cases). SKIP (77) when ZIG
#          is unset, or off Darwin when there is no table; on Darwin, where the zig pkgs require
#          ca-certs, no table fails. On Linux it runs by hand, with TRUST_CASES naming a ca-certs
#          checkout's tests/trust-cases; its Darwin-only rows print "not run".
#          Each consumer/*/ row loads a copy of its outputs/ ($STORE, mode 000 for unreadable=outputs,
#          which is not run as root) and verifies chain.pem for trust-case.test: every row gives its
#          verdict and its expect-stderr, and at least 17 run. Then its own rows. Every row and check
#          runs: each that fails prints its FAIL line, and the test exits 1 at the end.
#            - the pin check, on .self_signed: 041's leaf is denied; r1 itself is accepted, and denied
#              by 043's store; 050's broken store refuses it, with one line naming $STORE/format;
#            - a missing, unparseable or directory anchor file is a broken store, naming the file; a
#              store directory that cannot be opened is one too, naming its format (on Linux, 055's
#              mode 000 directory still opens, O_PATH, and the read of format fails instead);
#            - format 2: a tbs-sha256 line naming 041's leaf denies it; in a format-1 store it is
#              malformed, so the store is broken;
#            - uid/<uid>/current wins over system/current, and system/current serves without it;
#              no var/trust is absent, silently; an unreadable var/trust is a broken store;
#            - Darwin only: ca-certs must be installed (the zig pkgs require it), so no
#              /usr/local/mavergreen/ca-certs/var/trust, or a dangling one, fails; the process's own
#              store is compiled with at least 100 anchors, silently, and .self_signed accepts r1 under
#              it; rescanning with no var/trust says ca-certs is not installed, once, and trusts the
#              keychains.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
fail() { echo "FAIL trust-consumer-test: $1"; exit 1; }
failed=0
bad() { echo "FAIL trust-consumer-test: $1"; failed=$((failed + 1)); }
skip() { echo "SKIP trust-consumer-test: $1"; exit 77; }
[ -n "${ZIG:-}" ] || skip "ZIG names no zig"
TC="${1:-/usr/local/mavergreen/ca-certs/share/ca-certs/trust-cases}"
if [ ! -d "$TC/consumer" ]; then
  [ "$(uname -s)" != Darwin ] || fail "no consumer table at $TC: the zig pkgs require ca-certs"
  skip "no consumer table at $TC"
fi
TC="$(cd "$TC" && pwd -P)"

W="$(mktemp -d "${TMPDIR:-/tmp}/trust-consumer-test.XXXXXX")"
cleanup() { chmod -R u+rwx "$W" 2> /dev/null || :; rm -rf "$W"; }
trap cleanup EXIT
W="$(cd "$W" && pwd -P)"
ZIG_GLOBAL_CACHE_DIR="$W/gcache"; ZIG_LOCAL_CACHE_DIR="$W/lcache"; export ZIG_GLOBAL_CACHE_DIR ZIG_LOCAL_CACHE_DIR
mkdir -p "$W/src" "$W/stores" "$W/none" || fail "cannot create $W"
cp "$HERE/fixtures/trust_probe.zig" "$HERE/fixtures/trust_flight.zig" "$W/src/" || fail "cannot copy the probe's sources"
cp -R "$HERE/fixtures/trust-certs" "$W/src/" || fail "cannot copy trust-certs"
(cd "$W/src" && "$ZIG" build-exe ${ZIG_LIB_DIR:+--zig-lib-dir "$ZIG_LIB_DIR"} -femit-bin="$W/probe" trust_probe.zig) > "$W/log" 2>&1 \
  || fail "trust_probe.zig does not build: $(cat "$W/log")"

n=0
store() { # OUTPUTS: a fresh copy of OUTPUTS; sets STORE
  n=$((n + 1))
  cp -R "$1" "$W/stores/$n" || fail "cannot copy $1"
  STORE="$W/stores/$n"
}
run() { # ARGS...: the probe's verdict in $GOT, its stderr in $W/err; exit 0 for accept or info, 1 for refuse
  rc=0; GOT="$("$W/probe" "$@" 2> "$W/err")" || rc=$?
  probe_failed=""
  case "$rc:$GOT" in
    0:accept | 0:absent | "0:compiled "* | "0:tbs-sha256 "* | "1:refuse "*) ;;
    *) probe_failed="the probe failed ($*): exit $rc, '$GOT': $(cat "$W/err")" ;;
  esac
}
want() { # LABEL VERDICT STDERR(empty|contains:TEXT): VERDICT is the first two words of $GOT; a mismatch is bad
  [ -z "$probe_failed" ] || { bad "$1: $probe_failed"; return 0; }
  got="$(echo "$GOT" | cut -d' ' -f1-2)"
  [ "$got" = "$2" ] || { bad "$1: '$GOT', not '$2' (stderr: $(cat "$W/err"))"; return 0; }
  case "$3" in
    empty) [ ! -s "$W/err" ] || { bad "$1: expected no stderr, got: $(cat "$W/err")"; return 0; } ;;
    contains:*)
      [ "$(wc -l < "$W/err" | tr -d ' ')" = 1 ] || { bad "$1: expected one stderr line, got: $(cat "$W/err")"; return 0; }
      grep -qF "${3#contains:}" "$W/err" || { bad "$1: stderr does not contain '${3#contains:}': $(cat "$W/err")"; return 0; } ;;
    *) bad "$1: unknown expect-stderr '$3'"; return 0 ;;
  esac
  echo "ok: $1"
}
key() { sed -n "s/^$2=//p" "$1/case" | head -n 1; }

ran=0; skipped=""
for d in "$TC"/consumer/*/; do
  d="${d%/}"; name="$(basename "$d")"
  exp="$(key "$d" expect)"; [ "$exp" = accept ] || exp="refuse $(key "$d" reason)"
  es="$(key "$d" expect-stderr)"
  store "$d/outputs"
  if [ "$(key "$d" unreadable)" = outputs ]; then
    [ "$(id -u)" != 0 ] || { echo "not run (root): $name"; skipped="$skipped $name"; continue; }
    chmod 000 "$STORE"
  fi
  run store "$STORE" "$d/chain.pem"
  chmod 755 "$STORE"
  want "$name" "$exp" "$(echo "$es" | sed "s|\\\$STORE|$STORE|")"
  ran=$((ran + 1))
done
[ "$ran" -ge 17 ] || bad "only $ran consumer cases ran${skipped:+ (${skipped# }: needs a non-root user)}"

K="$TC/consumer"
C001="$K/001-bundle-root-accepts"
store "$K/041-denied-leaf/outputs"
run store "$STORE" "$K/041-denied-leaf/chain.pem" --self-signed
want "pin check: .self_signed on 041's denied leaf is refused" "refuse denied" empty
store "$C001/outputs"
run store "$STORE" "$TC/certs/r1.pem" --self-signed --no-host
want "self-signed control: r1 under 001's store is accepted" accept empty
store "$K/043-denied-root/outputs"
run store "$STORE" "$TC/certs/r1.pem" --self-signed --no-host
want "self-signed control: r1 under 043's store, which denies it, is refused" "refuse denied" empty
store "$K/050-unknown-format/outputs"
run store "$STORE" "$C001/chain.pem" --self-signed
want "self-signed, broken store: nothing is trusted" "refuse store-broken" "contains:$STORE/format"

for f in bundle-anchors.pem keychain-anchors.pem; do
  store "$C001/outputs"; rm "$STORE/$f"
  run store "$STORE" "$C001/chain.pem"
  want "a missing $f is a broken store" "refuse store-broken" "contains:$STORE/$f"
done
store "$C001/outputs"
printf '%s\n' '-----BEGIN CERTIFICATE-----' 'bm90IGEgY2VydGlmaWNhdGUK' '-----END CERTIFICATE-----' >> "$STORE/bundle-anchors.pem"
run store "$STORE" "$C001/chain.pem"
want "an unparseable block in bundle-anchors.pem is a broken store" "refuse store-broken" "contains:$STORE/bundle-anchors.pem"
store "$C001/outputs"; rm "$STORE/bundle-anchors.pem"; mkdir "$STORE/bundle-anchors.pem"
run store "$STORE" "$C001/chain.pem"
want "an anchor file that is a directory is a broken store" "refuse store-broken" "contains:$STORE/bundle-anchors.pem"

run store "$W/none/store" "$C001/chain.pem"
want "a store directory that cannot be opened is a broken store" "refuse store-broken" "contains:$W/none/store/format"

run tbs-sha256 "$K/041-denied-leaf/chain.pem"
[ -z "$probe_failed" ] || bad "the tbs-sha256 line of 041's leaf: $probe_failed"
tbs_line="$GOT"
store "$C001/outputs"; echo 'mavergreen-trust 2' > "$STORE/format"; echo "$tbs_line" > "$STORE/deny"
run store "$STORE" "$K/041-denied-leaf/chain.pem"
want "format 2: a tbs-sha256 line denies 041's leaf" "refuse denied" empty
store "$C001/outputs"; echo "$tbs_line" > "$STORE/deny"
run store "$STORE" "$K/041-denied-leaf/chain.pem"
want "format 1: a tbs-sha256 line is malformed, so the store is broken" "refuse store-broken" "contains:$STORE/deny"

T="$W/root/var/trust"
mkdir -p "$T/system" "$T/uid/$(id -u)"
store "$C001/outputs"; ln -s "$STORE" "$T/system/current"
store "$K/031-empty-keychain-anchors/outputs"; ln -s "$STORE" "$T/uid/$(id -u)/current"
run root "$T" "$(id -u)" "$C001/chain.pem"
want "the uid's build wins over the system's" "refuse untrusted" empty
rm -rf "$T/uid"
run root "$T" "$(id -u)" "$C001/chain.pem"
want "the system's build serves a uid with none" accept empty
run root "$W/none/var/trust" "$(id -u)" "$C001/chain.pem"
want "no var/trust is absent, silently" absent empty
if [ "$(id -u)" = 0 ]; then
  echo "not run (root): an unreadable var/trust is a broken store"
else
  U="$W/unreadable/var/trust"
  mkdir -p "$U/system"; store "$C001/outputs"; ln -s "$STORE" "$U/system/current"
  chmod 000 "$U"
  run root "$U" "$(id -u)" "$C001/chain.pem"
  chmod 755 "$U"
  want "an unreadable var/trust is a broken store" "refuse store-broken" "contains:$U"
fi

if [ "$(uname -s)" != Darwin ]; then
  echo "not run (Darwin only): rescanning with no var/trust trusts the keychains, saying so once"
  echo "not run (Darwin only): the installed store is compiled, with at least 100 anchors"
  echo "not run (Darwin only): .self_signed accepts r1 under the installed store"
else
  I=/usr/local/mavergreen/ca-certs/var/trust
  if [ ! -e "$I" ]; then
    bad "no installed ca-certs at $I (missing, or a dangling symlink): the zig pkgs require ca-certs"
  else
    run installed
    set -- $GOT
    if [ -n "$probe_failed" ]; then bad "the installed store: $probe_failed"
    elif [ "${1:-}" != compiled ] || ! { [ -n "${2:-}" ] && [ -z "$(echo "$2" | tr -d 0-9)" ] && [ "$2" -ge 100 ]; }; then
      bad "the installed store: '$GOT', not compiled with at least 100 anchors (stderr: $(cat "$W/err"))"
    elif [ -s "$W/err" ]; then bad "the installed store: expected no stderr, got: $(cat "$W/err")"
    else echo "ok: the installed store is compiled, with $2 anchors"
    fi
  fi
  run process-self-signed "$TC/certs/r1.pem"
  want ".self_signed accepts r1 under the installed store" accept empty
  run rescan-at "$W/none/var/trust" "$C001/chain.pem"
  want "rescanning with no var/trust trusts the keychains, saying so once" "refuse untrusted" "contains:ca-certs is not installed"
fi

[ "$failed" -eq 0 ] || fail "$failed checks failed (each FAIL line above)"
echo "trust-consumer-test: ok ($ran table cases)"
