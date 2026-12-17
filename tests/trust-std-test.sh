#!/bin/sh
# platform: host-agnostic
#   usage: ZIG=<zig> [ZIG_LIB_DIR=<lib>] trust-std-test.sh
#          Runs zig test tests/fixtures/trust_std_test.zig, which drives std's TLS client through the in-memory
#          flight in trust_flight.zig with the case certificates in trust-certs/ and trust-extra/. ZIG_LIB_DIR,
#          when set, is passed as --zig-lib-dir (a patched std on a host with no Mavergreen zig). Copies the
#          host's OS CA bundle beside the test as os-bundle.pem when one exists. Every test in TESTS must
#          pass; offmac_* tests may skip on Darwin and nowhere else, os_bundle_loads wherever there is no
#          OS bundle, and *_unreadable_is_broken only as root. SKIP (77) when ZIG is unset.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
[ -n "${ZIG:-}" ] || { echo "SKIP trust-std-test: ZIG names no zig"; exit 77; }
T="$(mktemp -d "${TMPDIR:-/tmp}/trust-std-test.XXXXXX")"; trap 'rm -rf "$T"' EXIT
ZIG_GLOBAL_CACHE_DIR="$T/gcache"; ZIG_LOCAL_CACHE_DIR="$T/lcache"; export ZIG_GLOBAL_CACHE_DIR ZIG_LOCAL_CACHE_DIR
cp "$HERE/fixtures/trust_std_test.zig" "$HERE/fixtures/trust_flight.zig" "$T/"
cp -R "$HERE/fixtures/trust-certs" "$HERE/fixtures/trust-extra" "$T/"
for b in /etc/ssl/certs/ca-certificates.crt /etc/pki/tls/certs/ca-bundle.crt /etc/ssl/cert.pem; do
  if [ -f "$b" ]; then cp "$b" "$T/os-bundle.pem"; break; fi
done

TESTS="flight_calibrates bundle_root_accepts no_anchor_untrusted host_mismatch_untrusted
  format_exact_line deny_lines_accepted deny_lines_malformed anchors_union_and_text_between
  empty_anchor_files_no_anchors missing_keychain_anchors_broken missing_bundle_anchors_broken
  anchor_file_is_directory_broken garbled_der_broken truncated_der_broken missing_end_marker_broken
  bad_base64_broken trailing_bytes_after_cert_broken denied_anchor_dropped_at_load
  denied_anchor_cannot_shadow denied_anchor_reached_past_shadow ed448_anchor_skipped_store_works
  expired_anchor_skipped_not_broken unusable_but_well_formed_skipped os_bundle_loads
  broken_load_is_empty_and_refuses broken_after_deny_leaves_no_deny reload_clears_previous
  sha1_denied_anchor_dropped_at_load expired_denied_anchor_still_denied offmac_rescan_clears_compiled_fields
  out_of_memory_is_broken_with_one_line empty_is_unset system_when_no_uid_dir uid_over_system
  uid_dangling_current_is_broken absent_root root_parent_is_file_absent root_is_file_broken
  system_current_missing_broken root_unreadable_is_broken root_parent_unreadable_is_broken
  uid_dir_unreadable_is_broken build_dir_unreadable_is_broken denied_leaf_sha256 denied_intermediate_sha1
  denied_extra_after_anchor_point_accepted denied_extra_cert_outside_path_accepted denied_beats_untrusted denied_beats_host_mismatch
  broken_store_refuses_bundle caller_bundle_anchor_vetoed caller_bundle_refused_by_broken_store
  self_signed_pin_denied self_signed_accepts_undenied self_signed_refused_by_broken_store
  no_verification_unchanged offmac_caller_bundle_upstream denied_leaf_trailing_byte
  denied_intermediate_long_form_length denied_leaf_outer_sigalg_mismatch undenied_leaf_trailing_byte_refused
  upstream_store_trailing_byte_upstream_verdict strict_control_accepts long_form_length_anchor_skipped outer_sigalg_mismatch_anchor_skipped
  long_form_length_denied_anchor_denied
  denied_in_second_certificate_message_ignored format_2_accepted format_4_broken scoped_grammar scoped_identity scoped_anchor scoped_pin scoped_shadow_and_expiry tbs_line_in_format_1_broken
  tbs_lines_malformed_in_format_2 tbs_deny_refuses_reencoded_leaf tbs_deny_filters_anchor_at_load
  format_1_store_unchanged caller_bundle_reencoded_anchor_denied expired_leaf_under_unsent_denied_root_denied
  malformed_extra_accepted denied_intermediate_in_chain_denied expired_leaf_under_caller_denied_anchor_denied
  tbs_deny_refuses_trailing_byte_intermediate"
rc=0; (cd "$T" && "$ZIG" test ${ZIG_LIB_DIR:+--zig-lib-dir "$ZIG_LIB_DIR"} trust_std_test.zig) >"$T/out" 2>&1 || rc=$?
fail() { cat "$T/out"; echo "FAIL trust-std-test: $1"; exit 1; }
[ "$rc" -eq 0 ] || fail "zig test exited $rc"
grep -Eq '^(All [0-9]+ tests passed\.|[0-9]+ passed; [0-9]+ skipped; 0 failed\.)$' "$T/out" || fail "no summary with zero failed"
status() { # name: the runner's verdict on it, which may follow output the test wrote after "<name>..."
  awk -v m=".test.$1..." '
    !found { i = index($0, m); if (i) { found = 1; r = substr($0, i + length(m)); if (r ~ /^(OK|SKIP|FAIL)/) { print r; exit } } next }
    /^(OK|SKIP|FAIL \()/ { print; exit }' "$T/out"
}
for t in $TESTS; do
  s="$(status "$t")"
  case "$s:$t:$(uname -s)" in
    OK:*) echo "ok $t" ;;
    SKIP:offmac_*:Darwin) echo "skip $t (Darwin)" ;;
    SKIP:os_bundle_loads:*) echo "skip $t (no OS CA bundle)" ;;
    SKIP:*_unreadable_is_broken:*) [ "$(id -u)" -eq 0 ] || fail "$t skipped, but only root may skip it"; echo "skip $t (root reads mode 000)" ;;
    *) fail "$t must pass (got '${s:-not run}')" ;;
  esac
done
echo "OK trust-std-test"
