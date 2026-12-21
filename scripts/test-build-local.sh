#!/bin/bash
# Tests for scripts/build-local.sh that need no Xcode build. They source the
# script, which then only defines its functions, and drive those functions,
# and main itself, against small ad hoc signed bundles in a scratch folder.
# Everything that would reach outside it is stood in for: xcodebuild,
# lsappinfo, osascript, lsregister, open, security, xcode-select and df. The
# tests never touch LaunchServices, the keychain, a running app or
# /Applications.
#
#   scripts/test-build-local.sh
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=scripts/build-local.sh
source scripts/build-local.sh

scratch=$(mktemp -d "${TMPDIR:-/tmp}/macshot-build-local-tests.XXXXXX")
passed=0
failed=0

# The EXIT trap: cleans up, and fails a run that stopped before its last
# test. As in build-local.sh, the status alone can't tell after a `set -u`
# error: such a run used to exit 0 with FAIL lines printed and most tests
# never run. Only the runner, at the end of this file, sets $tests_finished.
# The trap runs with the redirections of the command that stopped, so what
# it says goes to this script's own stderr, kept open as 3.
tests_finished=0
exec 3>&2
on_tests_exit() { # <scratch folder>
  local status=$?
  rm -rf "${1:?}"
  if (( ! tests_finished )); then
    echo "build-local.sh tests: stopped early in ${test_function:-the setup}, after $passed passed and $failed failed" >&3
    if (( status == 0 )); then status=1; fi
  fi
  exit "$status"
}
trap 'on_tests_exit "$scratch"' EXIT

# $scratch is in $TMPDIR, which build_product_roots counts as a build folder,
# so every scratch install folder would read as a stale build and be
# unregistered anyway: the tests of the installed, staging and previous
# copies would pass without the clauses they check. Here, as /Applications
# is in production, they are not build folders.
eval "real_$(declare -f is_stale_build_product)"
is_stale_build_product() { # <path> <roots>
  local scratch_root
  scratch_root=$(physical_path "$scratch")
  case $1 in "$scratch_root"/Applications/*|"$scratch_root"/main/Applications/*) return 1 ;; esac
  real_is_stale_build_product "$@"
}

# A stand-in lsregister: -dump prints $scratch/lsdump.txt, anything else is
# recorded in $scratch/lsregister.calls and in the event log, $scratch/events.
# The harness never runs the real one.
MACSHOT_LSREGISTER="$scratch/fake-lsregister"
cat > "$MACSHOT_LSREGISTER" <<'FAKE'
#!/bin/bash
here=$(dirname "$0")
if [[ $1 == -dump ]]; then cat "$here/lsdump.txt" 2>/dev/null; exit 0; fi
printf '%s\n' "$*" >> "$here/lsregister.calls"
printf 'lsregister %s\n' "$*" >> "$here/events"
if [[ $* == *"/refuse/"* ]]; then exit 1; fi  # an unregistration lsregister refuses
FAKE
chmod +x "$MACSHOT_LSREGISTER"

# The stand-ins append what they are asked to do to $scratch/events, so the
# tests of main can check the order of quitting, installing, registering
# and opening.
record_event() { printf '%s\n' "$*" >> "$scratch/events"; }
lock_state() { if [[ -L $1 ]]; then echo held; else echo free; fi; }
installed_build() { cat "${installed:-/nonexistent}/Contents/Resources/built" 2>/dev/null || echo none; }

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
  plist_set "$app/Contents/Info.plist" MacshotDockShowsOpenEditors bool true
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

  app="$scratch/oauth-after-nameless/macshot.app"
  make_app "$app" "$id"
  /usr/libexec/PlistBuddy -c "Add :CFBundleURLTypes array" -c "Add :CFBundleURLTypes:0 dict" \
    -c "Add :CFBundleURLTypes:0:CFBundleURLSchemes array" "$app/Contents/Info.plist"
  add_url_type "$app" 1 "Google OAuth"
  resign "$app"
  if output=$(verify_bundle "$app" "$id" offline 2>&1); then fail "Google OAuth after a nameless URL type passes"; else pass; fi
  check_contains "every URL type is checked" "Google OAuth URL type" "$output"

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

  # The next run trusts the installed copy's Dock state only with this key.
  app="$scratch/dock-rule/macshot.app"
  make_app "$app" "$id"
  /usr/libexec/PlistBuddy -c "Delete :MacshotDockShowsOpenEditors" "$app/Contents/Info.plist"
  resign "$app"
  if output=$(verify_bundle "$app" "$id" normal 2>&1); then fail "an app without the Dock rule key passes"; else pass; fi
  check_contains "a missing Dock rule key is reported" "doesn't declare MacshotDockShowsOpenEditors" "$output"
  plist_set "$app/Contents/Info.plist" MacshotDockShowsOpenEditors bool false
  resign "$app"
  if verify_bundle "$app" "$id" normal >/dev/null 2>&1; then fail "an app whose Dock rule key is false passes"; else pass; fi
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
  git -C "$repo" config status.showUntrackedFiles no
  check_equal "even where git status hides untracked files" "work@$commit-dirty" "$(cd "$repo" && source_revision)"
  git -C "$repo" config --unset status.showUntrackedFiles
  rm "$repo/New.swift"
  git -C "$repo" checkout -q --detach
  check_equal "a detached HEAD" "detached@$commit" "$(cd "$repo" && source_revision)"
}

# ── keep_dsyms ────────────────────────────────────────────────────────────────
test_keep_dsyms() {
  local products store n first second
  variant=normal
  configure_variant
  derived="$scratch/dsyms"
  products="$derived/Build/Products/Release"
  store="$derived/dSYMs"
  mkdir -p "$products/macshot.app.dSYM/Contents" "$products/macshotOCR.xpc.dSYM/Contents"
  printf 'first\n' > "$products/macshot.app.dSYM/Contents/marker"
  for n in 01 02 03 04 05 06 07 08 09 10 11; do
    mkdir -p "$store/9$n-oldcommit-20260101-0000$n"
    touch -t "2026010100$n" "$store/9$n-oldcommit-20260101-0000$n"
  done
  build_number=1000
  revision="work@abcdef0123"
  keep_dsyms
  first=$dsym_folder
  check_contains "the folder names the build and commit" "/1000-abcdef0123-" "$first"
  check "this build's app dSYM is kept" test -f "$first/macshot.app.dSYM/Contents/marker"
  check "this build's OCR service dSYM is kept" test -d "$first/macshotOCR.xpc.dSYM"
  check_equal "ten builds are kept" 10 "$(find "$store" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')"
  check "the oldest build is dropped" test ! -e "$store/901-oldcommit-20260101-000001"
  check "the second oldest build is dropped" test ! -e "$store/902-oldcommit-20260101-000002"
  check "the newest old build is kept" test -d "$store/911-oldcommit-20260101-000011"

  # A rebuild at the same build and commit (--universal, say) has other
  # UUIDs: it gets a folder of its own and leaves the first build's alone.
  printf 'second\n' > "$products/macshot.app.dSYM/Contents/marker"
  keep_dsyms
  second=$dsym_folder
  check "a rebuild at the same commit gets its own folder" test "$second" != "$first"
  check_equal "and leaves the earlier build's dSYMs as they were" first \
    "$(cat "$first/macshot.app.dSYM/Contents/marker")"
  check_equal "the rebuild's dSYMs are its own" second "$(cat "$second/macshot.app.dSYM/Contents/marker")"

  revision="work@abcdef0123-dirty"
  keep_dsyms
  check_contains "a dirty build says so" "/1000-abcdef0123-dirty-" "$dsym_folder"

  # However many builds follow (--build-only, dirty), the installed build's
  # dSYMs stay: its crash reports must remain symbolicatable.
  dsym_folder=$first
  mark_installed_dsyms
  for n in 1 2 3 4 5 6 7 8 9 10 11 12; do keep_dsyms; done
  check "the installed build's dSYMs are never dropped" test -f "$first/macshot.app.dSYM/Contents/marker"
  check_equal "the ten newest builds and the installed one are kept" 11 \
    "$(find "$store" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')"
  check "an older build that isn't installed is dropped" test ! -e "$second"
  check_equal "the marker stays" "${first##*/}" "$(cat "$store/.installed")"
}

