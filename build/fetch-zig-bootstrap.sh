#!/bin/sh
# platform: host-agnostic
#   usage: fetch-zig-bootstrap.sh     prints the directory holding the zig executable of upstream's own Zig $ZIG_VERSION for x86_64 Linux, unpacked fresh
#          under $WORK (WORK_ROOT/work-src when ZIG_VARIANT is unset) as zig-bootstrap/, verified against the shasum
#          in ziglang.org's index.json. It builds the patched x86_64-linux host zig (build-host-zig.sh on Linux) and
#          nothing it builds ships. ZIG_INDEX_URL and ZIG_DOWNLOAD_BASE are as for fetch-zig-src.sh.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/versions.sh"; . "$HERE/msc.sh"; . "$SHIPYARD_SCRIPTS/mavericks_fetch.sh"; . "$HERE/lib-zig.sh"
: "${WORK:=$WORK_ROOT/work-src}"
INDEX_URL="${ZIG_INDEX_URL:-https://ziglang.org/download/index.json}"
BASE="${ZIG_DOWNLOAD_BASE:-https://ziglang.org/download}"
KEY=x86_64-linux
CACHE="$WORK/zig-bootstrap-dl"; OUT="$WORK/zig-bootstrap"
mkdir -p "$CACHE"
shipyard_curl --quiet "$INDEX_URL" "$CACHE/index.json" \
  || { echo "FATAL: could not fetch $INDEX_URL" >&2; exit 1; }
want="$(zig_index_field "$ZIG_VERSION" "$KEY" shasum < "$CACHE/index.json")" || want=""
case "$want" in
  *[!0-9a-f]*|'') echo "FATAL: no $KEY shasum for Zig $ZIG_VERSION in $INDEX_URL" >&2; exit 1 ;;
esac
[ "${#want}" -eq 64 ] || { echo "FATAL: no $KEY shasum for Zig $ZIG_VERSION in $INDEX_URL" >&2; exit 1; }
# spec: ziglang.org/download -- since 0.14.1 a binary tarball is zig-<arch>-<os>-<version>.tar.xz, one top directory of that name
dir="zig-$KEY-$ZIG_VERSION"; name="$dir.tar.xz"
shipyard_fetch_verified "$BASE/$ZIG_VERSION/$name" "$want" "$CACHE" "$name" \
  || { echo "FATAL: $BASE/$ZIG_VERSION/$name did not verify against $INDEX_URL" >&2; exit 1; }
rm -rf "$OUT" "$WORK/$dir"
tar -xf "$CACHE/$name" -C "$WORK"
[ -f "$WORK/$dir/zig" ] || { echo "FATAL: $name holds no $dir/zig" >&2; exit 1; }
mv "$WORK/$dir" "$OUT"
echo "$OUT"
