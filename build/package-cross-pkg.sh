#!/bin/sh
# platform: host-agnostic
#   usage: package-cross-pkg.sh     builds dist/zig-cross-<FULL>.pkg from the cross stage (build/package-lib.sh)
set -eu
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"; export REPO_ROOT
. "$REPO_ROOT/build/package-lib.sh"; package_variant cross
