#!/bin/sh
# platform: host-agnostic
#   usage: workflow-invariants-test.sh     reads .github/workflows/release.yml and INGREDIENTS.md, never runs them
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/.." && pwd)"
W="$ROOT/.github/workflows/release.yml"
fail() { echo "FAIL $1"; exit 1; }
[ -f "$W" ] || fail "no .github/workflows/release.yml"
job() { awk -v j="$1" '$0 == "  " j ":" { p = 1; next } p && /^  [a-z]/ { p = 0 } p' "$W"; }
jobs() { awk '/^jobs:/ { p = 1; next } p && /^  [a-z][a-z0-9_-]*:$/ { sub(/^  /, ""); sub(/:$/, ""); print }' "$W"; }
needs() { job "$1" | sed -n 's/^    needs: *//p' | tr -d '[]' | tr ',' '\n' | tr -d ' '; }
has_job() { jobs | grep -qx "$1"; }

! grep -q 'pull_request_target' "$W" || fail "pull_request_target would hand a fork PR this repo's secrets"
awk '/^permissions:/{p=1; next} p && /^[^ ]/{p=0} p' "$W" | grep -qx '  contents: read' \
  || fail "top-level permissions must be contents: read; only publish writes (the build jobs run third-party build code)"
job publish | grep -q 'contents: write' || fail "publish must declare its own contents: write"
nco="$(grep -c 'uses: actions/checkout@' "$W")"
npc="$(grep -c 'persist-credentials: false' "$W")"
[ "$nco" = "$npc" ] || fail "every checkout needs persist-credentials: false ($nco checkouts, $npc without persisted credentials)"

job collect | grep -q 'run-repo-tests.sh" --strict-host' \
  || fail "collect must run the repo tests with --strict-host: the Linux half of what modern-smoke runs (layout-test) must not pass by skipping"
for j in version-check build-host build-native build-cross collect modern-smoke on-mavericks scan publish retry required; do
  has_job "$j" || fail "release.yml has no $j job"
done

for n in on-mavericks modern-smoke scan; do
  needs publish | grep -qx "$n" || fail "publish must need $n: nothing ships that the 10.9 guest, the Apple Silicon smoke and the key scan have not passed"
done

for j in $(jobs); do
  job "$j" | grep -q 'sign_and_appcast.sh' || continue
  scanner="$(for s in $(jobs); do if job "$s" | grep -q 'uses: Mavergreen/shipyard/.github/workflows/scan-for-key.yml@'; then echo "$s"; fi; done)"
  [ -n "$scanner" ] || fail "$j signs, so a job must call scan-for-key.yml before publish"
  needs "$scanner" | grep -qx "$j" || fail "$scanner must need $j, the job that signs"
  job "$scanner" | grep -q 'if: always()' || fail "$scanner must run under always(): a run that fails after signing left logs written while the key was in use"
done

for j in $(jobs); do
  job "$j" | grep -Eq 'version\.sh|release-mode\.sh|resolve-version\.sh|release-notes\.sh|build/build-|build/package-|build/versions\.sh' || continue
  job "$j" | grep -q 'uses: actions/checkout@' || fail "$j resolves a version but checks nothing out"
  job "$j" | grep -q 'fetch-depth: 0' || fail "$j resolves a version, so its checkout needs fetch-depth: 0 (N comes from the tags)"
done

RC="$ROOT/.github/workflows/reconcile.yml"
[ -f "$RC" ] || fail "no .github/workflows/reconcile.yml"
grep -Eq '^ +dispatch-field: reconcile=true$' "$RC" \
  || fail "reconcile.yml must dispatch with dispatch-field: reconcile=true: the default, local_release=true, always cuts N+1, so a nightly dispatch after a release had landed would cut a duplicate"
awk '/^  workflow_dispatch:/{p=1} p' "$W" | grep -Eq '^      reconcile:$' \
  || fail "release.yml's workflow_dispatch must take a reconcile input, which reconcile.yml sets"