# ── build_app's xcodebuild arguments ─────────────────────────────────────────
# Stands in for xcodebuild. -version and -checkFirstLaunchStatus answer from
# $fake_xcode_version and $fake_first_launch_status (for --setup); a build
# records its arguments, one per line, and creates the product build_app
# looks for: an empty folder, or with $fake_build_makes_app (the tests of
# main) an app shaped like macshot's that signs and verifies, with dSYMs.
fake_xcode_version="27.2"
fake_xcode_version_status=0
fake_first_launch_status=0
fake_build_makes_app=0
xcodebuild() {
  local argument previous="" derived_data="" products
  case ${1:-} in
    -version)
      if (( fake_xcode_version_status )); then
        echo "You have not agreed to the Xcode license agreements." >&2
        return "$fake_xcode_version_status"
      fi
      printf 'Xcode %s\nBuild version 27B52\n' "$fake_xcode_version"; return 0 ;;
    -checkFirstLaunchStatus) return "$fake_first_launch_status" ;;
  esac
  printf '%s\n' "$@" > "$scratch/xcodebuild.args"
  for argument in "$@"; do
    if [[ $previous == -derivedDataPath ]]; then derived_data=$argument; fi
    previous=$argument
  done
  products="$derived_data/Build/Products/Release"
  mkdir -p "$products/$app_name.app"
  if (( fake_build_makes_app )); then
    make_app "$products/$app_name.app" "$bundle_id"
    mkdir -p "$products/$app_name.app/Contents/Resources" "$products/$app_name.app.dSYM/Contents" \
      "$products/macshotOCR.xpc.dSYM/Contents"
    echo "build $build_number" > "$products/$app_name.app/Contents/Resources/built"
    record_event "build (build lock: $(lock_state "$derived_data/.build-local.lock"), install lock: $(lock_state "$(install_lock)"))"
  fi
}

has_argument() { grep -qxF -- "$1" "$scratch/xcodebuild.args"; }
lacks_argument() { ! has_argument "$1"; }
argument_after() { awk -v flag="$1" 'found { print; exit } $0 == flag { found = 1 }' "$scratch/xcodebuild.args"; }

setup_build() { # <variant>
  variant=$1
  configure_variant
  derived="$scratch/build-$1"
  version=4.5.0
  build_number=1063
  revision="work@0123456789"
}

test_build_app_for_this_mac() {
  setup_build normal
  universal=0
  archs=arm64
  build_app >/dev/null
  check_equal "builds for one architecture" "platform=macOS,arch=arm64" "$(argument_after -destination)"
  check "sets ARCHS" has_argument ARCHS=arm64
  check "builds only the active architecture" has_argument ONLY_ACTIVE_ARCH=YES
  check "uses only the pinned package versions" has_argument -onlyUsePackageVersionsFromResolvedFile
  check "adds a timing summary" has_argument -showBuildTimingSummary
  check "the first build fetches its packages" lacks_argument -skipPackageUpdates
  check "never signs inside xcodebuild" has_argument CODE_SIGNING_ALLOWED=NO
  check "stamps the version" has_argument MARKETING_VERSION=4.5.0
  check "stamps the build number" has_argument CURRENT_PROJECT_VERSION=1063
  check "the normal variant keeps the project's identity" lacks_argument MACSHOT_BUNDLE_ID=com.sw33tlie.macshot.offline
  check_equal "the product is where signing looks" "$derived/Build/Products/Release/macshot.app" "$app"

  mkdir -p "$derived/SourcePackages/checkouts"
  build_app >/dev/null
  check "a rebuild with the same pins skips package updates" has_argument -skipPackageUpdates
  echo "an older Package.resolved" > "$derived/.package-pins"
  build_app >/dev/null
  check "changed pins fetch the packages again" lacks_argument -skipPackageUpdates
}

test_build_app_universal() {
  setup_build normal
  universal=1
  archs=$(target_archs)
  build_app >/dev/null
  check_equal "a universal build targets every architecture" "generic/platform=macOS" "$(argument_after -destination)"
  check "a universal build doesn't narrow ARCHS" lacks_argument "ARCHS=$archs"
  check_equal "a universal build expects both architectures" "arm64 x86_64" "$archs"
}

test_build_app_offline() {
  setup_build offline
  universal=0
  archs=arm64
  build_app >/dev/null
  check "selects the offline bundle id through MACSHOT_BUNDLE_ID" has_argument MACSHOT_BUNDLE_ID=com.sw33tlie.macshot.offline
  check "selects the offline name through MACSHOT_PRODUCT_NAME" has_argument "MACSHOT_PRODUCT_NAME=macshot Offline"
  # shellcheck disable=SC2016 # an Xcode setting, not a shell expansion
  check "compiles the upload code out" has_argument 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) OFFLINE'
  check_equal "overrides no product name or id for every target, the OCR service's included" "" \
    "$(grep -E '^PRODUCT_(NAME|BUNDLE_IDENTIFIER)=' "$scratch/xcodebuild.args" || true)"
  check_equal "the offline product" "$derived/Build/Products/Release/macshot Offline.app" "$app"
}

test_target_archs() {
  local native=x86_64
  if [[ $(sysctl -n hw.optional.arm64 2>/dev/null) == 1 ]]; then native=arm64; fi
  universal=0
  check_equal "this Mac's architecture by default" "$native" "$(target_archs)"
  universal=1
  check_equal "both with --universal" "arm64 x86_64" "$(target_archs)"
}

test_verify_bundle_architectures() {
  local app="$scratch/archs/macshot.app" output true_archs
  make_app "$app" com.example.macshot
  # The fake app's executable is a copy of /usr/bin/true.
  true_archs=$(lipo -archs /usr/bin/true | awk '{ for (i = NF; i > 0; i--) printf "%s ", $i }')
  check "matching architectures in any order pass" \
    verify_bundle "$app" com.example.macshot normal "$true_archs"
  if output=$(verify_bundle "$app" com.example.macshot normal "arm64" 2>&1); then
    fail "an executable built for other architectures passes"
  else
    pass
  fi
  check_contains "other architectures are reported" "expected arm64" "$output"
}

# ── Locks ─────────────────────────────────────────────────────────────────────
test_locks() {
  local lock="$scratch/locks/build.lock" other="$scratch/locks/other.lock" dead output
  mkdir -p "$scratch/locks"
  held_locks=()
  check "a free lock is taken" acquire_lock "$lock" "build/local"
  check_equal "the lock names this run" "$$" "$(readlink "$lock")"
  if output=$(acquire_lock "$lock" "build/local" 2>&1); then fail "a lock held by a live run is taken twice"; else pass; fi
  check_contains "the run holding it is named" "(pid $$) is using build/local" "$output"
  release_locks
  check "release removes the lock" test ! -L "$lock"

  ( exit 0 ) & dead=$!
  wait "$dead"
  ln -s "$dead" "$lock"
  check "a lock left by a run that died is taken over" acquire_lock "$lock" "build/local"
  check_equal "and then names this run" "$$" "$(readlink "$lock")"
  check "the takeover leaves no guard behind" test ! -L "$lock.takeover"
  release_locks
  ln -s 1 "$lock"
  check "a lock whose pid now belongs to another program is taken over" acquire_lock "$lock" "build/local"
  release_locks

  # Another run found the same stale lock and is taking it over.
  ln -s "$dead" "$lock"
  ln -s 1 "$lock.takeover"
  if output=$(acquire_lock "$lock" "build/local" 2>&1); then fail "a lock is taken over during another takeover"; else pass; fi
  check_contains "says another run took it" "took it first" "$output"
  check_equal "the stale lock is left to that takeover" "$dead" "$(readlink "$lock")"
  # A guard left behind by a run that died during its takeover is left to
  # the user: two runs that both found it old could each remove it and take
  # the lock.
  touch -h -t 202601010000 "$lock.takeover"
  if output=$(acquire_lock "$lock" "build/local" 2>&1); then fail "a run removes an old takeover guard"; else pass; fi
  check_contains "says how to clear it" "was left by a stopped run; remove it if no scripts/build-local.sh is running" "$output"
  check "and keeps it" test -L "$lock.takeover"
  rm -f "$lock.takeover"
  check "once it is removed, the stale lock is taken over" acquire_lock "$lock" "build/local"
  release_locks

  # A run that took the lock while this one was deciding keeps it.
  ln -s "$$" "$lock"
  if take_over_lock "$lock" "$dead"; then fail "a takeover replaces a lock taken meanwhile"; else pass; fi
  check_equal "the lock still names the run that took it" "$$" "$(readlink "$lock")"
  rm -f "$lock"

  # ln would put the link inside a folder and seem to succeed.
  mkdir "$lock"
  if output=$(acquire_lock "$lock" "build/local" 2>&1); then fail "a folder at the lock path counts as a free lock"; else pass; fi
  check_contains "a folder at the lock path is reported" "is a folder, not a lock" "$output"
  check_equal "nothing is put inside it" "" "$(ls -A "$lock")"
  rmdir "$lock"

  ln -s 1 "$other"
  held_locks=("$other")
  release_locks
  check "release leaves other runs' locks alone" test -L "$other"
}

