#!/bin/sh
# platform: host-agnostic -- fetches and lays out files; runs nothing built for macOS
#   usage: . tests/lib/sdk-layout.sh     needs ROOT (the repo) and build/versions.sh already sourced.
#          staged_sdk10_9 [json]     prints shipyard's pinned 10.9 SDK (json: the sibling with SDKSettings.json).
#          staged_sdk10_9_beside DIR [json]     lays out DIR/sdk10-9/SDKs/MacOSX10.9.sdk -> that SDK, unless DIR
#            has one, for what is laid out in DIR beside it (a zig, clang22-cross) whose SDKs -> ../sdk10-9/SDKs.
#          fetched_clang22_cross DIR     unpacks clang22-cross at components/clang/version into
#            DIR/clang22-cross, lays out its sibling sdk10-9, and prints DIR/clang22-cross.

staged_sdk10_9() {
  . "$ROOT/build/msc.sh"
  if [ "${1:-}" = json ]; then
    MAVERICKS_SDK_SETTINGS_JSON=1 sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh" --arch x86_64
  else
    sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh" --arch x86_64
  fi
}

staged_sdk10_9_beside() {
  [ -e "$1/sdk10-9/SDKs/MacOSX10.9.sdk" ] && return 0
  _sdk="$(staged_sdk10_9 "${2:-}")" || { echo "FATAL: no pinned Mac OS X 10.9 SDK" >&2; return 1; }
  mkdir -p "$1/sdk10-9/SDKs"
  ln -s "$_sdk" "$1/sdk10-9/SDKs/MacOSX10.9.sdk"
}

fetched_clang22_cross() {
  . "$ROOT/build/msc.sh"
  # spec: github.com/Mavergreen/clang-22 releases -- the pkgs are mavericks-clang-22-{native,cross}-<version>.pkg
  sh "$SHIPYARD_SCRIPTS/fetch_product_pkg.sh" --asset "mavericks-clang-22-cross-$CLANG_VERSION.pkg" \
    clang22-cross "$CLANG_VERSION" "$1/clang22-cross" >&2 || return 1
  # spec: github.com/Mavergreen/clang-22 releases -- clang22-cross's SDKs -> ../sdk10-9/SDKs, its sibling
  staged_sdk10_9_beside "$1" || return 1
  echo "$1/clang22-cross"
}
