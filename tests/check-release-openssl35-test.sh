#!/bin/sh
# platform: host-agnostic
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/.." && pwd)"
fail() { echo "FAIL $1"; exit 1; }
S="$ROOT/build/check-release-on-10.9.sh"
t="$(cd -P "$(mktemp -d "${TMPDIR:-/tmp}/check-o35.XXXXXX")" && pwd)"; trap 'rm -rf "$t"' EXIT
funcs="$t/funcs.sh"
for f in plist_version version_ge openssl35 uninstall_openssl35; do sed -n "/^$f() {/,/^}/p" "$S"; done > "$funcs"
grep -q '^uninstall_openssl35() {' "$funcs" || fail "check-release-on-10.9.sh must define openssl35 and uninstall_openssl35"
pin="$(tr -d ' \t\n' < "$ROOT/components/openssl35/version")"

plist() { mkdir -p "$1"; printf '<plist><dict>\n<key>version</key>\n<string>%s</string>\n</dict></plist>\n' "$2" > "$1/mavergreen.plist"; }
scenario() {  # scenario NAME CA_CERTS(yes|no) OPENSSL35_VERSION|none -> prints what the run uninstalls
  MG="$t/$1/mg"; w="$t/$1/w"; mkdir -p "$MG" "$w"; LOG="$t/$1/log"; : > "$LOG"
  [ "$2" = no ] || plist "$MG/ca-certs" 3.135.0-mavericks.4
  [ "$3" = none ] || plist "$MG/openssl35" "$3"
  (
    ROOT="$ROOT"; GHLOG="$t/$1/gh"
    curl() { echo "https://github.com/Mavergreen/ca-certs/releases/tag/3.135.0-mavericks.4"; }
    gh_pkg() { echo "$*" >> "$GHLOG"; echo "$w/$1.pkg"; }
    sudo() {
      echo "$*" >> "$LOG"
      case "$*" in
        "installer -pkg $w/ca-certs.pkg -target /") plist "$MG/ca-certs" 3.135.0-mavericks.4 ;;
        "installer -pkg $w/openssl-35.pkg -target /") plist "$MG/openssl35" "$pin" ;;
      esac
    }
    . "$funcs"
    ( openssl35 ) >/dev/null 2>&1 || echo "openssl35 step failed" >> "$LOG"
    ( uninstall_openssl35 ) >/dev/null 2>&1 || :
  ) || exit 1
  grep 'uninstall' "$LOG" | sed 's|.*uninstall ||' | tr '\n' ' '
}

got="$(scenario fresh no none)"
[ "$got" = "openssl35 ca-certs " ] || fail "a fresh box: the run removes the openssl35 and ca-certs it installed, got '$got'"
grep -qx "openssl-35 $pin openssl35-$pin.pkg" "$t/fresh/gh" \
  || fail "openssl35 comes from components/openssl35/version (asked for: $(cat "$t/fresh/gh"))"
grep -qx "ca-certs 3.135.0-mavericks.4 ca-certs-3.135.0-mavericks.4.pkg" "$t/fresh/gh" \
  || fail "ca-certs, unpinned, comes from its latest release (asked for: $(cat "$t/fresh/gh"))"
got="$(scenario hasboth yes "$pin")"
[ "$got" = "" ] || fail "an openssl35 at the pin and a ca-certs the user had must survive the check, got '$got'"
grep -q installer "$t/hasboth/log" && fail "nothing is installed when both are there"
got="$(scenario newer yes 3.5.10-mavericks.99)"
[ "$got" = "" ] || fail "a newer openssl35 satisfies the pkg's floor and stays, got '$got'"
grep -q installer "$t/newer/log" && fail "a newer openssl35 is not replaced"
got="$(scenario older yes 3.5.10-mavericks.1)"
grep -q "installer -pkg $t/older/w/openssl-35.pkg" "$t/older/log" || fail "an openssl35 older than the pin is updated, since the pkg requires the pin or later"
[ "$got" = "" ] || fail "an openssl35 the user had, updated, is not removed afterwards, got '$got'"
got="$(scenario cacerts yes none)"
[ "$got" = "openssl35 " ] || fail "only what the run installed is removed, got '$got'"
echo "OK check-release-openssl35-test"