v="$(job version-check)"
printf '%s\n' "$v" | grep -q 'GH_TOKEN: \${{ github.token }}' || fail "version-check must give release-decision.sh a GH_TOKEN to read the releases"
# spec: shipyard release-decision.sh (QUEUE 230) -- one decision for push, dispatch and reconcile: a reconcile=true run
#       leaves local_release unset, so it publishes only a declared state or own code no release carries yet
printf '%s\n' "$v" | grep -q 'release-decision.sh" --product zig' \
  || fail "version-check must decide with release-decision.sh --product zig, which gates a reconcile dispatch like a push"
[ ! -f "$ROOT/.github/workflows/repackage-on-ingredient-bump.yml" ] \
  || fail "repackage-on-ingredient-bump.yml dispatches a second publisher for a pin bump the push already publishes"
printf '%s\n' "$v" | grep -q 'check-release-version.sh" --product zig --version "$full" --sha "$GITHUB_SHA"' \
  && printf '%s\n' "$v" | grep -q -- '--mode "$mode" --publishing "$rel"' \
  || fail "version-check must run check-release-version.sh on its version, mode and publish decision (check 40c)"
p="$(job publish)"
printf '%s\n' "$p" | grep -q 'product: zig' || fail "publish must pass product: zig, which publish-release.yml@v1 requires"
printf '%s\n' "$p" | grep -q 'release-mode: "${{ needs.version-check.outputs.mode }}"' \
  || fail "publish must pass version-check's mode as release-mode, so publish-release.yml re-derives the same version"
job modern-smoke | grep -qx "    if: needs.version-check.outputs.publish == 'yes'" \
  || fail "modern-smoke must run only when publish will (check 39): a run that ships nothing needs no arm64 smoke"

job build-host | grep -q 'sh build/build-host-zig.sh' || fail "build-host must build the host zig with build/build-host-zig.sh"
for j in build-native build-cross; do
  needs "$j" | grep -qx build-host || fail "$j must need build-host: it builds with build-host's zig"
done
job build-native | grep -q 'sh build/build-native.sh' || fail "build-native must build with build/build-native.sh"
job build-cross | grep -q 'sh build/build-arm64.sh' || fail "build-cross must build with build/build-arm64.sh"

ms="$(job modern-smoke)"
printf '%s\n' "$ms" | grep -Eq '^    runs-on: macos-' || fail "modern-smoke must run on a macos-* runner: the zig-cross slice is arm64"
printf '%s\n' "$ms" | grep -q 'installer -pkg "dist/zig-cross-' || fail "modern-smoke must install the run's own zig-cross pkg"
printf '%s\n' "$ms" | grep -q 'tests/smoke-cross.sh' || fail "modern-smoke must run tests/smoke-cross.sh"
printf '%s\n' "$ms" | grep -q 'ZIG="\$CROSS_PREFIX/bin/zig" sh "\$SHIPYARD_SCRIPTS/run-repo-tests.sh"' \
  || fail "modern-smoke must run the repo's tests with the installed arm64 zig: no other job runs that slice"