# Eight runs find the same stale lock at once. Each records whether it got
# the lock; the one that did holds it until all have tried.
test_locks_under_contention() {
  local lock="$scratch/locks/contended.lock" results="$scratch/locks/results" dead n
  mkdir -p "$scratch/locks"
  : > "$results"
  ( exit 0 ) & dead=$!
  wait "$dead"
  ln -s "$dead" "$lock"
  for n in 1 2 3 4 5 6 7 8; do
    (
      held_locks=()
      if acquire_lock "$lock" "build/local" 2>/dev/null; then
        echo won >> "$results"
        for _ in $(seq 300); do
          if (( $(grep -c . "$results") >= 8 )); then break; fi
          command sleep 0.1
        done
        release_locks
      else
        echo lost >> "$results"
      fi
    ) &
  done
  wait
  check_equal "one of eight runs taking over a stale lock at once gets it" 1 "$(grep -c won "$results" || true)"
  check_equal "the other seven are turned away" 7 "$(grep -c lost "$results" || true)"
  check "the run that got it released it" test ! -L "$lock"
}

# ── Running copies, quitting and installing ───────────────────────────────────
# A pretend running copy, seen through lsappinfo, running from
# $running_copy. $scratch/app-state is "stopped", "never" (ignores quit) or
# how many more polls it keeps running once a quit request has arrived
# through osascript. It shows in the Dock (type Foreground: a window is
# open) after fake_open_window. Its Info.plist declares the Dock rule
# (DockPresence) unless fake_older_build takes the key out.
running_copy="$scratch/DerivedData/macshot-x/Build/Products/Debug/macshot.app"

fake_app_state() { # <state>
  echo "$1" > "$scratch/app-state"
  rm -f "$scratch/quit-requested" "$scratch/app-type"
  : > "$scratch/osascript.calls"
  rm -rf "$running_copy"
  mkdir -p "$running_copy/Contents"
  plist_set "$running_copy/Contents/Info.plist" MacshotDockShowsOpenEditors bool true
}

fake_open_window() { echo Foreground > "$scratch/app-type"; }

# A copy built before macshot kept every open image editor in the Dock.
fake_older_build() {
  /usr/libexec/PlistBuddy -c "Delete :MacshotDockShowsOpenEditors" "$running_copy/Contents/Info.plist" >/dev/null
}

lsappinfo() {
  local state
  state=$(cat "$scratch/app-state" 2>/dev/null || echo stopped)
  case $1 in
    find)
      if [[ $state == stopped ]]; then return 0; fi
      if [[ -f $scratch/quit-requested && $state != never ]]; then
        if (( state <= 0 )); then echo stopped > "$scratch/app-state"; return 0; fi
        echo $((state - 1)) > "$scratch/app-state"
      fi
      echo 'ASN:0x0-0x5f05f-"macshot":'
      ;;
    info)
      # As macOS 27 prints them: -only leaves the other fields [ NULL ].
      if [[ ${3:-} == applicationtype ]]; then
        printf '[ NULL ]  [ NULL ]  \n    bundleID=[ NULL ] \n    bundle path=[ NULL ] \n'
        printf ' !cgsConnection !signalled type="%s" flavor=[ NULL ]  Version=[ NULL ]  Arch=!!none \n' \
          "$(cat "$scratch/app-type" 2>/dev/null || echo UIElement)"
        return 0
      fi
      echo '[ NULL ]  ASN:0x0-0x5f05f: '
      printf '    bundle path="%s"\n' "$running_copy"
      ;;
  esac
}

osascript() {
  cat > "$scratch/osascript.script"
  printf '%s\n' "$*" >> "$scratch/osascript.calls"
  if [[ -f $scratch/automation-denied ]]; then
    echo "execution error: Not authorized to send Apple events to macshot. (-1743)" >&2
    return 1
  fi
  record_event "quit requested (installed: $(installed_build))"
  touch "$scratch/quit-requested"
}

sleep() { :; }  # the quit loop's one-second polls

# The process table: empty unless a test lists "pid command line" there.
pgrep() { cat "$scratch/processes" 2>/dev/null || true; }

# lsappinfo finds nothing (status 0) when it can't reach the login session,
# from a shell outside it. A copy of this bundle id in the process table
# still counts as running; a probe build sharing the app's name doesn't.
test_a_copy_lsappinfo_misses_still_counts_as_running() {
  setup_install
  fake_app_state stopped
  plist_set "$running_copy/Contents/Info.plist" CFBundleIdentifier string "$bundle_id"
  printf '4242 %s/Contents/MacOS/%s\n' "$running_copy" "$app_name" > "$scratch/processes"
  check "a copy in the process table is running" app_is_running
  plist_set "$running_copy/Contents/Info.plist" CFBundleIdentifier string com.example.probe
  if app_is_running; then fail "a probe build with the same name counts as running"; else pass; fi
  rm -f "$scratch/processes"
  if app_is_running; then fail "an empty process table reads as running"; else pass; fi
}

setup_install() {
  variant=normal
  configure_variant
  bundle_id=com.example.install-test  # never a real app's id, even if a stub were missing
  install_dir="$scratch/Applications"
  installed="$install_dir/$app_name.app"
  derived="$scratch/install-build"
  app="$derived/Build/Products/Release/$app_name.app"
  rm -rf "$install_dir" "$derived"
  make_app "$app" "$bundle_id"
  echo new > "$app/Contents/marker"
  quit_consent=0
  is_interactive() { return 1; }
}

calls_to_osascript() { grep -c . "$scratch/osascript.calls" || true; }

test_install_when_nothing_runs() {
  setup_install
  fake_app_state stopped
  mkdir -p "$installed/Contents"
  echo old > "$installed/Contents/marker"
  if install_app >/dev/null; then pass; else fail "installing over a stopped copy fails"; fi
  check_equal "the new build replaces the old one" new "$(cat "$installed/Contents/marker")"
  check "no staging folder is left" test ! -e "$install_dir/.$app_name.app.installing"
  check "no previous copy is left" test ! -e "$install_dir/.$app_name.app.previous"
  check_equal "nothing was running" 0 "$was_running"
  check_equal "nothing was asked to quit" 0 "$(calls_to_osascript)"
}

test_install_quits_a_running_copy_with_consent() {
  local output
  setup_install
  quit_consent=1
  fake_app_state 2
  if output=$(install_app 2>&1); then pass; else fail "installing after a graceful quit fails: $output"; fi
  check_equal "it is installed" new "$(cat "$installed/Contents/marker")"
  check_contains "says it is quitting" "Quitting macshot" "$output"
  check_contains "names where the copy runs from, also with --quit" "DerivedData/macshot-x" "$output"
  check_equal "the quit request names the bundle id" "- com.example.install-test" "$(head -1 "$scratch/osascript.calls")"
  check_contains "the request quits through the app, not a signal" "tell application id targetID to quit" \
    "$(cat "$scratch/osascript.script")"
  check_contains "the request never launches a stopped app" "if application id targetID is running then" \
    "$(cat "$scratch/osascript.script")"
  install_app >/dev/null 2>&1 || true
  check_equal "a later install finds it stopped" 0 "$was_running"
}

