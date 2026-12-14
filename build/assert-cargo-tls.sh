#!/bin/sh
# platform: host-agnostic
#   usage: assert-cargo-tls.sh <cargo>
#          Fails unless the 10.9 cargo verifies TLS only through openssl35: it loads @rpath/libssl.3.dylib
#          and @rpath/libcrypto.3.dylib through the one relative rpath into deps/openssl35, and has no
#          absolute rpath, no 10.9 libcurl, no SecureTransport TLS import and no OpenSSL of its own.
# spec: INGREDIENTS.md "Trust"
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/versions.sh"; . "$HERE/lib-rust.sh"; macho_tools
C="${1:?usage: assert-cargo-tls.sh <cargo>}"
bad=0
no() { echo "FAIL $C: $1" >&2; bad=1; }
libs="$("$OTOOL" -L "$C" | tail -n +2 | awk '{print $1}')"
for l in @rpath/libssl.3.dylib @rpath/libcrypto.3.dylib; do
  printf '%s\n' "$libs" | grep -qx "$l" || no "does not load $l (openssl35's)"
done
! printf '%s\n' "$libs" | grep -q 'libcurl' || no "loads $(printf '%s\n' "$libs" | grep libcurl), whose TLS is SecureTransport"
rp="$("$OTOOL" -l "$C" | awk '/LC_RPATH/{r=1} r&&/ path /{print $2; r=0}')"
printf '%s\n' "$rp" | grep -qx "$OPENSSL35_RPATH" \
  || no "has no LC_RPATH $OPENSSL35_RPATH, so dyld cannot find openssl35's @rpath libraries"
abs="$(printf '%s\n' "$rp" | grep '^/' || :)"
[ -z "$abs" ] || no "has an absolute rpath ($(printf '%s ' $abs)), which neither the standalone archive nor the pkg audit accepts"
st="$("$NM" -u "$C" | sed 's/^ *U //' | grep -E '^_SSL(Handshake|CreateContext|NewContext|SetIOFuncs|Read|Write)$' || :)"
[ -z "$st" ] || no "imports SecureTransport TLS: $(printf '%s ' $st)"
own="$("$STRINGS" "$C" | grep -E '^OpenSSL [0-9]+\.[0-9]+\.[0-9]+' | head -n 1 || :)"
[ -z "$own" ] || no "carries an OpenSSL of its own ($own)"
[ "$bad" = 0 ] || exit 1
echo "cargo-tls: $C verifies through openssl35 ($OPENSSL35_RPATH), with no SecureTransport TLS and no OpenSSL of its own"
