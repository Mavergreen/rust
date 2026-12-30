#!/bin/sh
# platform: host-agnostic
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/.." && pwd)"
fail() { echo "FAIL $1"; exit 1; }
S="$ROOT/build/check-release-on-10.9.sh"
t="$(cd -P "$(mktemp -d "${TMPDIR:-/tmp}/check-c22.XXXXXX")" && pwd)"; trap 'rm -rf "$t"' EXIT
funcs="$t/funcs.sh"
for f in clang22 uninstall_clang22; do sed -n "/^$f() {/,/^}/p" "$S"; done > "$funcs"
grep -q '^uninstall_clang22() {' "$funcs" || fail "check-release-on-10.9.sh must define clang22 and uninstall_clang22"

scenario() {  # scenario NAME PREINSTALLED CLANG_INSTALL_RC -> prints the sudo log
  crc=$3; MG="$t/$1/mg"; w="$t/$1/w"; mkdir -p "$MG/bin" "$w"; LOG="$t/$1/log"; : > "$LOG"
  for p in $2; do mkdir -p "$MG/$p"; done
  (
    MAVERICKS_CHECK_PREFIX="$MG"; C22="$MG/clang22"; ROOT="$ROOT"; GHLOG="$t/$1/gh"
    plist_version() { cat "$ROOT/components/clang22/version"; }
    version_ge() { [ -n "$1" ]; }
    curl() { echo "https://github.com/Mavergreen/longboat/releases/tag/19990101.1"; }
    gh_pkg() { echo "$*" >> "$GHLOG"
      if [ "$3" = siblings ]; then echo "$2 22.1.8-mavericks.7 $2" > "$w/siblings"; echo "$w/siblings"; return; fi
      case "$3" in libcxx22-*|llvm22-*) echo "$w/$3"; return ;; esac
       echo "$w/$1.pkg"; }
    sudo() {
      echo "$*" >> "$LOG"
      case "$*" in
        "installer -pkg $w/longboat.pkg -target /") mkdir -p "$MG/longboat" ;;
        "$MG/bin/longboat sdk install 10.9") mkdir -p "$MG/sdk10-9" ;;
        "installer -pkg $w/clang-22.pkg -target /")
          [ "$crc" = 0 ] || return 1; mkdir -p "$C22/bin" "$C22/SDKs/MacOSX10.9.sdk"; : > "$C22/bin/clang++"; chmod +x "$C22/bin/clang++" ;;
      esac
    }
    . "$funcs"
    ( clang22 ) >/dev/null 2>&1 || :
    ( uninstall_clang22 ) >/dev/null 2>&1 || :
  ) || return 1
  grep 'uninstall' "$LOG" | sed 's|.*uninstall ||' | tr '\n' ' '
}

got="$(scenario fresh "" 0)"
[ "$got" = "clang22 llvm22 libcxx22 sdk10-9 longboat " ] || fail "a fresh box: the run removes everything it installed, got '$got'"
lbv="$(tr -d ' \t\n' < "$ROOT/components/longboat/version")"
grep -qx "longboat $lbv longboat-$lbv.pkg" "$t/fresh/gh" \
  || fail "Longboat comes from the pin in components/longboat/version, never whatever release is newest (asked for: $(grep longboat "$t/fresh/gh"))"
got="$(scenario haslb "longboat sdk10-9 llvm22 libcxx22" 0)"
[ "$got" = "clang22 " ] || fail "Longboat and sdk10-9 the user already had must survive the check, got '$got'"
grep -q 'installer -pkg .*longboat' "$t/haslb/log" && fail "an installed Longboat must not be reinstalled"
got="$(scenario c22fails "" 1)"
[ "$got" = "llvm22 libcxx22 sdk10-9 longboat " ] || fail "a failed clang22 install still cleans up the Longboat and sdk10-9 this run installed, got '$got'"
got="$(scenario oldsdk "longboat sdk109" 0)"
[ "$got" = "clang22 llvm22 libcxx22 sdk10-9 " ] || fail "an SDK left under its earlier name sdk109 does not satisfy clang22 .35, which needs sdk10-9, got '$got'"
echo "OK check-release-clang22-test"
