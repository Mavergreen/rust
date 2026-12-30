#!/bin/sh
# platform: macOS-only -- installer, pkgutil and the installed toolchain; meant for real 10.9
#   usage: check-release-on-10.9.sh <version>
#          Run ON Mac OS X 10.9 after a release: downloads and verifies rust-<version>.pkg, installs it,
#          exercises the toolchain the way a user would, uninstalls it. One PASS/FAIL line per step;
#          exit 1 if any step failed. MAVERICKS_RELEASE_BASE overrides where the pkg and SHA256SUMS
#          come from (default: the version's GitHub release), e.g. file:///path for a rehearsal.
# spec: docs/superpowers/specs/2026-09-25-rust-plan3b-release-design.md decision 4
set -u
V="${1:-}"
[ -n "$V" ] || { echo "usage: check-release-on-10.9.sh <version>   (e.g. 1.95.0-mavericks.1)" >&2; exit 2; }
os="${MAVERICKS_CHECK_OS:-$(sw_vers -productVersion 2>/dev/null)}"
case "$os" in 10.9|10.9.*) : ;; *) echo "check-release-on-10.9.sh: run this on Mac OS X 10.9 (this is $os)" >&2; exit 2 ;; esac
base="${MAVERICKS_RELEASE_BASE:-https://github.com/Mavergreen/rust/releases/download/$V}"
w="$(mktemp -d "${TMPDIR:-/tmp}/rust-release-check.XXXXXX")"
bad=0; skips=0
step() {
  name="$1"; shift
  if ( "$@" ) > "$w/$name.log" 2>&1; then echo "PASS $name"; else
    echo "FAIL $name (log: $w/$name.log)"; tail -n 20 "$w/$name.log" | sed 's/^/    /'; bad=1
  fi
}
# platform: without the Command Line Tools xcode-select has no developer directory and /usr/bin/cc is
#           10.9's stub, which exists either way
has_clt() { xcode-select -p >/dev/null 2>&1; }
# spec: INGREDIENTS.md "The default linker" -- a step that needs the Command Line Tools runs
#       only where they are installed: shipyard vision area 18 D tests the CLT path on the maintainer's
#       box, not gated, and the family VM never has them (area 18 E)
cstep() {
  if has_clt; then step "$@"; else
    echo "SKIP $1 (no Command Line Tools: covered on the maintainer's 10.9 box (area 18 D))"; skips=$((skips + 1))
  fi
}
summary() {
  _s=""; [ "$skips" = 0 ] || _s=", $skips SKIPPED for want of the Command Line Tools"
  if [ "$bad" = 0 ]; then echo "ALL PASS $V$_s"; else echo "SOME FAILED $V$_s -- fix forward in the next -mavericks.N"; return 1; fi
}
# platform: runs from a bare checkout on a 10.9 box, the family VM included, where shipyard need not
#           be installed, so it downloads with 10.9's own curl rather than shipyard_curl
fetch() {
  curl -fsSL -o "$w/rust-$V.pkg" "$base/rust-$V.pkg" || return 1
  curl -fsSL -o "$w/SHA256SUMS" "$base/SHA256SUMS" || return 1
  n="$(grep -c " rust-$V.pkg\$" "$w/SHA256SUMS")"
  [ "$n" = 1 ] || { echo "rust-$V.pkg is listed $n times in SHA256SUMS"; return 1; }
  ( cd "$w" && grep " rust-$V.pkg\$" SHA256SUMS | shasum -a 256 -c - )
}
install_pkg() { sudo installer -pkg "$w/rust-$V.pkg" -target / && /usr/local/bin/mavergreen check; }
# platform: /usr/local/mavergreen/bin reaches PATH only through a login shell's paths.d
L() { /bin/zsh -lc "$1"; }
versions() { L 'rustc --version && cargo --version && cargo clippy --version && cargo fmt --version'; }
target_defaults() {
  d="$(L 'unset MACOSX_DEPLOYMENT_TARGET; rustc --print deployment-target --target x86_64-apple-darwin')" || return 1
  [ "$d" = "MACOSX_DEPLOYMENT_TARGET=10.9" ] || { echo "rustc's default deployment target is '$d', not 10.9"; return 1; }
}
write_smoke() {
  printf '%s\n' 'use std::collections::HashMap; use std::time::SystemTime;' \
    'fn main() { let mut m = HashMap::new(); m.insert("mavericks", 109); let _ = SystemTime::now();' \
    '  let n = std::thread::spawn(|| 42).join().unwrap(); println!("smoke {:?} {}", m.get("mavericks"), n); }' > "$w/smoke.rs"
}
stress() {
  write_smoke && L "cd '$w' && rustc smoke.rs -o smoke" && [ "$("$w/smoke")" = 'smoke Some(109) 42' ]
}
explicit_cc() {
  write_smoke && L "cd '$w' && rustc -C linker=cc smoke.rs -o smoke-cc" && [ "$("$w/smoke-cc")" = 'smoke Some(109) 42' ]
}
main_stack() {
  printf '%s\n' '#[inline(never)] fn deep(n: usize) -> usize { let a = std::hint::black_box([n as u8; 1 << 20]); a.len() + a[n % 7] as usize }' \
    'fn main() { println!("main stack {}", deep(0)); }' > "$w/deep.rs"
  L "cd '$w' && rustc -C opt-level=0 deep.rs -o deep" \
    && { _out="$("$w/deep" 2>&1)"; [ "$_out" = 'main stack 1048576' ] \
      || { echo "a 1 MB frame on the main thread printed '$_out': 10.9 reports a 512 KB main stack, and std must not put its guard page there"; return 1; }; }
}
crates_io() { L "cd '$w' && cargo new -q dep && cd dep && cargo add -q itoa@1 && cargo build -q"; }
git_https() {
  L "cd '$w' && cargo new -q gitdep && cd gitdep && printf '%s\\n' 'itoa = { git = \"https://github.com/dtolnay/itoa\", tag = \"1.0.11\" }' >> Cargo.toml && CARGO_HOME='$w/git-home' CARGO_NET_GIT_FETCH_WITH_CLI=false cargo fetch -q"
}
# spec: INGREDIENTS.md "Trust" and ca-certs' CONSUMER.md -- a copy of openssl35 reads the ca-certs beside
#       it, so cargo, pointed at that copy's libraries, verifies against a store this check writes and never
#       touches the box's own; a local s_server serves a sparse index and a git URL under a test CA
T="$(cd -P "$w" && pwd)/trust"
TP="$(( 20000 + $$ % 20000 ))"
trust_setup() {
  mkdir -p "$T/openssl35" "$T/ca-certs/var/trust/system" "$T/www/index/it/oa" "$T/www/repo.git/info" || return 1
  cp -R "$MG/openssl35/bin" "$MG/openssl35/lib" "$MG/openssl35/etc" "$T/openssl35/" || return 1
  O="$T/openssl35/bin/openssl"; export DYLD_LIBRARY_PATH="$T/openssl35/lib"
  ( cd "$T" && "$O" req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout ca.key -out ca.pem -days 3650 \
      -subj '/CN=rust trust check CA' -addext 'basicConstraints=critical,CA:TRUE' -addext 'keyUsage=critical,keyCertSign' \
    && "$O" req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout leaf.key -out leaf.csr -subj /CN=localhost \
    && printf 'subjectAltName=DNS:localhost,IP:127.0.0.1\nbasicConstraints=CA:FALSE\nextendedKeyUsage=serverAuth\n' > leaf.ext \
    && "$O" x509 -req -in leaf.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 3650 -extfile leaf.ext -out leaf.pem ) || return 1
  leaf="$("$O" x509 -in "$T/leaf.pem" -outform DER | "$O" dgst -sha256 -r | awk '{print $1}')"
  for c in accept denied broken; do
    d="$T/stores/$c"; mkdir -p "$d"
    echo 'mavergreen-trust 1' > "$d/format"; : > "$d/keychain-anchors.pem"; cp "$T/ca.pem" "$d/bundle-anchors.pem"
    case "$c" in accept) : > "$d/deny" ;; denied) echo "sha256 $leaf" > "$d/deny" ;; esac
  done
  chmod -R go-w "$T"
  [ "$("$O" version -d)" = "OPENSSLDIR: \"$T/openssl35/etc/ssl\"" ] || { echo "the copy of openssl35 is not the one loaded"; return 1; }
  printf '{"dl":"https://localhost:%s/dl"}\n' "$TP" > "$T/www/index/config.json"
  printf '%s\n' '{"name":"itoa","vers":"1.0.11","deps":[],"cksum":"0000000000000000000000000000000000000000000000000000000000000000","features":{},"yanked":false}' \
    > "$T/www/index/it/oa/itoa"
  : > "$T/www/repo.git/info/refs?service=git-upload-pack"
  ( cd "$T/www" && exec "$O" s_server -quiet -accept "$TP" -cert "$T/leaf.pem" -key "$T/leaf.key" -WWW ) > "$T/server.log" 2>&1 &
  echo $! > "$T/server.pid"
  for _i in 1 2 3 4 5 6 7 8 9 10; do
    curl -fsk -o /dev/null "https://localhost:$TP/index/config.json" && return 0
    sleep 1
  done
  echo "s_server did not answer on $TP"; cat "$T/server.log"; return 1
}
trust_cargo() {  # trust_cargo STORE index|git -> cargo generate-lockfile's output, and its status
  ln -sfn "$T/stores/$1" "$T/ca-certs/var/trust/system/current"
  p="$T/p-$1-$2"; rm -rf "$p" "$T/home"; mkdir -p "$p/src" "$p/.cargo"; echo 'fn main() {}' > "$p/src/main.rs"
  if [ "$2" = index ]; then
    printf '[package]\nname = "t"\nversion = "0.1.0"\nedition = "2021"\n[dependencies]\nitoa = "1"\n' > "$p/Cargo.toml"
    printf '[source.crates-io]\nreplace-with = "t"\n[source.t]\nregistry = "sparse+https://localhost:%s/index/"\n' "$TP" > "$p/.cargo/config.toml"
  else
    printf '[package]\nname = "t"\nversion = "0.1.0"\nedition = "2021"\n[dependencies]\nitoa = { git = "https://localhost:%s/repo.git" }\n' "$TP" > "$p/Cargo.toml"
  fi
  L "cd '$p' && DYLD_LIBRARY_PATH='$T/openssl35/lib' CARGO_HOME='$T/home' CARGO_NET_GIT_FETCH_WITH_CLI=false CARGO_NET_RETRY=0 cargo generate-lockfile" > "$T/out" 2>&1
  _s=$?; cat "$T/out"; return $_s
}
trust_index_accept() { trust_cargo accept index && grep -q 'name = "itoa"' "$T/p-accept-index/Cargo.lock"; }
trust_git_accept() {
  ! trust_cargo accept git || { echo "a placeholder repo cannot fetch"; return 1; }
  ! grep -qi 'certificate\|class=Ssl' "$T/out" && grep -q "localhost:$TP" "$T/out"
}
trust_denied() { ! trust_cargo denied "$1" && grep -qi 'certificate' "$T/out"; }
trust_broken() { ! trust_cargo broken "$1" && grep -qF "$T/" "$T/out" && grep -q 'deny' "$T/out"; }
trust_stop() { [ ! -f "$T/server.pid" ] || kill "$(cat "$T/server.pid")" 2>/dev/null; rm -f "$T/server.pid"; }
write_ws() {
  mkdir -p "$w/ws/app/src" "$w/ws/pm/src"
  printf '[workspace]\nmembers = ["app", "pm"]\nresolver = "2"\n' > "$w/ws/Cargo.toml"
  printf '[package]\nname = "pm"\nversion = "0.1.0"\nedition = "2021"\n[lib]\nproc-macro = true\n' > "$w/ws/pm/Cargo.toml"
  printf '%s\n' 'use proc_macro::TokenStream;' '#[proc_macro]' \
    'pub fn answer(_: TokenStream) -> TokenStream { let m: std::collections::HashMap<u8, u8> = std::collections::HashMap::new(); let _ = std::time::Instant::now(); format!("{}", 42 + m.len()).parse().unwrap() }' \
    > "$w/ws/pm/src/lib.rs"
  printf '[package]\nname = "app"\nversion = "0.1.0"\nedition = "2021"\n[dependencies]\npm = { path = "../pm" }\n[lib]\nname = "app_doc"\npath = "src/lib.rs"\n' > "$w/ws/app/Cargo.toml"
  printf '%s\n' 'fn main() { let m: std::collections::HashMap<u8, u8> = std::collections::HashMap::new(); let _ = std::time::Instant::now(); println!("cargo:rustc-env=BUILT={}", m.len()); }' > "$w/ws/app/build.rs"
  printf '%s\n' 'fn main() { println!("{} {}", pm::answer!(), env!("BUILT")); }' > "$w/ws/app/src/main.rs"
  printf '%s\n' '/// ```' '/// assert_eq!(app_doc::seven(), 7);' '/// ```' \
    'pub fn seven() -> u8 { let _m: std::collections::HashMap<u8, u8> = std::collections::HashMap::new(); let _ = std::time::Instant::now(); 7 }' \
    > "$w/ws/app/src/lib.rs"
}
clippy_ws() {
  write_ws && L "cd '$w/ws' && cargo clippy -q && cargo build -q && [ \"\$(./target/debug/app)\" = '42 0' ] && cargo test -q --doc -p app"
}
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MG="${MAVERICKS_CHECK_PREFIX:-/usr/local/mavergreen}"
C22="$MG/clang22"
gh_pkg() {
  _repo="$1"; _tag="$2"; shift 2
  _rb="https://github.com/Mavergreen/$_repo/releases/download/$_tag"
  curl -fsSL -o "$w/$_repo-SHA256SUMS" "$_rb/SHA256SUMS" || return 1
  for _a in "$@"; do
    grep -q " $_a\$" "$w/$_repo-SHA256SUMS" || continue
    curl -fsSL -o "$w/$_a" "$_rb/$_a" || return 1
    ( cd "$w" && grep " $_a\$" "$_repo-SHA256SUMS" | shasum -a 256 -c - ) >&2 || return 1
    echo "$w/$_a"; return 0
  done
  echo "none of $* is listed in $_rb/SHA256SUMS" >&2; return 1
}
clang22() {
  if [ -x "$C22/bin/clang++" ]; then
    [ -d "$C22/SDKs/MacOSX10.9.sdk" ] && return 0
    echo "clang22 is installed without its 10.9 SDK: run sudo longboat sdk install 10.9"; return 1
  fi
  if [ ! -d "$MG/longboat" ]; then
    lb_tag="$(tr -d ' \t\n' < "$ROOT/components/longboat/version")"
    lb="$(gh_pkg longboat "$lb_tag" "longboat-$lb_tag.pkg")" || return 1
    sudo installer -pkg "$lb" -target / || return 1
    : > "$w/installed-longboat"
  fi
  if [ ! -d "$MG/sdk10-9" ]; then
    sudo "$MG/bin/longboat" sdk install 10.9 || return 1
    : > "$w/installed-sdk10-9"
  fi
  ct="$(tr -d ' \t\n' < "$ROOT/components/clang22/version")"
  pins="$(gh_pkg clang-22 "$ct" siblings)" || return 1
  awk -v v="$ct" 'NR != 1 || NF != 3 || $1 != v { exit 1 }
    { for (i=2; i<=3; i++) if ($i !~ /^22[.][0-9]+[.][0-9]+-mavericks[.][0-9]+$/) exit 1 }
    END { if (NR != 1) exit 1 }' "$pins" || return 1
  read -r compiler llvm runtime < "$pins" || return 1
  [ "${llvm%-*}" = "${ct%-*}" ] && [ "${runtime%-*}" = "${ct%-*}" ] || return 1
  for dep in libcxx22 llvm22; do
    case "$dep" in
      libcxx22) repo=clang-22; tag=$runtime ;;
      llvm22) repo=llvm-22; tag=$llvm ;;
    esac
    if [ -d "$MG/$dep" ]; then
      have="$(plist_version "$MG/$dep")"
      [ -n "$have" ] && version_ge "$have" "$tag" || { echo "need $dep $tag or later"; return 1; }
      continue
    fi
    pkg="$(gh_pkg "$repo" "$tag" "$dep-$tag.pkg")" || return 1
    sudo installer -pkg "$pkg" -target / || return 1
    : > "$w/installed-$dep"
  done
  cp="$(gh_pkg clang-22 "$ct" "mavericks-clang-22-native-$ct.pkg" "clang-22-native-$ct.pkg")" || return 1
  sudo installer -pkg "$cp" -target / || return 1
  : > "$w/installed-clang22"
  [ -x "$C22/bin/clang++" ] && [ -d "$C22/SDKs/MacOSX10.9.sdk" ]
}
plist_version() { sed -n '/<key>version<\/key>/{n;s/.*<string>\(.*\)<\/string>.*/\1/p;}' "$1/mavergreen.plist" 2>/dev/null; }
version_ge() {
  printf '%s\n%s\n' "$1" "$2" | sed 's/-mavericks\./\./' | awk -F. '
    NR == 1 { n = split($0, a, ".") } NR == 2 { m = split($0, b, ".")
      for (i = 1; i <= (n > m ? n : m); i++) { if (a[i] + 0 > b[i] + 0) exit 0; if (a[i] + 0 < b[i] + 0) exit 1 }
      exit 0 }'
}
# spec: INGREDIENTS.md "Trust" -- the native pkg requires openssl35 at the pin or later, and openssl35
#       requires ca-certs, unpinned
openssl35() {
  if [ ! -f "$MG/ca-certs/mavergreen.plist" ]; then
    _u="$(curl -fsSL -o /dev/null -w '%{url_effective}' https://github.com/Mavergreen/ca-certs/releases/latest)" || return 1
    _ct="${_u##*/}"
    _cp="$(gh_pkg ca-certs "$_ct" "ca-certs-$_ct.pkg")" || return 1
    sudo installer -pkg "$_cp" -target / || return 1
    : > "$w/installed-ca-certs"
  fi
  _ot="$(tr -d ' \t\n' < "$ROOT/components/openssl35/version")"
  _have="$(plist_version "$MG/openssl35")"
  if [ -z "$_have" ] || ! version_ge "$_have" "$_ot"; then
    _op="$(gh_pkg openssl-35 "$_ot" "openssl35-$_ot.pkg")" || return 1
    sudo installer -pkg "$_op" -target / || return 1
    [ -n "$_have" ] || : > "$w/installed-openssl35"
  fi
  version_ge "$(plist_version "$MG/openssl35")" "$_ot"
}
uninstall_openssl35() {
  _rc=0
  for _p in openssl35 ca-certs; do
    [ -f "$w/installed-$_p" ] || continue
    sudo /usr/local/bin/mavergreen uninstall "$_p" || _rc=1
  done
  return "$_rc"
}
# spec: INGREDIENTS.md "How the back-fill reaches a 10.9 binary" -- with no SDKROOT, the wrapper hands
#       rustc an explicit clang22's own 10.9 SDK, which minos-sdk then requires
link_clang22() {
  write_smoke && L "cd '$w' && rm -rf c22 && cargo new -q c22 && cp '$w/smoke.rs' c22/src/main.rs && cd c22 && unset SDKROOT && CARGO_TARGET_X86_64_APPLE_DARWIN_LINKER='$C22/bin/clang++' cargo build -q" \
    && [ "$("$w/c22/target/debug/c22")" = 'smoke Some(109) 42' ]
}
link_clang22_build_rs() {
  write_ws && L "cd '$w/ws' && cargo clean -q && unset SDKROOT && CARGO_TARGET_X86_64_APPLE_DARWIN_LINKER='$C22/bin/clang++' cargo build -q" \
    && [ "$("$w/ws/target/debug/app")" = '42 0' ]
}
minos_sdk() {
  set -- "$w/smoke" "$w/c22/target/debug/c22" "$w/ws/target/debug/app"
  ! has_clt || [ ! -f "$w/smoke-cc" ] || set -- "$w/smoke-cc" "$@"
  for b in "$@"; do
    [ -f "$b" ] || { echo "$b was never built"; return 1; }
    vm="$("$C22/bin/llvm-otool" -l "$b" | awk '/LC_VERSION_MIN_MACOSX/{p=1} p&&/version/{v=$2} p&&/sdk/{print v, $2; exit}')"
    [ "$vm" = "10.9 10.9" ] || { echo "$b records minos/sdk '$vm', not '10.9 10.9'"; return 1; }
  done
}
uninstall_clang22() {
  _rc=0
  for _p in clang22 llvm22 libcxx22 sdk10-9 longboat; do
    [ -f "$w/installed-$_p" ] || continue
    sudo /usr/local/bin/mavergreen uninstall "$_p" || _rc=1
  done
  return "$_rc"
}
uninstall() {
  sudo /usr/local/bin/mavergreen uninstall rust || return 1
  [ ! -e /usr/local/mavergreen/rust ] || return 1
  if pkgutil --pkgs | grep -qx dev.mavergreen.rust.rust; then return 1; fi
}
step fetch-and-verify fetch
[ "$bad" = 0 ] || { echo "SOME FAILED $V -- not installing a pkg that did not verify"; exit 1; }
step clang22 clang22
step openssl35 openssl35
step install install_pkg
step versions versions
step target-defaults target_defaults
step stress-program stress
step main-thread-stack main_stack
step crates-io crates_io
step git-https git_https
step trust-setup trust_setup
step trust-index-accept trust_index_accept
step trust-index-denied trust_denied index
step trust-index-store-broken trust_broken index
step trust-git-accept trust_git_accept
step trust-git-denied trust_denied git
step trust-git-store-broken trust_broken git
trust_stop
step clippy-proc-macro-build-rs-doctest clippy_ws
step link-clang22 link_clang22
step link-clang22-build-rs link_clang22_build_rs
cstep explicit-cc explicit_cc
step minos-sdk minos_sdk
step uninstall uninstall
step uninstall-clang22 uninstall_clang22
step uninstall-openssl35 uninstall_openssl35
summary || exit 1