test_install_asks_on_a_terminal() {
  local output
  setup_install
  is_interactive() { return 0; }
  fake_app_state 0
  if output=$(install_app 2>&1 <<<"n"); then fail "a no still installs"; else pass; fi
  check "a no installs nothing" test ! -e "$installed"
  check_equal "a no quits nothing" 0 "$(calls_to_osascript)"
  check_contains "the question names where it runs from" "DerivedData/macshot-x" "$output"
  if output=$(install_app 2>&1 <<<"y"); then pass; else fail "a yes doesn't install: $output"; fi
  check_equal "a yes installs" new "$(cat "$installed/Contents/marker")"
}

test_install_stops_without_consent_or_terminal() {
  local output
  setup_install
  fake_app_state never
  if output=$(install_app 2>&1); then fail "installs over a running copy without consent"; else pass; fi
  check_contains "points at --quit" "--quit" "$output"
  check_equal "quits nothing" 0 "$(calls_to_osascript)"
  check "installs nothing" test ! -e "$installed"
}

test_quit_gives_up_without_killing() {
  local output
  setup_install
  quit_consent=1
  fake_app_state never
  if output=$(MACSHOT_QUIT_TIMEOUT=12 install_app 2>&1); then fail "installs while the app is still running"; else pass; fi
  check_contains "explains the timeout" "still running after 12 s" "$output"
  check_equal "asks again every five seconds" 3 "$(calls_to_osascript)"
  check "installs nothing" test ! -e "$installed"
}

test_quit_stops_when_automation_is_refused() {
  local output
  setup_install
  quit_consent=1
  fake_app_state never
  touch "$scratch/automation-denied"
  if output=$(MACSHOT_QUIT_TIMEOUT=60 install_app 2>&1); then fail "installs although the quit request was refused"; else pass; fi
  rm -f "$scratch/automation-denied"
  check_contains "points at the Automation setting" "Privacy & Security › Automation" "$output"
  check_equal "gives up at once instead of waiting out the timeout" 1 "$(calls_to_osascript)"
  check "installs nothing" test ! -e "$installed"
}

# ── A copy with a window open ─────────────────────────────────────────────────
# Quitting closes an image editor without asking to save, so --quit and a
# yes given before the build don't cover a copy with a window open.
test_application_type() {
  check_equal "macOS 27's format" Foreground \
    "$(lsappinfo() { printf ' !cgsConnection !signalled type="Foreground" flavor=3 Version="1" \n'; }; application_type ASN:0x0-0x1)"
  check_equal "the older format" UIElement \
    "$(lsappinfo() { printf '"LSBundlePath"="/x.app"\n"ApplicationType"="UIElement"\n'; }; application_type ASN:0x0-0x1)"
  check_equal "a copy that has quit meanwhile" "" \
    "$(lsappinfo() { printf '[ NULL ]  [ NULL ]  \n !cgsConnection !signalled type=[ NULL ] flavor=[ NULL ] \n'; }; application_type ASN:0x0-0x1)"
}

test_a_window_open_is_asked_about_even_with_quit() {
  local output
  setup_install
  quit_consent=1  # --quit
  is_interactive() { return 0; }
  fake_app_state 0
  fake_open_window
  if output=$(install_app 2>&1 <<<"n"); then fail "--quit quits a copy with a window open without asking"; else pass; fi
  check_contains "names the copy with the window" "macshot.app  (a window is open)" "$output"
  check_contains "says what quitting loses" "an image editor's unsaved capture and annotations are lost" "$output"
  check_contains "asks" "Quit it anyway? [y/N]" "$output"
  check_equal "a no quits nothing" 0 "$(calls_to_osascript)"
  check "a no installs nothing" test ! -e "$installed"
  if output=$(install_app 2>&1 <<<"y"); then pass; else fail "a yes to quitting anyway doesn't install: $output"; fi
  check_equal "a yes quits it" 1 "$(calls_to_osascript)"
  check_equal "a yes installs" new "$(cat "$installed/Contents/marker")"
}

test_a_window_open_stops_without_a_terminal() {
  local output
  setup_install
  quit_consent=1  # --quit
  fake_app_state never
  fake_open_window
  if output=$(install_app 2>&1); then fail "--quit without a terminal quits a copy with a window open"; else pass; fi
  check_contains "says what to do" "Save or close its windows, then run this again (nothing was installed)" "$output"
  check_equal "quits nothing" 0 "$(calls_to_osascript)"
  check "installs nothing" test ! -e "$installed"
  if output=$(uninstall_app 2>&1); then fail "--uninstall --quit quits a copy with a window open"; else pass; fi
  check_contains "uninstalling stops too" "(nothing was removed)" "$output"
  check_equal "uninstalling quits nothing" 0 "$(calls_to_osascript)"
}

test_a_yes_before_the_build_doesnt_cover_a_window_opened_since() {
  local output
  setup_install
  is_interactive() { return 0; }
  fake_app_state 0
  if confirm_quit_before_build <<<"y" > "$scratch/before-build.out" 2>&1; then pass; else
    fail "a yes before the build stops it: $(cat "$scratch/before-build.out")"
  fi
  check_contains "the question says where a take goes" "keeps its take only in macshot's recordings" \
    "$(cat "$scratch/before-build.out")"
  check_equal "the yes is consent to quit it" 1 "$quit_consent"
  fake_open_window  # an editor opened during the build
  if output=$(install_app 2>&1 <<<"n"); then fail "a yes before the build covers a window opened since"; else pass; fi
  check_contains "asks again" "Quit it anyway? [y/N]" "$output"
  check_equal "quits nothing" 0 "$(calls_to_osascript)"
  check "installs nothing" test ! -e "$installed"
}

test_a_window_open_before_the_build() {
  local output
  setup_install
  quit_consent=1  # --quit
  fake_app_state never
  fake_open_window
  if output=$(confirm_quit_before_build 2>&1); then fail "--quit without a terminal builds for a copy with a window open"; else pass; fi
  check_contains "stops before the build" "--quit doesn't cover them (nothing was built)" "$output"
  is_interactive() { return 0; }
  if output=$(confirm_quit_before_build 2>&1 </dev/null); then pass; else fail "on a terminal the build stops: $output"; fi
  check_contains "on a terminal, says it will ask again" "you'll be asked again just before it quits" "$output"
  check_equal "and quits nothing yet" 0 "$(calls_to_osascript)"
}

# ── A copy that may have a window open ────────────────────────────────────────
# A build that declares MacshotDockShowsOpenEditors stays in the Dock while
# any image editor is open, minimized included. An older build leaves the
# Dock when a capture ends while an editor is minimized, and stays out of it
# for the editors opened after, so out of the Dock it may still have one.
test_window_state() {
  local asn='ASN:0x0-0x5f05f-"macshot":'
  setup_install
  fake_app_state 0
  check_equal "out of the Dock, a build with the Dock rule has no window open" none "$(window_state "$asn")"
  check_equal "so no copy has one" "" "$(open_window_state)"
  fake_open_window
  check_equal "in the Dock, a window is open" open "$(window_state "$asn")"
  fake_older_build
  check_equal "an older build in the Dock has one open too" open "$(window_state "$asn")"
  check_equal "and that is what is reported" open "$(open_window_state)"
  fake_app_state 0
  fake_older_build
  check_equal "out of the Dock, an older build may have an editor open" unknown "$(window_state "$asn")"
  check_equal "and that is what is reported" unknown "$(open_window_state)"
  plist_set "$running_copy/Contents/Info.plist" MacshotDockShowsOpenEditors bool false
  check_equal "a key that is false is no rule" unknown "$(window_state "$asn")"
  fake_app_state 0
  check_equal "a copy that can't be located may have one" unknown "$(window_state "$asn" "")"
  check_equal "so may a copy whose bundle is gone" unknown "$(window_state "$asn" "$scratch/gone/macshot.app")"
  check_equal "with two copies, an open window is reported first" open \
    "$(running_asns() { printf 'a\nb\n'; }; window_state() { if [[ $1 == a ]]; then echo unknown; else echo open; fi; }; open_window_state)"
  check_equal "and an older build is reported over one without a window" unknown \
    "$(running_asns() { printf 'a\nb\n'; }; window_state() { if [[ $1 == a ]]; then echo none; else echo unknown; fi; }; open_window_state)"
}

