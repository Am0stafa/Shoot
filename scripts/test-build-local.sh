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
  plist_set "$app/Contents/Info.plist" MacshotSourceRevision string "main@0123456789"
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

resign() { # <app>: after an Info.plist edit
  codesign --force --sign - --entitlements "$scratch/sandbox.entitlements" "$1" 2>/dev/null
}

# A scratch git repository with one commit on branch "work".
make_repo() { # <path>
  mkdir -p "$1"
  git -C "$1" init -q -b work
  printf 'one\n' > "$1/tracked.txt"
  git -C "$1" add tracked.txt
  git -C "$1" -c user.name=test -c user.email=test@example.com commit -q -m one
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
  resign "$app"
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
  resign "$app"
  check "the normal app keeps its Google sign-in URL type" verify_bundle "$app" "$id" normal
  if output=$(verify_bundle "$app" "$id" offline 2>&1); then fail "an offline app with Google OAuth passes"; else pass; fi
  check_contains "Google OAuth in the offline app is reported" "Google OAuth URL type" "$output"

  app="$scratch/feed/macshot.app"
  make_app "$app" "$id"
  plist_set "$app/Contents/Info.plist" SUFeedURL string "https://example.com/appcast.xml"
  plist_set "$app/Contents/Info.plist" SUPublicEDKey string "key"
  /usr/libexec/PlistBuddy -c "Delete :MacshotSourceRevision" "$app/Contents/Info.plist"
  resign "$app"
  if output=$(verify_bundle "$app" "$id" normal 2>&1); then fail "an app with an update feed passes"; else pass; fi
  check_contains "a leftover feed is reported" "still has SUFeedURL" "$output"
  check_contains "a leftover update key is reported" "still has SUPublicEDKey" "$output"
  check_contains "a missing revision is reported" "no MacshotSourceRevision" "$output"
}

# ── prepare_bundle ────────────────────────────────────────────────────────────
# Sets the globals prepare_bundle reads, for a scratch app shaped like a
# fresh Release product (feed, key, automatic checks, both URL types).
setup_prepare() { # <variant>
  variant=$1
  configure_variant
  derived="$scratch/prepare-$1"
  app="$derived/$app_name.app"
  revision="work@0123456789-dirty"
  make_app "$app" "$bundle_id"
  add_url_type "$app" 0 "Google OAuth"
  add_url_type "$app" 1 "macshot Actions"
  plist_set "$app/Contents/Info.plist" SUFeedURL string "https://example.com/appcast.xml"
  plist_set "$app/Contents/Info.plist" SUPublicEDKey string "key"
  plist_set "$app/Contents/Info.plist" SUEnableAutomaticChecks bool true
  /usr/libexec/PlistBuddy -c "Delete :MacshotSourceRevision" "$app/Contents/Info.plist"
}

test_prepare_bundle_normal() {
  local plist
  setup_prepare normal
  plist="$app/Contents/Info.plist"
  prepare_bundle
  check_equal "the feed is removed" "" "$(plist_value "$plist" SUFeedURL)"
  check_equal "the update key is removed" "" "$(plist_value "$plist" SUPublicEDKey)"
  check_equal "automatic checks are off" "false" "$(plist_value "$plist" SUEnableAutomaticChecks)"
  check_equal "the revision is stamped" "work@0123456789-dirty" "$(plist_value "$plist" MacshotSourceRevision)"
  check_equal "the normal app keeps Google sign-in" "Google OAuth" "$(plist_value "$plist" CFBundleURLTypes:0:CFBundleURLName)"
  check_equal "the normal app uses the repository's entitlements" "macshot/macshot.entitlements" "$entitlements"
  sign_identity_for_tests
  check "a prepared, signed normal app verifies" verify_bundle "$app" "$bundle_id" normal
  # Running it again on the same product changes nothing.
  prepare_bundle
  check_equal "preparing twice keeps one stamp" "work@0123456789-dirty" "$(plist_value "$plist" MacshotSourceRevision)"
}

