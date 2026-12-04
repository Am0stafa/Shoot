#!/bin/bash
# Tests for scripts/build-local.sh that need no Xcode build. They source the
# script, which then only defines its functions, and drive those functions
# against small ad hoc signed bundles in a scratch folder.
#
#   scripts/test-build-local.sh
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=scripts/build-local.sh
source scripts/build-local.sh

scratch=$(mktemp -d "${TMPDIR:-/tmp}/macshot-build-local-tests.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
passed=0
failed=0

pass() { passed=$((passed + 1)); }
fail() { failed=$((failed + 1)); printf 'FAIL: %s\n' "$*" >&2; }
check() { # <description> <command...>: passes when the command succeeds
  local description=$1; shift
  if "$@"; then pass; else fail "$description"; fi
}
check_equal() { # <description> <expected> <actual>
  if [[ $2 == "$3" ]]; then pass; else fail "$1: expected [$2], got [$3]"; fi
}
check_contains() { # <description> <needle> <haystack>
  if [[ $3 == *"$2"* ]]; then pass; else fail "$1: [$3] does not contain [$2]"; fi
}

plist_set() { # <plist> <key> <type> <value>: creates the file when needed
  /usr/libexec/PlistBuddy -c "Delete :$2" "$1" >/dev/null 2>&1 || true
  /usr/libexec/PlistBuddy -c "Add :$2 $3 $4" "$1" >/dev/null
}

# A minimal app shaped like macshot's: an executable, an embedded
# macshotOCR.xpc, ad hoc signed with the App Sandbox like build-local.sh signs.
#   make_app <path> <bundle id> [ocr bundle id] [sandbox the xpc: 0/1] [sandbox the app: 1/0]
make_app() {
  local app=$1 id=$2 ocr_id=${3:-$2.ocr} sandbox_xpc=${4:-0} sandbox_app=${5:-1}
  local ocr="$app/Contents/XPCServices/macshotOCR.xpc" sandbox="$scratch/sandbox.entitlements"
  mkdir -p "$app/Contents/MacOS" "$ocr/Contents/MacOS"
  cp /usr/bin/true "$app/Contents/MacOS/macshot"
  cp /usr/bin/true "$ocr/Contents/MacOS/macshotOCR"
  plist_set "$app/Contents/Info.plist" CFBundleIdentifier string "$id"
  plist_set "$app/Contents/Info.plist" CFBundleExecutable string macshot
  plist_set "$app/Contents/Info.plist" CFBundlePackageType string APPL
  plist_set "$ocr/Contents/Info.plist" CFBundleIdentifier string "$ocr_id"
  plist_set "$ocr/Contents/Info.plist" CFBundleExecutable string macshotOCR
  plist_set "$ocr/Contents/Info.plist" CFBundlePackageType string XPC!
  [[ -f $sandbox ]] || plist_set "$sandbox" com.apple.security.app-sandbox bool true
  if (( sandbox_xpc )); then
    codesign --force --sign - --entitlements "$sandbox" "$ocr" 2>/dev/null
  else
    codesign --force --sign - "$ocr" 2>/dev/null
  fi
  if (( sandbox_app )); then
    codesign --force --sign - --entitlements "$sandbox" "$app" 2>/dev/null
  else
    codesign --force --sign - "$app" 2>/dev/null
  fi
}

add_url_type() { # <app> <index> <name>
  local plist="$1/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Print :CFBundleURLTypes" "$plist" >/dev/null 2>&1 \
    || /usr/libexec/PlistBuddy -c "Add :CFBundleURLTypes array" "$plist"
  /usr/libexec/PlistBuddy -c "Add :CFBundleURLTypes:$2 dict" \
    -c "Add :CFBundleURLTypes:$2:CFBundleURLName string $3" "$plist"
}

# ── verify_bundle ─────────────────────────────────────────────────────────────
test_verify_bundle() {
  local app output id=com.example.macshot
  app="$scratch/good/macshot.app"
  make_app "$app" "$id"
  check "a well-formed app passes" verify_bundle "$app" "$id" normal

  app="$scratch/renamed/macshot.app"
  make_app "$app" "$id"
  mv "$app/Contents/XPCServices/macshotOCR.xpc" "$app/Contents/XPCServices/macshot Offline.xpc"
  codesign --force --sign - --entitlements "$scratch/sandbox.entitlements" "$app" 2>/dev/null
  if output=$(verify_bundle "$app" "$id" normal 2>&1); then fail "a renamed OCR service passes"; else pass; fi
  check_contains "a renamed OCR service is reported" "macshotOCR.xpc is missing" "$output"

  app="$scratch/ocr-id/macshot.app"
  make_app "$app" "$id" "$id"
  if output=$(verify_bundle "$app" "$id" normal 2>&1); then fail "the app's id on the OCR service passes"; else pass; fi
  check_contains "a wrong OCR service id is reported" "expected $id.ocr" "$output"

  app="$scratch/app-id/macshot.app"
  make_app "$app" com.example.other
  if output=$(verify_bundle "$app" "$id" normal 2>&1); then fail "a wrong app id passes"; else pass; fi
  check_contains "a wrong app id is reported" "bundle id is 'com.example.other'" "$output"

  app="$scratch/unsandboxed/macshot.app"
  make_app "$app" "$id" "" 0 0
  if output=$(verify_bundle "$app" "$id" normal 2>&1); then fail "an unsandboxed app passes"; else pass; fi
  check_contains "a missing app sandbox is reported" "App Sandbox entitlement" "$output"

  app="$scratch/sandboxed-xpc/macshot.app"
  make_app "$app" "$id" "" 1
  if output=$(verify_bundle "$app" "$id" normal 2>&1); then fail "a sandboxed XPC service passes"; else pass; fi
  check_contains "a sandboxed XPC service is reported" "XPC services must not" "$output"

  app="$scratch/oauth/macshot.app"
  make_app "$app" "$id"
  add_url_type "$app" 0 "Google OAuth"
  add_url_type "$app" 1 "macshot Actions"
  codesign --force --sign - --entitlements "$scratch/sandbox.entitlements" "$app" 2>/dev/null
  check "the normal app keeps its Google sign-in URL type" verify_bundle "$app" "$id" normal
  if output=$(verify_bundle "$app" "$id" offline 2>&1); then fail "an offline app with Google OAuth passes"; else pass; fi
  check_contains "Google OAuth in the offline app is reported" "Google OAuth URL type" "$output"
}

# ── Runner ────────────────────────────────────────────────────────────────────
for test_function in $(declare -F | awk '$3 ~ /^test_/ { print $3 }'); do
  "$test_function"
done
echo "build-local.sh tests: $passed passed, $failed failed"
(( failed == 0 ))