vm="$(job on-mavericks)"
printf '%s\n' "$vm" | grep -q 'uses: Mavergreen/mavericks-vm@v1' || fail "on-mavericks must run in Mavergreen/mavericks-vm@v1"
printf '%s\n' "$vm" | grep -q 'packages: write' || fail "on-mavericks needs packages: write to cache the mavericks-vm image"
printf '%s\n' "$vm" | grep -q 'components/longboat/version' || fail "on-mavericks must install the pinned Longboat"
printf '%s\n' "$vm" | grep -q 'longboat sdk install 10.9' || fail "on-mavericks must install sdk10-9, which the zig pkg requires"
printf '%s\n' "$vm" | grep -q 'installer -pkg "dist/zig-\$' || fail "on-mavericks must install the run's own zig pkg"
printf '%s\n' "$vm" | grep -q 'tests/smoke-native.sh "\$' || fail "on-mavericks must run tests/smoke-native.sh with the version it installed"
printf '%s\n' "$vm" | grep -q 'alarm' || fail "on-mavericks must run each compat-matrix binary under a timeout (10.9 has no timeout(1)): a deadlocked sync must not hang the job"
printf '%s\n' "$vm" | grep -q 'rm -rf compat-matrix' || fail "on-mavericks must build the matrix into a fresh directory"
printf '%s\n' "$vm" | grep -q 'printf .*ZIG_FULL_VERSION.* > VERSION' \
  || fail "on-mavericks must write VERSION before the guest: with none, build/versions.sh asks version.sh, which asks git, and the 10.9 guest has none"
printf '%s\n' "$vm" | grep -q 'components/ca-certs/version' || fail "on-mavericks must fetch the pinned ca-certs pkg"
printf '%s\n' "$vm" | grep -q 'mavericks-clang-22-native-\$' || fail "on-mavericks must fetch the pinned clang-22 native pkg, which smoke-native's uselib_clang22 links with"
printf '%s\n' "$vm" | grep -q 'installer -pkg "deps/mavericks-clang-22-native-' || fail "on-mavericks must install clang22 in the guest"
printf '%s\n' "$vm" | grep -q 'SMOKE_NO_SKIP=1' || fail "on-mavericks must run smoke-native with SMOKE_NO_SKIP=1: a case that skips in the guest tested nothing"
zig_at="$(printf '%s\n' "$vm" | grep -n 'installer -pkg "dist/zig-\$' | head -n 1 | cut -d: -f1)"
cacerts_at="$(printf '%s\n' "$vm" | grep -n 'installer -pkg "deps/ca-certs-' | head -n 1 | cut -d: -f1)"
present_at="$(printf '%s\n' "$vm" | grep -n 'ZIG_SMOKE_CA_CERTS=present SMOKE_NO_SKIP=1 sh tests/smoke-native.sh "\$ZIG_FULL_VERSION"' | head -n 1 | cut -d: -f1)"
table_at="$(printf '%s\n' "$vm" | grep -n 'ZIG=/usr/local/mavergreen/zig/bin/zig sh tests/trust-consumer-test.sh' | head -n 1 | cut -d: -f1)"
matrix_at="$(printf '%s\n' "$vm" | grep -n 'sh tests/compat-matrix.sh /usr/local/mavergreen/zig/bin/zig compat-matrix' | head -n 1 | cut -d: -f1)"
[ -n "$cacerts_at" ] && [ -n "$zig_at" ] && [ "$cacerts_at" -lt "$zig_at" ] \
  || fail "on-mavericks must install ca-certs before zig: the zig pkgs --requires ca-certs, so it installs first"
! printf '%s\n' "$vm" | grep -q 'ZIG_SMOKE_CA_CERTS=absent' \
  || fail "on-mavericks must not smoke without ca-certs: zig requires it, so 'absent' cannot be installed and the case would test nothing"
[ -n "$present_at" ] && [ "$zig_at" -lt "$present_at" ] \
  || fail "on-mavericks must run ZIG_SMOKE_CA_CERTS=present SMOKE_NO_SKIP=1 tests/smoke-native.sh with every case, after the zig install"
[ -n "$table_at" ] && [ "$zig_at" -lt "$table_at" ] \
  || fail "on-mavericks must run the installed zig through tests/trust-consumer-test.sh, after the zig install: the table proves the store the guest really has"
printf '%s\n' "$vm" | grep -A1 'ZIG=/usr/local/mavergreen/zig/bin/zig sh tests/trust-consumer-test.sh' | grep -q '77' \
  || fail "on-mavericks must treat tests/trust-consumer-test.sh exit 77 as a failure: a skipped table proves nothing"