test_an_older_build_is_asked_about_even_with_quit() {
  local output
  setup_install
  quit_consent=1  # --quit
  is_interactive() { return 0; }
  fake_app_state 0
  fake_older_build
  if output=$(install_app 2>&1 <<<"n"); then fail "--quit quits an older build without asking"; else pass; fi
  check_contains "names the older build" "macshot.app  (an older build: an image editor may be open)" "$output"
  check_contains "says why it asks" "this script can't tell whether one is" "$output"
  check_contains "says what quitting loses" "its unsaved capture and annotations are lost" "$output"
  check_contains "asks" "Quit it anyway? [y/N]" "$output"
  check_equal "a no quits nothing" 0 "$(calls_to_osascript)"
  check "a no installs nothing" test ! -e "$installed"
  if output=$(install_app 2>&1 <<<"y"); then pass; else fail "a yes to quitting an older build doesn't install: $output"; fi
  check_equal "a yes quits it" 1 "$(calls_to_osascript)"
  check_equal "a yes installs" new "$(cat "$installed/Contents/marker")"
}

test_an_older_build_stops_without_a_terminal() {
  local output
  setup_install
  quit_consent=1  # --quit
  fake_app_state never
  fake_older_build
  if output=$(install_app 2>&1); then fail "--quit without a terminal quits an older build"; else pass; fi
  check_contains "says what to do" "quit it from its menu bar icon, then run this again (nothing was installed)" "$output"
  check_equal "quits nothing" 0 "$(calls_to_osascript)"
  check "installs nothing" test ! -e "$installed"
  if output=$(uninstall_app 2>&1); then fail "--uninstall --quit quits an older build"; else pass; fi
  check_contains "uninstalling stops too" "(nothing was removed)" "$output"
  if output=$(confirm_quit_before_build 2>&1); then fail "--quit without a terminal builds for an older build"; else pass; fi
  check_contains "stops before the build" "--quit doesn't cover an" "$output"
  is_interactive() { return 0; }
  if output=$(confirm_quit_before_build 2>&1 </dev/null); then pass; else fail "on a terminal the build stops: $output"; fi
  check_contains "on a terminal, says it will ask again" \
    "It may have an image editor open: you'll be asked again just before it quits" "$output"
  check_equal "and quits nothing yet" 0 "$(calls_to_osascript)"
}

test_a_copy_with_the_dock_rule_out_of_the_dock_is_not_asked_again() {
  local output
  setup_install
  quit_consent=1  # --quit
  is_interactive() { return 0; }
  fake_app_state 0
  if output=$(install_app 2>&1 </dev/null); then pass; else fail "--quit doesn't quit a copy without a window: $output"; fi
  check "says nothing about windows" test -z "$(grep -e "Quit it anyway" -e "(a window is open)" -e "older build" <<<"$output" || true)"
  check_equal "it is quit" 1 "$(calls_to_osascript)"
  check_equal "and the build installed" new "$(cat "$installed/Contents/marker")"
}

test_uninstall() {
  local output installed_path
  setup_install
  mkdir -p "$installed/Contents"
  installed_path="$(physical_path "$install_dir")/$app_name.app"
  fake_launchservices "$installed_path"
  fake_app_state never
  if output=$(uninstall_app 2>&1); then fail "uninstalls a running app without consent"; else pass; fi
  check "the running app stays installed" test -d "$installed"
  check_equal "nothing is unregistered while it runs" "" "$(cat "$scratch/lsregister.calls")"
  fake_app_state stopped
  output=$(uninstall_app 2>&1)
  check "uninstall removes the app" test ! -e "$installed"
  check_contains "uninstall mentions the kept data" "Library/Containers/com.example.install-test" "$output"
  check "uninstall unregisters the installed app" grep -qxF -- "-u $installed_path" "$scratch/lsregister.calls"
  check "uninstall registers nothing" test -z "$(grep -e '^-f' "$scratch/lsregister.calls" || true)"
}

# ── LaunchServices ────────────────────────────────────────────────────────────
dump_record() { # <path> <identifier> [missing]: one bundle record, as lsregister -dump prints it
  echo "--------------------------------------------------------------------------------"
  echo "bundle id:                  macshot (0x2d40)"
  if [[ ${3:-} == missing ]]; then
    echo 'Bundle node not found on disk: Error Domain=NSOSStatusErrorDomain Code=-43 "fnfErr: File not found"'
  fi
  echo "container:                  / (0x4)"
  echo "path:                       $1 (0x47c8)"
  echo "directory:                  ~/Library"
  echo "name:                       macshot"
  echo "identifier:                 $2"
  echo "version:                    3.5.2 ({length = 32, bytes = 0x03000000 00000000 05000000 00000000 })"
  echo "codeInfoID:                 $2"
  echo "executable:                 Contents/MacOS/macshot"
}

# Writes the dump for $bundle_id: the installed app plus copies elsewhere.
fake_launchservices() { # <installed path>
  local id=$bundle_id repo
  repo=$(git rev-parse --show-toplevel)
  : > "$scratch/lsregister.calls"
  {
    echo "Checking data integrity..."
    dump_record "$1" "$id"
    dump_record "$HOME/Library/Developer/Xcode/DerivedData/macshot-abc/Build/Products/Release/$app_name.app" "$id"
    dump_record "$repo/build/local/Build/Products/Release/$app_name.app" "$id"
    dump_record "/private/tmp/scratch/dd-localbuild/Build/Products/Debug/$app_name.app" "$id" missing
    dump_record "/Applications/Utilities/$app_name.app" "$id"
    dump_record "$HOME/Downloads/$app_name copy.app" "$id"
    dump_record "$HOME/Library/Developer/Xcode/DerivedData/refuse/$app_name.app" "$id"
    dump_record "$(dirname "$1")/.$app_name.app.installing" "$id" missing
    dump_record "$(dirname "$1")/.$app_name.app.previous" "$id" missing
    dump_record "$HOME/Library/Developer/Xcode/DerivedData/macshot-abc/Build/Products/Release/other.app" "$id.ocr"
    dump_record "$HOME/Library/Developer/Xcode/DerivedData/macshot-abc/Build/Products/Release/x.app" "com.example.other"
    echo "--------------------------------------------------------------------------------"
    echo "claim id:                   macshot Project (0x72b0)"
    echo "path:                       /ignored/claim/path"
  } > "$scratch/lsdump.txt"
}

test_registered_copies_reads_a_dump() {
  local copies
  setup_install
  fake_launchservices "/Applications/$app_name.app"
  copies=$(registered_copies "$scratch/lsdump.txt")
  check_equal "every record with the bundle id, paths intact" 9 "$(grep -c . <<<"$copies")"
  check "keeps spaces in paths and drops the record number" grep -qxF -- "$HOME/Downloads/$app_name copy.app" <<<"$copies"
  check "ignores other bundle ids, the OCR service's included" test -z "$(grep -e 'other.app' -e 'x.app' <<<"$copies" || true)"
  check "ignores claim records" test -z "$(grep -e '/ignored/' <<<"$copies" || true)"
}

test_launchservices_cleanup_after_install() {
  local output installed_path calls repo
  setup_install
  repo=$(git rev-parse --show-toplevel)
  mkdir -p "$installed"
  installed_path="$(physical_path "$install_dir")/$app_name.app"
  fake_launchservices "$installed_path"
  output=$(launchservices_cleanup)
  calls=$(cat "$scratch/lsregister.calls")
  check_equal "the build product is unregistered first" "-u $(physical_path "$app")" "$(head -1 <<<"$calls")"
  check "a DerivedData build is unregistered" \
    grep -qxF -- "-u $HOME/Library/Developer/Xcode/DerivedData/macshot-abc/Build/Products/Release/$app_name.app" <<<"$calls"
  check "a build in this repository is unregistered" \
    grep -qxF -- "-u $repo/build/local/Build/Products/Release/$app_name.app" <<<"$calls"
  check "a deleted temporary build is unregistered" \
    grep -qxF -- "-u /private/tmp/scratch/dd-localbuild/Build/Products/Debug/$app_name.app" <<<"$calls"
  check "a leftover staging copy is unregistered" \
    grep -qxF -- "-u $(dirname "$installed_path")/.$app_name.app.installing" <<<"$calls"
  check "a leftover previous copy is unregistered" \
    grep -qxF -- "-u $(dirname "$installed_path")/.$app_name.app.previous" <<<"$calls"
  check "another /Applications copy is never touched" \
    test -z "$(grep -F -e "/Applications/Utilities" <<<"$calls" || true)"
  check "a copy outside the build folders is left alone" test -z "$(grep -F -e "Downloads" <<<"$calls" || true)"
  check "the installed app isn't unregistered" test -z "$(grep -xF -e "-u $installed_path" <<<"$calls" || true)"
  check_equal "the installed app is registered last" "-f $installed_path" "$(tail -1 <<<"$calls")"
  check_contains "reports what it unregistered" "unregistered 5 stale build(s)" "$output"
  check_contains "lists what it left alone" "/Applications/Utilities/$app_name.app" "$output"
  check_contains "with the copy outside the build folders" "Downloads/$app_name copy.app" "$output"
  check_contains "reports what lsregister refused" "lsregister -u failed for 1 more" "$output"
}

