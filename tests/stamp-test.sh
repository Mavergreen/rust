#!/bin/sh
# platform: host-agnostic
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/.." && pwd)"
TARGET_TRIPLE=x86_64-apple-darwin; MACOS_MIN=10.9; REPO_ROOT="$ROOT"
RUST_VERSION=1.95.0; RECAULK_VERSION=20261012.1; MAKE_VERSION=4.4.1-mavericks.1; CLANG_PIN_FILE="$ROOT/components/clang22/version"
OPENSSL35_VERSION=3.5.10-mavericks.8
export TARGET_TRIPLE MACOS_MIN REPO_ROOT RUST_VERSION RECAULK_VERSION MAKE_VERSION CLANG_PIN_FILE OPENSSL35_VERSION
. "$ROOT/build/lib-rust.sh"
t="$(mktemp -d "${TMPDIR:-/tmp}/stamp.XXXXXX")"; trap 'rm -rf "$t"' EXIT
fail() { echo "FAIL $1"; exit 1; }
! stage_is_current "$t/none.stamp" native || fail "no stamp means the stage is not current (a failure after x.py leaves one that looks complete)"
stage_stamp native > "$t/s.stamp"
stage_is_current "$t/s.stamp" native || fail "a stamp written now must read as current"
! stage_is_current "$t/s.stamp" cross || fail "a native stamp must not vouch for the cross stage"
( RECAULK_VERSION=20261013.1; ! stage_is_current "$t/s.stamp" native ) \
  || fail "bumping a pin must invalidate the stage (else build-info claims the new pin over an old build)"
( RUST_VERSION=1.96.0; ! stage_is_current "$t/s.stamp" native ) || fail "bumping Rust must invalidate the stage"
grep -q "lib-rust.sh" "$t/s.stamp" || fail "the stamp must cover the recipe (lib-rust.sh), whose post-x.py steps shape the stage"
for p in "$ROOT"/patches/*.patch; do
  [ -f "$p" ] || fail "patches/ holds no *.patch for the stamp to cover"
  grep -q " patches/${p##*/}\$" "$t/s.stamp" || fail "the stamp must cover patches/${p##*/}, which changes the source x.py builds"
done
! grep -q "polyfill-" "$t/s.stamp" || fail "the stamp must not list the retired polyfill-*.c (Recaulk carries those back-fills)"
grep -qx "recaulk=20261012.1" "$t/s.stamp" || fail "the stamp must record the Recaulk pin"
grep -qx "make=4.4.1-mavericks.1" "$t/s.stamp" || fail "the stamp must record the make pin"
( MAKE_VERSION=4.4.1-mavericks.2; ! stage_is_current "$t/s.stamp" native ) \
  || fail "bumping make must invalidate the stage (it builds cargo's vendored OpenSSL)"
grep -qx "openssl35=3.5.10-mavericks.8" "$t/s.stamp" || fail "the stamp must record the openssl35 pin"
( OPENSSL35_VERSION=3.5.10-mavericks.9; ! stage_is_current "$t/s.stamp" native ) \
  || fail "bumping openssl35 must invalidate the stage (cargo is built against its headers)"
mkdir -p "$t/nosha"
for b in awk tr python3; do ln -s "$(command -v "$b")" "$t/nosha/$b"; done
cat > "$t/nosha/sha256sum" <<'EOF'
#!/bin/sh
exec python3 -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest() + "  " + sys.argv[1])' "$1"
EOF
chmod +x "$t/nosha/sha256sum"
( PATH="$t/nosha"; stage_stamp native ) > "$t/n.stamp" 2> "$t/n.err" || { cat "$t/n.err"; fail "stage_stamp must work with sha256sum where there is no shasum"; }
cmp -s "$t/s.stamp" "$t/n.stamp" || { diff "$t/s.stamp" "$t/n.stamp" || :; fail "sha256sum and shasum -a 256 must give the same stamp"; }
echo "OK stamp-test"
