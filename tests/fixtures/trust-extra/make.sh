#!/bin/sh
# platform: host-agnostic
#   usage: sh tests/fixtures/trust-extra/make.sh [OUTDIR]
#          Regenerates the zig-only trust test certificates into OUTDIR (default: this directory) with
#          /usr/local/mavergreen/openssl35/bin/openssl: shadow-a and shadow-b, two self-signed roots with the
#          same subject and different keys; leaf-shadow-a and leaf-shadow-b, issued by them (SAN
#          DNS:trust-case.test, serverAuth); expired-root, self-signed and valid 2019-01-01 to 2020-01-01,
#          and leaf-expired-root, issued by it; ed448-root, a self-signed Ed448 root; and SUMS ("<name>
#          sha256 <hex> sha1 <hex>"). Everything but expired-root is valid 2020-01-01 to 2099-12-31. Keys are throwaway and discarded, so a rerun
#          changes every certificate and digest.
set -eu
D="$(cd "$(dirname "$0")" && pwd)"
O="${1:-$D}"
mkdir -p "$O"; O="$(cd "$O" && pwd)"
OPENSSL=/usr/local/mavergreen/openssl35/bin/openssl
K="$(mktemp -d "${TMPDIR:-/tmp}/trust-extra.XXXXXX")"; trap 'rm -rf "$K"' EXIT
V="-not_before 20200101000000Z -not_after 20991231235959Z"
SUBJ="/O=Mavergreen zig trust tests"

key() { # name algorithm
  case "$2" in
    p256) "$OPENSSL" genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$K/$1.key" ;;
    ed448) "$OPENSSL" genpkey -algorithm ED448 -out "$K/$1.key" ;;
  esac
}
root() { # name cn algorithm validity
  key "$1" "$3"
  "$OPENSSL" req -x509 -new -key "$K/$1.key" -subj "$SUBJ/CN=$2" $4 \
    -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign,cRLSign -out "$O/$1.pem"
}
leaf() { # name cn issuer
  key "$1" p256
  printf '%s\n' "basicConstraints=critical,CA:FALSE" "keyUsage=critical,digitalSignature" \
    "extendedKeyUsage=serverAuth" "subjectAltName=DNS:trust-case.test" > "$K/$1.ext"
  "$OPENSSL" req -new -key "$K/$1.key" -subj "$SUBJ/CN=$2" -out "$K/$1.csr"
  "$OPENSSL" x509 -req -in "$K/$1.csr" -CA "$O/$3.pem" -CAkey "$K/$3.key" -CAcreateserial -CAserial "$K/$3.srl" \
    $V -sha256 -extfile "$K/$1.ext" -out "$O/$1.pem" 2> /dev/null
}

root shadow-a "Shadow root" p256 "$V -sha256"
root shadow-b "Shadow root" p256 "$V -sha256"
leaf leaf-shadow-a "trust-case.test (shadow-a)" shadow-a
leaf leaf-shadow-b "trust-case.test (shadow-b)" shadow-b
root expired-root "Expired root" p256 "-not_before 20190101000000Z -not_after 20200101000000Z -sha256"
leaf leaf-expired-root "trust-case.test (expired-root)" expired-root
root ed448-root "Ed448 root" ed448 "$V"

: > "$O/SUMS"
for n in shadow-a shadow-b leaf-shadow-a leaf-shadow-b expired-root leaf-expired-root ed448-root; do
  "$OPENSSL" x509 -in "$O/$n.pem" -outform DER -out "$K/$n.der"
  printf '%s sha256 %s sha1 %s\n' "$n" \
    "$("$OPENSSL" dgst -sha256 -r "$K/$n.der" | cut -d' ' -f1)" \
    "$("$OPENSSL" dgst -sha1 -r "$K/$n.der" | cut -d' ' -f1)" >> "$O/SUMS"
done