[ -n "$matrix_at" ] && [ "$cacerts_at" -lt "$matrix_at" ] \
  || fail "on-mavericks must run the matrix after ca-certs is installed (its http program needs ca-certs on 10.9)"
printf '%s\n' "$ms" | grep -q 'components/ca-certs/version' \
  || fail "modern-smoke must fetch the pinned ca-certs pkg: the zig-cross pkg --requires ca-certs, so it installs first"
mcacerts_at="$(printf '%s\n' "$ms" | grep -n 'installer -pkg "\$ca_pkg"\|installer -pkg .*ca-certs' | head -n 1 | cut -d: -f1)"
mcross_at="$(printf '%s\n' "$ms" | grep -n 'installer -pkg "dist/zig-cross-' | head -n 1 | cut -d: -f1)"
[ -n "$mcacerts_at" ] && [ -n "$mcross_at" ] && [ "$mcacerts_at" -lt "$mcross_at" ] \
  || fail "modern-smoke must install ca-certs before zig-cross: the zig-cross pkg --requires ca-certs, so it installs first"
printf '%s\n' "$ms" | grep -q 'ZIG="\$CROSS_PREFIX/bin/zig" sh tests/trust-consumer-test.sh' \
  || fail "modern-smoke must run tests/trust-consumer-test.sh with the installed arm64 zig: the table proves it on the arm64 slice"
printf '%s\n' "$ms" | grep -A2 'tests/trust-consumer-test.sh' | grep -q '77' \
  || fail "modern-smoke must treat tests/trust-consumer-test.sh exit 77 as a failure: a skipped table proves nothing"
c="$(job collect)"
printf '%s\n' "$c" | grep -q 'name: host-zig' \
  || fail "collect must download the host-zig artifact: trust-std-test.sh needs a zig, and without one it skips and --strict-host fails"
printf '%s\n' "$c" | grep -q 'ZIG="\$RUNNER_TEMP/host-zig/bin/zig" sh "\$SHIPYARD_SCRIPTS/run-repo-tests.sh" --strict-host' \
  || fail "collect must run run-repo-tests.sh --strict-host with ZIG= set to the host zig: trust-std-test.sh skips without it, and --strict-host fails a skip"
printf '%s\n' "$vm" | grep -q 'run-repo-tests.sh' || fail "on-mavericks must run the repo's tests in the guest"

r="$(job required)"
printf '%s\n' "$r" | grep -qx '    name: required (release)' || fail "the gate job must be named 'required (release)'"
printf '%s\n' "$r" | grep -qx '    if: always()' || fail "the gate job must run under always()"
printf '%s\n' "$r" | grep -q 'uses: Mavergreen/shipyard/.github/actions/required-gate@v1' || fail "the gate job must use shipyard's required-gate action"
for j in $(jobs); do
  [ "$j" = required ] && continue
  needs required | grep -qx "$j" || fail "required must need every other job; it misses $j"
done
job retry | grep -q 'uses: Mavergreen/shipyard/.github/workflows/retry-release.yml@v1' || fail "retry must call retry-release.yml"
needs retry | grep -qx publish || fail "retry must need publish"

for j in $(jobs); do
  job "$j" | grep -Eq '^    runs-on: macos-' || continue
  [ "$j" = modern-smoke ] || fail "$j runs on macOS; only modern-smoke may, since every build and packaging step runs on Linux"
  grep -q "^- macos-runner:release.yml:$j: " "$ROOT/INGREDIENTS.md" \
    || fail "$j runs on macOS, so INGREDIENTS.md must declare '- macos-runner:release.yml:$j: <reason, exit>'"
done
grep -q '^- arm64:usr/local/mavergreen/zig-cross/\*: ' "$ROOT/INGREDIENTS.md" \
  || fail "INGREDIENTS.md must declare zig-cross's arm64 slice, which modern-smoke runs"
echo "OK workflow-invariants-test"