test_prepare_bundle_offline() {
  local plist key=":com.apple.security.temporary-exception.mach-lookup.global-name"
  setup_prepare offline
  plist="$app/Contents/Info.plist"
  prepare_bundle
  check_equal "the offline app loses Google sign-in" "macshot Actions" "$(plist_value "$plist" CFBundleURLTypes:0:CFBundleURLName)"
  check_equal "only one URL type is left" "" "$(plist_value "$plist" CFBundleURLTypes:1)"
  check_equal "the offline feed is removed too" "" "$(plist_value "$plist" SUFeedURL)"
  check_equal "Sparkle's services follow the offline bundle id" \
    "com.sw33tlie.macshot.offline-spks com.sw33tlie.macshot.offline-spki" \
    "$(plist_value "$entitlements" "$key:1") $(plist_value "$entitlements" "$key:2")"
  check_equal "the offline entitlements keep the sandbox" "true" \
    "$(plist_value "$entitlements" com.apple.security.app-sandbox)"
  sign_identity_for_tests
  check "a prepared, signed offline app verifies" verify_bundle "$app" "$bundle_id" offline
}

# Signs $app the way sign_app does, ad hoc.
sign_identity_for_tests() {
  identity=-
  sign_app >/dev/null
}

# ── source_revision ───────────────────────────────────────────────────────────
test_source_revision() {
  local repo="$scratch/repo" commit
  make_repo "$repo"
  commit=$(git -C "$repo" rev-parse --short=10 HEAD)
  check_equal "a clean tree" "work@$commit" "$(cd "$repo" && source_revision)"
  printf 'two\n' > "$repo/tracked.txt"
  check_equal "a changed tracked file" "work@$commit-dirty" "$(cd "$repo" && source_revision)"
  git -C "$repo" checkout -q tracked.txt
  printf 'new\n' > "$repo/New.swift"
  check_equal "an untracked file (still compiled)" "work@$commit-dirty" "$(cd "$repo" && source_revision)"
  rm "$repo/New.swift"
  git -C "$repo" checkout -q --detach
  check_equal "a detached HEAD" "detached@$commit" "$(cd "$repo" && source_revision)"
}

# ── keep_dsyms ────────────────────────────────────────────────────────────────
test_keep_dsyms() {
  local products store n
  variant=normal
  configure_variant
  derived="$scratch/dsyms"
  products="$derived/Build/Products/Release"
  store="$derived/dSYMs"
  mkdir -p "$products/macshot.app.dSYM/Contents" "$products/macshotOCR.xpc.dSYM/Contents"
  printf 'app\n' > "$products/macshot.app.dSYM/Contents/marker"
  for n in 01 02 03 04 05 06 07 08 09 10 11; do
    mkdir -p "$store/9$n-oldcommit"
    touch -t "2026010100$n" "$store/9$n-oldcommit"
  done
  build_number=1000
  revision="work@abcdef0123"
  keep_dsyms
  check "this build's app dSYM is kept" test -f "$store/1000-abcdef0123/macshot.app.dSYM/Contents/marker"
  check "this build's OCR service dSYM is kept" test -d "$store/1000-abcdef0123/macshotOCR.xpc.dSYM"
  check_equal "ten builds are kept" 10 "$(find "$store" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')"
  check "the oldest build is dropped" test ! -e "$store/901-oldcommit"
  check "the second oldest build is dropped" test ! -e "$store/902-oldcommit"
  check "the newest old build is kept" test -d "$store/911-oldcommit"

  revision="work@abcdef0123-dirty"
  keep_dsyms
  check "a dirty build gets its own folder" \
    test -n "$(find "$store" -mindepth 1 -maxdepth 1 -name '1000-abcdef0123-dirty-*')"
  check "the clean build at that commit stays" test -d "$store/1000-abcdef0123"
}

# ── Runner ────────────────────────────────────────────────────────────────────
for test_function in $(declare -F | awk '$3 ~ /^test_/ { print $3 }'); do
  "$test_function"
done
echo "build-local.sh tests: $passed passed, $failed failed"
(( failed == 0 ))
