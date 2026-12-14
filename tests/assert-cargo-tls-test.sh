#!/bin/sh
# platform: host-agnostic
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/.." && pwd)"
A="$ROOT/build/assert-cargo-tls.sh"
fail() { echo "FAIL $1"; cat "$t/out" 2>/dev/null; exit 1; }
[ -f "$A" ] || { echo "FAIL build/assert-cargo-tls.sh is missing"; exit 1; }
. "$ROOT/build/versions.sh"; . "$ROOT/build/lib-rust.sh"; . "$ROOT/tests/lib/clang22.sh"; macho_tools
t="$(cd -P "$(mktemp -d "${TMPDIR:-/tmp}/assert-cargo-tls.XXXXXX")" && pwd)"; trap 'rm -rf "$t"' EXIT

printf 'void *SSL_CTX_new(void *m) { return m; }\n' > "$t/ssl.c"
printf 'int OPENSSL_init_crypto(void) { return 1; }\n' > "$t/crypto.c"
fixture_cc -dynamiclib -install_name @rpath/libssl.3.dylib -o "$t/libssl.3.dylib" "$t/ssl.c"
fixture_cc -dynamiclib -install_name @rpath/libcrypto.3.dylib -o "$t/libcrypto.3.dylib" "$t/crypto.c"
cat > "$t/good.c" <<'C'
void *SSL_CTX_new(void *); int OPENSSL_init_crypto(void);
int main(void) { return SSL_CTX_new(0) != 0 || OPENSSL_init_crypto() != 1; }
C
cat > "$t/st.c" <<'C'
void *SSL_CTX_new(void *); int OPENSSL_init_crypto(void); int SSLHandshake(void *);
int main(void) { return SSL_CTX_new(0) != 0 || OPENSSL_init_crypto() != 1 || SSLHandshake(0); }
C
cat > "$t/own.c" <<'C'
void *SSL_CTX_new(void *); int OPENSSL_init_crypto(void);
const char *v = "OpenSSL 3.6.3 9 Jun 2026";
int main(void) { return SSL_CTX_new(0) != 0 || OPENSSL_init_crypto() != 1 || !v[0]; }
C
cat > "$t/curl.c" <<'C'
void *SSL_CTX_new(void *); int OPENSSL_init_crypto(void); void *curl_easy_init(void);
int main(void) { return SSL_CTX_new(0) != 0 || OPENSSL_init_crypto() != 1 || curl_easy_init() != 0; }
C
o35() { fixture_cc -L"$t" -lssl.3 -lcrypto.3 "$@"; }
o35 -Wl,-rpath,@executable_path/../deps/openssl35/lib -o "$t/good" "$t/good.c"
o35 -o "$t/norpath" "$t/good.c"
o35 -Wl,-rpath,@executable_path/../deps/openssl35/lib -framework Security -o "$t/st" "$t/st.c"
o35 -Wl,-rpath,@executable_path/../deps/openssl35/lib -o "$t/own" "$t/own.c"
o35 -Wl,-rpath,@executable_path/../deps/openssl35/lib -lcurl -o "$t/curl" "$t/curl.c"
fixture_cc -o "$t/none" "$t/good.c" -Wl,-undefined,dynamic_lookup
o35 -Wl,-rpath,@executable_path/../deps/openssl35/lib -Wl,-rpath,/usr/local/mavergreen/openssl35/lib -o "$t/abs" "$t/good.c"

sh "$A" "$t/good" > "$t/out" 2>&1 || fail "a cargo on openssl35 by @rpath, with its rpath, passes"
grep -q 'openssl35' "$t/out" || fail "a pass says what it checked"
refuses() {
  rc=0; sh "$A" "$t/$1" > "$t/out" 2>&1 || rc=$?
  [ "$rc" = 1 ] || fail "$1: $2 (exit $rc)"
  grep -q "$3" "$t/out" || fail "$1: the refusal names $3"
}
refuses norpath "without LC_RPATH into deps/openssl35, dyld cannot find @rpath/libssl.3.dylib on 10.9" "@executable_path/../deps/openssl35/lib"
refuses st "a SecureTransport TLS import means a path that skips ca-certs' compiled trust" "SSLHandshake"
refuses own "an OpenSSL of its own reads no compiled trust" "OpenSSL 3.6.3"
refuses curl "10.9's libcurl verifies with SecureTransport" "libcurl"
refuses none "no openssl35 libssl at all" "libssl.3.dylib"
refuses abs "an absolute rpath fails the standalone archive check and the pkg audit" "/usr/local/mavergreen/openssl35/lib"
echo "OK assert-cargo-tls-test"