test_launchservices_cleanup_without_lsregister() {
  local output
  setup_install
  output=$(MACSHOT_LSREGISTER="$scratch/no-such-lsregister" launchservices_cleanup)
  check_contains "a missing lsregister is reported, not fatal" "lsregister not found" "$output"
}

# ── --setup ───────────────────────────────────────────────────────────────────
# Stand-ins for the tools --setup asks; the harness never touches the
# keychain or the selected Xcode.
fake_developer_dir="/Applications/Xcode.app/Contents/Developer"
fake_free_kb=$((100 * 1048576))
fake_identities='  1) 0123456789ABCDEF0123456789ABCDEF01234567 "Apple Development: someone@example.com (ABCDE12345)"'
fake_valid_identities=$fake_identities

xcode-select() { [[ -n $fake_developer_dir ]] && printf '%s\n' "$fake_developer_dir"; }
df() { printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/disk3s5 994662584 1 %s 1%% /System/Volumes/Data\n' "$fake_free_kb"; }
# Without -v every identity, invalid ones marked (CSSMERR_…); with -v the
# valid ones only.
security() {
  [[ $1 == find-identity ]] || return 0
  if [[ ${2:-} == -v ]]; then
    printf '%s\n     valid identities found\n' "$fake_valid_identities"
  else
    printf '%s\n     identities found\n' "$fake_identities"
  fi
}
create_signing_identity() { echo created >> "$scratch/identity.calls"; }

reset_setup_fakes() {
  fake_developer_dir="/Applications/Xcode.app/Contents/Developer"
  fake_xcode_version="27.2"
  fake_xcode_version_status=0
  fake_first_launch_status=0
  fake_free_kb=$((100 * 1048576))
  fake_identities='  1) 0123456789ABCDEF0123456789ABCDEF01234567 "Apple Development: someone@example.com (ABCDE12345)"'
  fake_valid_identities=$fake_identities
  : > "$scratch/identity.calls"
}

# The full list also holds expired and revoked certificates, listed first
# when they are older, and codesign refuses them after a full build.
test_resolve_identity() {
  local expired valid local_identity
  expired='  1) 1111111111111111111111111111111111111111 "Apple Development: someone@example.com (ABCDE12345)" (CSSMERR_TP_CERT_EXPIRED)'
  valid='  2) 2222222222222222222222222222222222222222 "Apple Development: someone@example.com (ABCDE12345)"'
  local_identity='  3) 3333333333333333333333333333333333333333 "macshot Local Signing" (CSSMERR_TP_NOT_TRUSTED)'
  fake_identities="$expired"$'\n'"$valid"
  fake_valid_identities=$valid
  check_equal "an expired Apple identity listed first never wins" \
    2222222222222222222222222222222222222222 "$(unset MACSHOT_SIGN_IDENTITY; resolve_identity)"
  fake_identities=$expired
  fake_valid_identities=""
  check_equal "without a valid Apple identity the app is signed ad hoc" - "$(unset MACSHOT_SIGN_IDENTITY; resolve_identity)"
  fake_identities="$expired"$'\n'"$local_identity"
  check_equal "the local identity, untrusted by design, is used" \
    3333333333333333333333333333333333333333 "$(unset MACSHOT_SIGN_IDENTITY; resolve_identity)"
  fake_identities='  1) 4444444444444444444444444444444444444444 "Developer ID Application: Someone (ABCDE12345)" (CSSMERR_TP_CERT_REVOKED)'$'\n'"$valid"
  fake_valid_identities=$valid
  check_equal "a revoked Developer ID gives way to a valid Apple Development identity" \
    2222222222222222222222222222222222222222 "$(unset MACSHOT_SIGN_IDENTITY; resolve_identity)"
  check_equal "MACSHOT_SIGN_IDENTITY still wins" - "$(MACSHOT_SIGN_IDENTITY=- resolve_identity)"
  reset_setup_fakes
}

expect_preflight_failure() { # <description> <expected message>
  local output
  if output=$(setup_preflight 2>&1); then fail "$1: preflight passes"; else pass; fi
  check_contains "$1" "$2" "$output"
}

test_setup_preflight() {
  local output
  reset_setup_fakes
  if output=$(setup_preflight 2>&1); then pass; else fail "a ready Mac fails the preflight: $output"; fi
  check_contains "says it is ready" "Xcode 27.2, 100 GB free: ready to build." "$output"

  fake_developer_dir="/Library/Developer/CommandLineTools"
  expect_preflight_failure "the Command Line Tools are rejected" "xcode-select -s /Applications/Xcode.app"
  fake_developer_dir=""
  expect_preflight_failure "no selected Xcode is rejected" "No Xcode is selected"
  reset_setup_fakes
  fake_xcode_version="16.4"
  expect_preflight_failure "an old Xcode is rejected" "Xcode 16.4 is too old"
  reset_setup_fakes
  fake_xcode_version_status=69  # the license isn't accepted yet
  expect_preflight_failure "an Xcode that doesn't run is reported" "sudo xcodebuild -license accept"
  expect_preflight_failure "with what xcodebuild said" "You have not agreed to the Xcode license agreements."
  reset_setup_fakes
  fake_free_kb=$((3 * 1048576))
  expect_preflight_failure "a full disk is rejected" "Only 3 GB is free"
  reset_setup_fakes
  fake_first_launch_status=69  # what Xcode 27.2 reports on a Mac that builds fine
  if output=$(setup_preflight 2>&1); then pass; else fail "pending first-launch tasks stop the build"; fi
  check_contains "pending first-launch tasks are only a note" "sudo xcodebuild -runFirstLaunch" "$output"
}

test_setup_signing_identity() {
  local output
  reset_setup_fakes
  is_interactive() { return 1; }
  output=$(setup_signing_identity)
  check_equal "without a terminal, --setup itself is the consent" created "$(cat "$scratch/identity.calls")"
  check_contains "says what it changes first" "login keychain" "$output"
  check_contains "says how to undo it" 'security delete-identity -c "macshot Local Signing"' "$output"

  reset_setup_fakes
  is_interactive() { return 0; }
  output=$(setup_signing_identity <<<"n")
  check_equal "a no on a terminal creates nothing" "" "$(cat "$scratch/identity.calls")"
  check_contains "a no names the Apple identity signing instead" \
    "signed with the Apple identity 0123456789ABCDEF0123456789ABCDEF01234567" "$output"
  fake_identities=""
  fake_valid_identities=""
  output=$(setup_signing_identity <<<"n")
  check_contains "without one, a no explains the ad hoc fallback" "signed ad hoc" "$output"
  reset_setup_fakes
  setup_signing_identity <<<"" >/dev/null
  check_equal "Return on a terminal means yes" created "$(cat "$scratch/identity.calls")"

  reset_setup_fakes
  fake_identities+=$'\n  2) 89ABCDEF0123456789ABCDEF0123456789ABCDEF "macshot Local Signing"'
  output=$(setup_signing_identity)
  check_equal "an existing identity is kept" "" "$(cat "$scratch/identity.calls")"
  check_contains "and reported" "already in your keychain" "$output"

  reset_setup_fakes
  output=$(MACSHOT_SIGN_IDENTITY=- setup_signing_identity)
  check_equal "an explicit MACSHOT_SIGN_IDENTITY creates nothing" "" "$(cat "$scratch/identity.calls")"
}


test_setup_checklist() {
  local output
  setup_install
  output=$(setup_checklist 1)
  check_contains "says the app is running" "installed in $install_dir and running" "$output"
  check_contains "starts with Screen Recording" "Grant Screen Recording" "$output"
  check_contains "points at the runbook" "docs/fork.md" "$output"
  output=$(setup_checklist 0)
  check_contains "says when it wasn't opened" "(not opened: --no-open)" "$output"
}

# ── main, end to end ──────────────────────────────────────────────────────────
# Runs the whole script with the stand-ins above, in a subshell, with test
# bundle ids, scratch build and install folders and an app built by the
# xcodebuild stand-in. $main_tty says whether there is a terminal and
# $main_answers is what is typed at it. The subshell turns set -e back on:
# collecting its status would switch it off there, and main relies on it to
# stop at the first failure.
main_tty=0
main_answers=""

open() { record_event "open $* (installed: $(installed_build), install lock: $(lock_state "$(install_lock)"))"; }

run_main() { # <arguments>: sets main_status; the output is in $scratch/main.out
  set +e
  (
    set -e
    configure_variant() {
      if [[ $variant == offline ]]; then
        bundle_id=com.example.main-test.offline app_name="macshot Offline" derived="$scratch/main/build-offline"
      else
        bundle_id=com.example.main-test app_name=macshot derived="$scratch/main/build"
      fi
    }
    target_archs() { lipo -archs /usr/bin/true; }  # what the stand-in app's executable is built for
    is_interactive() { (( main_tty )); }
    fake_build_makes_app=1
    export TMPDIR="$scratch/main/tmp"
    MACSHOT_SIGN_IDENTITY=- MACSHOT_INSTALL_DIR="$scratch/main/Applications" main "$@"
  ) > "$scratch/main.out" 2>&1 <<<"$main_answers"
  main_status=$?
  set -e
}

# An older build is installed, and LaunchServices knows it and a stale
# DerivedData build.
prepare_main() {
  rm -rf "$scratch/main" "$scratch/xcodebuild.args"
  mkdir -p "$scratch/main/tmp" "$scratch/main/Applications/macshot.app/Contents/Resources"
  echo old > "$scratch/main/Applications/macshot.app/Contents/Resources/built"
  : > "$scratch/events"
  : > "$scratch/lsregister.calls"
  main_tty=0
  main_answers=""
  {
    dump_record "$(physical_path "$scratch/main/Applications")/macshot.app" com.example.main-test
    dump_record "$HOME/Library/Developer/Xcode/DerivedData/macshot-main/Build/Products/Debug/macshot.app" com.example.main-test
  } > "$scratch/lsdump.txt"
}

event_line() { awk -v p="$1" 'index($0, p) == 1 { print NR; exit }' "$scratch/events"; }
event_at() { if [[ -n $1 ]]; then sed -n "${1}p" "$scratch/events"; fi; }
main_output() { cat "$scratch/main.out"; }

test_main_reinstalls_and_reopens() {
  local installed_path built quit register opening marker
  prepare_main
  fake_app_state 0
  run_main --quit
  check_equal "main --quit succeeds: $(tail -3 "$scratch/main.out")" 0 "$main_status"
  installed_path="$(physical_path "$scratch/main/Applications")/macshot.app"
  built=$(event_line "build ")
  quit=$(event_line "quit requested")
  register=$(event_line "lsregister -f ")
  opening=$(event_line "open ")
  check_equal "it builds holding the build lock, before taking the install lock" \
    "build (build lock: held, install lock: free)" "$(event_at "$built")"
  check_equal "the running copy is asked to quit before anything is installed" \
    "quit requested (installed: old)" "$(event_at "$quit")"
  check "and only after the build" test "${quit:-0}" -gt "${built:-0}"
  check "the build product is unregistered" \
    grep -qxF -- "lsregister -u $(physical_path "$scratch/main/build/Build/Products/Release/macshot.app")" "$scratch/events"
  check "a stale DerivedData build is unregistered" \
    grep -qF -- "lsregister -u $HOME/Library/Developer/Xcode/DerivedData/macshot-main/" "$scratch/events"
  check_equal "the installed app is registered again" "lsregister -f $installed_path" "$(event_at "$register")"
  check "after the quit" test "${register:-0}" -gt "${quit:-0}"
  check "it opens after LaunchServices registers it" test "${opening:-0}" -gt "${register:-0}"
  check_equal "opening is the last step" "$(grep -c . "$scratch/events")" "${opening:-none}"
  check_contains "it opens the new build" "open $scratch/main/Applications/macshot.app (installed: build " "$(event_at "$opening")"
  check_contains "while holding the install lock" "install lock: held)" "$(event_at "$opening")"
  check_contains "says what it installed" "Installed $scratch/main/Applications/macshot.app" "$(main_output)"
  check_equal "no lock is left behind" "" "$(find "$scratch/main" -name '*.lock*')"
  marker=$(cat "$scratch/main/build/dSYMs/.installed" 2>/dev/null || true)
  check "the installed build's dSYMs are marked" test -n "$marker" -a -d "$scratch/main/build/dSYMs/$marker/macshot.app.dSYM"
}

test_main_no_open() {
  prepare_main
  fake_app_state 0
  run_main --quit --no-open
  check_equal "main --quit --no-open succeeds: $(tail -3 "$scratch/main.out")" 0 "$main_status"
  check_equal "--no-open opens nothing" "" "$(event_line "open ")"
  check_contains "and says the app was quit" "macshot was quit and not reopened (--no-open)." "$(main_output)"
  check_contains "the new build is installed" "build " "$(cat "$scratch/main/Applications/macshot.app/Contents/Resources/built")"
}

test_main_stops_before_building_without_consent() {
  prepare_main
  fake_app_state never
  run_main
  check "without a terminal or --quit, main fails" test "$main_status" -ne 0
  check_equal "before building" "" "$(event_line "build ")"
  check "xcodebuild never runs" test ! -e "$scratch/xcodebuild.args"
  check_contains "points at --quit" "--quit" "$(main_output)"
  check_equal "quits nothing" 0 "$(calls_to_osascript)"
  check_equal "the installed build stays" old "$(cat "$scratch/main/Applications/macshot.app/Contents/Resources/built")"
  check_equal "and leaves no lock behind" "" "$(find "$scratch/main" -name '*.lock*')"
}

test_main_with_a_window_open() {
  prepare_main
  fake_app_state never
  fake_open_window
  run_main --quit
  check "--quit without a terminal and a window open fails" test "$main_status" -ne 0
  check_equal "before building" "" "$(event_line "build ")"
  check_contains "says --quit doesn't cover the window" "--quit doesn't cover them" "$(main_output)"

  prepare_main
  fake_app_state 0
  fake_open_window
  main_tty=1
  main_answers=$'y\ny'
  run_main
  check_equal "on a terminal, a yes before the build and again before quitting installs: $(tail -3 "$scratch/main.out")" \
    0 "$main_status"
  check_contains "before the build it says it will ask again" "you'll be asked again just before it quits" "$(main_output)"
  check_contains "and does" "Quit it anyway? [y/N]" "$(main_output)"
  check "the quit comes after the build" test "$(event_line "quit requested")" -gt "$(event_line "build ")"
  check_contains "the new build opens" "(installed: build " "$(event_at "$(event_line "open ")")"
}

# The first update after the Dock rule: the running copy predates it.
test_main_with_an_older_build() {
  prepare_main
  fake_app_state never
  fake_older_build
  run_main --quit
  check "--quit without a terminal and an older build running fails" test "$main_status" -ne 0
  check_equal "before building" "" "$(event_line "build ")"
  check_contains "says --quit doesn't cover it" "--quit doesn't cover an" "$(main_output)"
  check_equal "quits nothing" 0 "$(calls_to_osascript)"

  prepare_main
  fake_app_state 0
  fake_older_build
  main_tty=1
  main_answers=$'y\ny'
  run_main
  check_equal "on a terminal, a yes before the build and again before quitting installs: $(tail -3 "$scratch/main.out")" \
    0 "$main_status"
  check_contains "before the build it says it will ask again" "It may have an image editor open" "$(main_output)"
  check_contains "and does" "Quit it anyway? [y/N]" "$(main_output)"
  check "the quit comes after the build" test "$(event_line "quit requested")" -gt "$(event_line "build ")"
  check_contains "the new build opens" "(installed: build " "$(event_at "$(event_line "open ")")"
}

test_main_build_only() {
  prepare_main
  fake_app_state never  # running, never asked about: nothing is installed
  run_main --build-only
  check_equal "--build-only succeeds: $(tail -3 "$scratch/main.out")" 0 "$main_status"
  check_equal "builds" "build (build lock: held, install lock: free)" "$(event_at "$(event_line "build ")")"
  check_equal "never asks the running copy to quit" 0 "$(calls_to_osascript)"
  check_equal "installs nothing" old "$(cat "$scratch/main/Applications/macshot.app/Contents/Resources/built")"
  check_contains "says where the build is" "Built $scratch/main/build/Build/Products/Release/macshot.app" "$(main_output)"
  check_equal "registers nothing" "" "$(cat "$scratch/lsregister.calls")"

  prepare_main
  fake_app_state stopped
  run_main --offline --build-only
  check_equal "an offline build verifies: $(tail -3 "$scratch/main.out")" 0 "$main_status"
  check_contains "as macshot Offline" "Built $scratch/main/build-offline/Build/Products/Release/macshot Offline.app" "$(main_output)"
}

test_main_uninstall() {
  local installed_path
  prepare_main
  fake_app_state stopped
  installed_path="$(physical_path "$scratch/main/Applications")/macshot.app"
  run_main --uninstall
  check_equal "--uninstall succeeds: $(tail -3 "$scratch/main.out")" 0 "$main_status"
  check "removes the installed app" test ! -e "$scratch/main/Applications/macshot.app"
  check "unregisters it" grep -qxF -- "lsregister -u $installed_path" "$scratch/events"
  check_equal "builds nothing" "" "$(event_line "build ")"
  check_equal "registers nothing" "" "$(event_line "lsregister -f ")"
  check_equal "opens nothing" "" "$(event_line "open ")"
}

test_main_setup() {
  local output
  prepare_main
  reset_setup_fakes
  fake_app_state stopped
  run_main --setup
  output=$(main_output)
  check_equal "--setup succeeds: $(tail -3 "$scratch/main.out")" 0 "$main_status"
  check_contains "checks Xcode first" "ready to build" "$output"
  check_contains "keeps an explicit identity" "Signing with MACSHOT_SIGN_IDENTITY (-)" "$output"
  check_equal "creates no identity" "" "$(cat "$scratch/identity.calls")"
  check_contains "opens the app" "open $scratch/main/Applications/macshot.app" "$(cat "$scratch/events")"
  check_contains "and ends with what to do next" "installed in $scratch/main/Applications and running" \
    "$(tail -12 "$scratch/main.out")"
}

# main runs the preflight under errexit, where a failing xcodebuild used to
# end --setup silently instead of reporting it.
test_main_setup_reports_an_xcode_that_does_not_run() {
  prepare_main
  reset_setup_fakes
  fake_xcode_version_status=69
  fake_app_state stopped
  run_main --setup
  reset_setup_fakes
  check "--setup fails" test "$main_status" -ne 0
  check_contains "and says why" "Not ready to build" "$(main_output)"
  check_contains "with the fix" "sudo xcodebuild -license accept" "$(main_output)"
  check "before building" test ! -e "$scratch/xcodebuild.args"
}

# Terminal and GitHub's runners use a UTF-8 locale, where bash 3.2 reads
# "$archs…" as a variable whose name goes on into the first byte of the "…".
# This run prints every message between building and reopening.
test_main_in_a_utf8_locale() {
  local ellipsis=…
  # Without this locale the run below would prove nothing.
  check_equal "en_US.UTF-8 is in effect" 1 "$(export LC_ALL=en_US.UTF-8; echo "${#ellipsis}")"
  prepare_main
  fake_app_state 0
  main_status=$(export LC_ALL=en_US.UTF-8; run_main --quit; echo "$main_status")
  check_equal "main --quit succeeds in a UTF-8 locale: $(tail -3 "$scratch/main.out")" 0 "$main_status"
  check_contains "it says what it builds" " for $(lipo -archs /usr/bin/true)…" "$(main_output)"
  check_contains "and what it quits" "Quitting macshot…" "$(main_output)"
  check_contains "the new build is installed and opened" "(installed: build " "$(event_at "$(event_line "open ")")"
}

# After a `set -u` error bash 3.2 starts the EXIT trap with $? still 0, so a
# run that had stopped before xcodebuild used to exit 0.
test_main_fails_when_it_stops_early() {
  prepare_main
  fake_app_state stopped
  # shellcheck disable=SC2154 # unset on purpose
  main_status=$(describe_build() { : "$no_such_variable"; }; run_main --build-only; echo "$main_status")
  check_equal "a run stopped by an unset variable fails" 1 "$main_status"
  check_contains "bash names the variable" "no_such_variable: unbound variable" "$(main_output)"
  check_contains "and the script says it wasn't done" "stopped before it was done" "$(main_output)"
  check "nothing was built" test ! -e "$scratch/xcodebuild.args"
  check_equal "no lock is left behind" "" "$(find "$scratch/main" -name '*.lock*')"

  # Any other status is the run's own.
  prepare_main
  main_status=$(describe_build() { exit 3; }; run_main --build-only; echo "$main_status")
  check_equal "a run that ends with a status keeps it" 3 "$main_status"
  check_equal "and leaves no lock behind either" "" "$(find "$scratch/main" -name '*.lock*')"
}

# The build is copied into place before anything is quit: an install folder
# that can't be written used to leave the user with macshot quit (and its
# recording stopped) and nothing installed.
test_main_quits_nothing_when_the_build_cannot_be_copied() {
  local apps="$scratch/main/Applications"
  prepare_main
  fake_app_state 0
  chmod a-w "$apps"
  run_main --quit
  chmod u+w "$apps"
  check "the install fails" test "$main_status" -ne 0
  check_equal "before the running copy is asked to quit" "" "$(event_line "quit requested")"
  check_contains "and says so" "nothing was quit or installed" "$(main_output)"
  check_equal "the installed build stays" old "$(cat "$apps/macshot.app/Contents/Resources/built")"
  check_equal "and no lock is left behind" "" "$(find "$scratch/main" -name '*.lock*')"
}

# A previous copy an earlier run couldn't remove no longer blocks the install.
test_install_steps_around_a_previous_copy_it_cannot_remove() {
  local leftover status
  setup_install
  fake_app_state stopped
  mkdir -p "$installed/Contents"
  echo old > "$installed/Contents/marker"
  leftover="$install_dir/.$app_name.app.previous"
  mkdir -p "$leftover/Contents"
  echo stuck > "$leftover/Contents/file"
  chmod a-w "$leftover/Contents"
  # Under errexit, as main runs it (a condition would switch errexit off).
  set +e
  (set -e; install_app) > "$scratch/install.out" 2>&1
  status=$?
  set -e
  chmod u+w "$leftover/Contents"
  check_equal "a stuck previous copy doesn't stop the install: $(cat "$scratch/install.out")" 0 "$status"
  check_equal "the new build is installed" new "$(cat "$installed/Contents/marker")"
  check_equal "the stuck copy is left alone" stuck "$(cat "$leftover/Contents/file")"
  check "and nothing else is left behind" test ! -e "$install_dir/.$app_name.app.previous.$$"
  rm -rf "$leftover"
}

# ── This script's own exit status ─────────────────────────────────────────────
# Fork CI goes by it, so tests that stop early must fail, as main must.
test_a_test_run_that_stops_early_fails() {
  local status
  mkdir "$scratch/stopped"
  set +e
  (
    set -e
    trap 'on_tests_exit "$scratch/stopped"' EXIT
    stop_early() { : "$no_such_variable"; }
    stop_early 2>/dev/null
  ) 3> "$scratch/stopped.out"
  status=$?
  set -e
  check_equal "a test run stopped by an unset variable fails" 1 "$status"
  check_contains "and says where, even with stderr redirected" "stopped early in ${FUNCNAME[0]}," "$(cat "$scratch/stopped.out")"
  check "its scratch folder is removed" test ! -e "$scratch/stopped"
}

# ── Runner ────────────────────────────────────────────────────────────────────
for test_function in $(declare -F | awk '$3 ~ /^test_/ { print $3 }'); do
  "$test_function"
done
echo "build-local.sh tests: $passed passed, $failed failed"
tests_finished=1
(( failed == 0 ))
