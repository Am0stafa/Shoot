#!/bin/bash
# Build macshot from this checkout, sign it, and install it in /Applications.
#
#   scripts/build-local.sh               build, sign, verify, install and open macshot
#   scripts/build-local.sh --setup       the first time on a Mac: check Xcode and disk space,
#                                        offer to create the signing identity (below), then
#                                        build, install and open it, and print what's next
#   scripts/build-local.sh --offline     the same for "macshot Offline" (no upload code)
#   scripts/build-local.sh --build-only  build, sign and verify into build/local only
#   scripts/build-local.sh --no-open     install without opening the app
#   scripts/build-local.sh --quit, -y    quit a running copy without asking first, unless it
#                                        has, or may have, a window open (below)
#   scripts/build-local.sh --universal   build for Apple silicon and Intel (default: this Mac's
#                                        architecture only, about half the compile time)
#   scripts/build-local.sh --uninstall   remove the installed app (add --offline for that variant)
#
# Reinstalling: a copy that is running, wherever it was launched from, is
# asked to quit the way Quit macshot does: exports and history writes
# finish, and a recording in progress is stopped. Its take is kept in
# macshot's recordings folder but not opened or saved where takes usually go
# (docs/fork.md says where it is). Then the build is installed and opened
# again. On a terminal you are asked before the build (--quit skips that);
# without a terminal and without --quit the script stops instead.
# Quitting closes macshot's windows without asking to save, so an image
# editor's unsaved capture and annotations are lost. macshot shows in the
# Dock while it has a window open: an image or video editor (minimized
# too) or Settings. For a copy in the Dock you are asked again just
# before it quits, --quit or not, and without a terminal the script stops.
# The same goes for a copy built before macshot kept every open editor in
# the Dock (its Info.plist lacks MacshotDockShowsOpenEditors), which may be
# hiding a minimized one. It never kills the app, and gives up after
# MACSHOT_QUIT_TIMEOUT seconds (120).
# MACSHOT_INSTALL_DIR installs somewhere other than /Applications. One run at
# a time per build folder and per installed app (a lock in the folder and in
# $TMPDIR).
#
# LaunchServices: after installing, the build/local copy and stale copies
# with the same bundle id in this repository's worktrees, Xcode's DerivedData
# and temporary folders are unregistered and the installed app is registered
# again, so only it answers to the bundle id and the macshot: URL scheme.
# Copies anywhere else are listed and left alone. --uninstall unregisters the
# installed app too. (MACSHOT_LSREGISTER swaps in another lsregister, for
# the script's tests.)
#
# Packages: the build uses exactly the versions pinned in Package.resolved
# and, once they are checked out, doesn't contact their remotes again until
# Package.resolved changes. The log (build/local/build.log) ends with a
# timing summary.
#
# Permissions: macOS ties Screen Recording, Accessibility, microphone and
# camera permission to the app's signature. Without a signing certificate the
# app is signed ad hoc, and that signature changes with every build, so macOS
# asks for permission again after each rebuild. Run
# scripts/create-local-signing-identity.sh once (--setup offers to) to create
# a stable "macshot Local Signing" certificate; this script then signs with it
# and the permissions survive rebuilds. MACSHOT_SIGN_IDENTITY (a certificate
# name or SHA-1, or - for ad hoc) picks another identity. Nothing but --setup
# creates the identity, and only after saying what it changes.
#
# Verification: before installing, the signed app is checked: its bundle id,
# the embedded macshotOCR.xpc service and its id, the app's sandbox, no
# sandboxed XPC service, no Google sign-in URL type in the offline app,
# MacshotDockShowsOpenEditors (so the next run can trust its Dock state),
# and the update and revision keys below.
#
# Updates: a build made from source never updates itself. Its Info.plist
# loses the Sparkle feed and key (macshot/Services/BuildOrigin.swift keeps the
# updater off without them), so pull the latest code and run this again.
# The branch and commit it was built from ("-dirty" with uncommitted or
# untracked files) go into Info.plist as MacshotSourceRevision and show in
# Settings › About. For symbolicating crash reports, the dSYMs of the last 10
# builds, and always the installed build's, stay in build/local/dSYMs
# (build/local-offline/dSYMs), one folder per build.
set -euo pipefail

# A variable right before a non-ASCII character needs braces ("${archs}…"):
# in a UTF-8 locale macOS's bash 3.2 reads the character's first byte as part
# of an unbraced name, and the run stops on an unbound variable.

usage() {
  awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "${BASH_SOURCE[0]}"
}

# ── Variant ───────────────────────────────────────────────────────────────────
# Sets bundle_id, app_name and derived for $variant. The variant's identity
# comes from MACSHOT_BUNDLE_ID / MACSHOT_PRODUCT_NAME: command-line build
# settings apply to every target, so overriding the product name or bundle id
# themselves would also rename the embedded OCR service (CLAUDE.md, Build
# Variants), and OCRServiceClient would no longer find macshotOCR.xpc.
configure_variant() {
  if [[ $variant == offline ]]; then
    bundle_id=com.sw33tlie.macshot.offline
    app_name="macshot Offline"
    derived=build/local-offline
  else
    bundle_id=com.sw33tlie.macshot.macshot
    app_name=macshot
    derived=build/local
  fi
}

# ── Signing identity ──────────────────────────────────────────────────────────
resolve_identity() {
  if [[ -n ${MACSHOT_SIGN_IDENTITY:-} ]]; then
    printf '%s\n' "$MACSHOT_SIGN_IDENTITY"
    return
  fi
  # The self-signed identity is untrusted, so only the full list (no -v) has
  # it. Apple identities come from the valid ones only (-v): the full list
  # also holds expired and revoked certificates, which codesign refuses
  # after a full build. Sign by SHA-1 so two certificates with the same name
  # can't be ambiguous.
  local sha valid
  sha=$(security find-identity -p codesigning 2>/dev/null | first_identity "macshot Local Signing" || true)
  if [[ -z $sha ]]; then
    valid=$(security find-identity -v -p codesigning 2>/dev/null || true)
    sha=$(first_identity "Developer ID Application:" <<<"$valid")
    if [[ -z $sha ]]; then sha=$(first_identity "Apple Development:" <<<"$valid"); fi
  fi
  printf '%s\n' "${sha:--}"
}

# The SHA-1 of the first identity in a `security find-identity` listing on
# stdin whose name starts with <name>, passing over one macOS marks expired
# or revoked.
first_identity() { # <name>
  awk -v n="\"$1" 'index($0, n) && !/CSSMERR_TP_CERT_(EXPIRED|REVOKED)/ { print $2; exit }'
}

# ── Build ─────────────────────────────────────────────────────────────────────
# "<branch>@<commit>", with "-dirty" when tracked files changed or untracked
# files exist (a new .swift file is compiled even before it is committed).
source_revision() {
  local branch commit
  branch=$(git symbolic-ref --short -q HEAD || echo detached)
  commit=$(git rev-parse --short=10 HEAD 2>/dev/null || echo unknown)
  # --untracked-files: status.showUntrackedFiles=no would hide them.
  if [[ -n $(git status --porcelain --untracked-files=normal 2>/dev/null) ]]; then
    commit="$commit-dirty"
  fi
  printf '%s@%s\n' "$branch" "$commit"
}

# Sets version (the changelog's first heading), build_number (the commit
# count, so it only grows on a branch that merges instead of rebasing) and
# revision.
describe_build() {
  # No pipe into head: under pipefail a writer cut off early fails the script.
  version=$(awk -F'[][]' '/^## \[[0-9]/ { print $2; exit }' CHANGELOG.md)
  build_number=$(git rev-list --count HEAD 2>/dev/null || echo 1)
  revision=$(source_revision)
}

# The architectures to build: this Mac's own, so whole-module optimization
# runs once instead of twice, or both with --universal (for another Mac).
target_archs() {
  if (( universal )); then
    echo "arm64 x86_64"
  elif [[ $(sysctl -n hw.optional.arm64 2>/dev/null) == 1 ]]; then
    echo arm64  # also when this shell runs under Rosetta
  else
    echo x86_64
  fi
}

# Fingerprint of the pinned package versions the packages were last fetched for.
package_pins() {
  shasum -a 256 macshot.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved | awk '{ print $1 }'
}

build_app() {
  local log started pins_file="$derived/.package-pins"
  local args=(
    -project macshot.xcodeproj
    -scheme macshot
    -configuration Release
    -derivedDataPath "$derived"
    # The system git needs no keychain access for public packages; Xcode's own
    # Git client can stall on a keychain prompt while resolving them.
    -scmProvider system
    -packageAuthorizationProvider netrc
    # Build exactly the versions in Package.resolved; never re-resolve.
    -onlyUsePackageVersionsFromResolvedFile
    -showBuildTimingSummary
    CODE_SIGNING_ALLOWED=NO
    MARKETING_VERSION="${version:-0.0.0}"
    CURRENT_PROJECT_VERSION="$build_number"
  )
  if (( universal )); then
    args+=(-destination 'generic/platform=macOS')
  else
    args+=(-destination "platform=macOS,arch=$archs" ARCHS="$archs" ONLY_ACTIVE_ARCH=YES)
  fi
  # Once the pinned packages are checked out, don't ask their remotes for
  # updates: rebuilds then work offline. A changed Package.resolved (after
  # an upstream sync) fetches again.
  if [[ -d $derived/SourcePackages/checkouts && -f $pins_file && $(cat "$pins_file") == "$(package_pins)" ]]; then
    args+=(-skipPackageUpdates)
  fi
  if [[ $variant == offline ]]; then
    # shellcheck disable=SC2016 # $(inherited) is for Xcode, not the shell
    args+=(
      'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) OFFLINE'
      MACSHOT_BUNDLE_ID="$bundle_id"
      MACSHOT_PRODUCT_NAME="$app_name"
      INFOPLIST_KEY_CFBundleDisplayName="$app_name"
      INFOPLIST_KEY_CFBundleName="$app_name"
    )
  fi

  mkdir -p "$derived"
  log="$derived/build.log"
  echo "Building $app_name ${version:-?} (build $build_number, $revision) for ${archs}…"
  started=$SECONDS
  if ! xcodebuild "${args[@]}" build >"$log" 2>&1; then
    grep -E "error:" "$log" | sort -u | head -20 >&2 || true
    echo "Build failed. Full log: $log" >&2
    return 1
  fi
  package_pins > "$pins_file"
  echo "Built in $((SECONDS - started)) s (timing summary at the end of $log)."
  app="$derived/Build/Products/Release/$app_name.app"
  [[ -d $app ]] || { echo "The build produced no app at $app" >&2; return 1; }
}

# Info.plist and entitlements, before signing (no build phase can do this:
# the project has no run-script phases). Sets $entitlements to the file the
# app is signed with.
prepare_bundle() {
  local plist="$app/Contents/Info.plist" index url_name key
  # A build made from source never updates itself: without a feed or key
  # Sparkle has nothing to check, and BuildOrigin keeps the updater off even
  # when the app is signed with a Developer ID certificate.
  plutil -remove SUFeedURL "$plist" >/dev/null 2>&1 || true
  plutil -remove SUPublicEDKey "$plist" >/dev/null 2>&1 || true
  plutil -replace SUEnableAutomaticChecks -bool NO "$plist"
  plutil -replace MacshotSourceRevision -string "$revision" "$plist"

  entitlements=macshot/macshot.entitlements
  if [[ $variant != offline ]]; then
    return 0
  fi
  # Match the release workflow: the offline app has no Google sign-in URL
  # scheme, and Sparkle's services are named after its bundle id.
  for index in 3 2 1 0; do
    url_name=$(/usr/libexec/PlistBuddy -c "Print :CFBundleURLTypes:$index:CFBundleURLName" "$plist" 2>/dev/null || true)
    if [[ $url_name == "Google OAuth" ]]; then
      /usr/libexec/PlistBuddy -c "Delete :CFBundleURLTypes:$index" "$plist"
    fi
  done
  entitlements="$derived/offline.entitlements"
  cp macshot/macshot.entitlements "$entitlements"
  key=":com.apple.security.temporary-exception.mach-lookup.global-name"
  /usr/libexec/PlistBuddy -c "Delete $key" "$entitlements"
  /usr/libexec/PlistBuddy -c "Add $key array" "$entitlements"
  /usr/libexec/PlistBuddy -c "Add $key:0 string com.apple.axserver" "$entitlements"
  /usr/libexec/PlistBuddy -c "Add $key:1 string $bundle_id-spks" "$entitlements"
  /usr/libexec/PlistBuddy -c "Add $key:2 string $bundle_id-spki" "$entitlements"
}

# ── Sign, innermost first (as the release workflow does) ──────────────────────
# No hardened runtime: a self-signed certificate has no Team ID, and library
# validation would then refuse to load the app's own Sparkle framework.
sign() {
  local output
  if ! output=$(codesign --force --timestamp=none --sign "$identity" "$@" 2>&1); then
    printf '%s\n' "$output" >&2
    return 1
  fi
}

sign_app() {
  local item autoupdate
  echo "Signing with ${identity/#-/an ad hoc signature}…"
  while IFS= read -r -d '' item; do sign "$item"; done < <(find "$app/Contents" -name '*.xpc' -print0)
  while IFS= read -r -d '' item; do sign "$item"; done < <(find "$app/Contents" -name '*.app' -print0)
  autoupdate="$app/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate"
  if [[ -f $autoupdate ]]; then sign "$autoupdate"; fi
  while IFS= read -r -d '' item; do sign "$item"; done < <(find "$app/Contents" -name '*.dylib' -print0)
  while IFS= read -r -d '' item; do sign "$item"; done < <(find "$app/Contents" -name '*.framework' -print0)
  sign --entitlements "$entitlements" "$app"
  codesign --verify --deep --strict "$app"

  if grep -q cdhash <<<"$(codesign -d -r- "$app" 2>&1)"; then
    echo
    echo "Note: signed ad hoc, so macOS will ask for Screen Recording (and other"
    echo "permissions) again after every rebuild. Run"
    echo "scripts/create-local-signing-identity.sh once to keep them."
    echo
  fi
}

# ── Verify ────────────────────────────────────────────────────────────────────
plist_value() { # <plist> <key path>; prints nothing when the file or key is missing
  local value
  # For a missing file PlistBuddy prints "File Doesn't Exist" on stdout.
  if [[ -f $1 ]] && value=$(/usr/libexec/PlistBuddy -c "Print :$2" "$1" 2>/dev/null); then
    printf '%s\n' "$value"
  fi
}

# Prints the value of an entitlement of signed code ("true"), or nothing.
entitlement_value() { # <code> <entitlement>
  local directory value
  directory=$(mktemp -d "${TMPDIR:-/tmp}/macshot-entitlements.XXXXXX")
  # codesign writes the file only when the code has entitlements.
  codesign -d --entitlements "$directory/entitlements.plist" --xml "$1" >/dev/null 2>&1 || true
  value=$(plist_value "$directory/entitlements.plist" "$2")
  rm -rf "$directory"
  printf '%s' "$value"
}

sorted_words() { # <words...>: the words on one line, sorted
  # shellcheck disable=SC2048,SC2086 # split the arguments into words
  printf '%s\n' $* | sort | paste -sd ' ' -
}

# The Info.plist key (Boolean, true) of a build that shows in the Dock while
# any image or video editor is open, minimized included
# (macshot/Services/DockPresence.swift). Out of the Dock, such a copy has no
# editor open; a copy without the key may (see "Running copies").
dock_rule_key=MacshotDockShowsOpenEditors

# Checks the signed bundle before it is installed, using PlistBuddy and
# codesign (and lipo for the architectures). Reports every problem, then
# fails if there was any.
verify_bundle() { # <app> <bundle id> <variant> [architectures]
  local app=$1 expected_id=$2 variant=$3 expected_archs=${4:-}
  local plist="$1/Contents/Info.plist" problems=() value xpc index url_name executable found=()
  local ocr="$app/Contents/XPCServices/macshotOCR.xpc"

  value=$(plist_value "$plist" CFBundleIdentifier)
  if [[ $value != "$expected_id" ]]; then
    problems+=("the app's bundle id is '$value', expected $expected_id")
  fi
  if [[ ! -d $ocr ]]; then
    problems+=("Contents/XPCServices/macshotOCR.xpc is missing: text recognition would run in the app process, which macOS 27 can wedge")
  else
    value=$(plist_value "$ocr/Contents/Info.plist" CFBundleIdentifier)
    if [[ $value != "$expected_id.ocr" ]]; then
      problems+=("macshotOCR.xpc has bundle id '$value', expected $expected_id.ocr")
    fi
  fi
  if [[ $(entitlement_value "$app" com.apple.security.app-sandbox) != true ]]; then
    problems+=("the app is not signed with the App Sandbox entitlement")
  fi
  while IFS= read -r -d '' xpc; do
    if [[ -n $(entitlement_value "$xpc" com.apple.security.app-sandbox) ]]; then
      problems+=("${xpc#"$app/"} carries the App Sandbox entitlement; XPC services must not")
    fi
  done < <(find "$app/Contents" -name '*.xpc' -print0)
  if [[ $variant == offline ]]; then
    index=0
    while /usr/libexec/PlistBuddy -c "Print :CFBundleURLTypes:$index" "$plist" >/dev/null 2>&1; do
      url_name=$(plist_value "$plist" "CFBundleURLTypes:$index:CFBundleURLName")
      if [[ $url_name == "Google OAuth" ]]; then
        problems+=("the offline app still declares the Google OAuth URL type")
      fi
      index=$((index + 1))
    done
  fi
  for value in SUFeedURL SUPublicEDKey; do
    if [[ -n $(plist_value "$plist" "$value") ]]; then
      problems+=("Info.plist still has $value: a build made from source must not update itself")
    fi
  done
  if [[ -z $(plist_value "$plist" MacshotSourceRevision) ]]; then
    problems+=("Info.plist has no MacshotSourceRevision")
  fi
  if [[ $(plist_value "$plist" "$dock_rule_key") != true ]]; then
    problems+=("Info.plist doesn't declare $dock_rule_key: the next run couldn't trust its Dock state to tell whether an image editor is open")
  fi
  if [[ -n $expected_archs ]]; then
    executable="$app/Contents/MacOS/$(plist_value "$plist" CFBundleExecutable)"
    read -r -a found <<<"$(lipo -archs "$executable" 2>/dev/null || true)"
    value=$(sorted_words ${found[@]+"${found[@]}"})
    if [[ $value != "$(sorted_words "$expected_archs")" ]]; then
      problems+=("the app's executable is built for '$value', expected $expected_archs")
    fi
  fi

  if (( ${#problems[@]} )); then
    echo "The built app failed verification:" >&2
    printf '  - %s\n' "${problems[@]}" >&2
    return 1
  fi
}

# Keeps the app's and the OCR service's dSYMs so crash reports can be
# symbolicated (match a report's UUIDs with `dwarfdump --uuid`, then use atos
# or Xcode). Every build overwrites the products folder, dSYMs included, so
# each build's are copied to a folder of their own,
# $derived/dSYMs/<build>-<commit>[-dirty]-<date>-<time>: a rebuild at the
# same commit (a dirty tree, --universal) has other UUIDs and must not
# replace them. The 10 newest folders are kept, and always the installed
# build's (named in dSYMs/.installed when it is installed), however many
# builds follow it. Sets dsym_folder.
keep_dsyms() {
  local products="$derived/Build/Products/Release" store="$derived/dSYMs"
  local base name old installed_dsyms kept=0 n=1
  base="$store/$build_number-${revision##*@}-$(date +%Y%m%d-%H%M%S)"
  dsym_folder=$base
  while [[ -e $dsym_folder ]]; do n=$((n + 1)); dsym_folder="$base-$n"; done
  mkdir -p "$dsym_folder"
  for name in "$app_name.app.dSYM" macshotOCR.xpc.dSYM; do
    if [[ -d $products/$name ]]; then ditto "$products/$name" "$dsym_folder/$name"; fi
  done
  installed_dsyms=$(cat "$store/.installed" 2>/dev/null || true)
  # Newest first; ls leaves out .installed, and the names never contain newlines.
  # shellcheck disable=SC2012
  ls -1t "$store" | while IFS= read -r old; do
    kept=$((kept + 1))
    if (( kept > 10 )) && [[ $old != "$installed_dsyms" ]]; then rm -rf "${store:?}/$old"; fi
  done
}

# Names the dSYMs of the build just installed, which keep_dsyms never removes.
mark_installed_dsyms() {
  printf '%s\n' "${dsym_folder##*/}" > "$derived/dSYMs/.installed"
}

# ── Locks ─────────────────────────────────────────────────────────────────────
# A lock is a symbolic link whose target is its holder's pid. ln creates it
# and names the holder in one step, and fails when it exists, so a lock never
# exists without its holder and two runs can't both take a free one. A lock
# whose holder is no longer a build-local.sh process is taken over, by one
# run only: the takeover holds a second lock, <lock>.takeover, and removes
# the lock only if it still names the holder that is gone.
held_locks=()

is_build_local_process() { # <pid>
  [[ $1 =~ ^[0-9]+$ ]] && grep -q build-local <<<"$(ps -p "$1" -o command= 2>/dev/null)"
}

acquire_lock() { # <lock> <what it guards, for the messages>
  local lock=$1 holder
  if [[ -d $lock && ! -L $lock ]]; then
    # An earlier version's lock folder: ln would put the link inside it.
    echo "$lock is a folder, not a lock; remove it if no scripts/build-local.sh is running." >&2
    return 1
  fi
  if ln -sn "$$" "$lock" 2>/dev/null; then
    held_locks+=("$lock")
    return 0
  fi
  holder=$(readlink "$lock" 2>/dev/null || true)
  if is_build_local_process "$holder"; then
    echo "Another scripts/build-local.sh (pid $holder) is using $2. Wait for it to finish." >&2
    return 1
  fi
  if ! take_over_lock "$lock" "$holder"; then
    echo "Could not lock $2 ($lock): another scripts/build-local.sh took it first." >&2
    return 1
  fi
  held_locks+=("$lock")
}

take_over_lock() { # <lock> <the holder it named, no longer running>
  local lock=$1 guard="$1.takeover" taken=0
  if ! ln -sn "$$" "$guard" 2>/dev/null; then
    # Another run is taking it over, which takes milliseconds. A guard over
    # a minute old was left by a run that died meanwhile. Removing it here
    # would let two runs that both found it old each take the lock (rm and
    # ln can't replace it only if unchanged), so it is left to the user.
    if [[ -n $(find "$guard" -prune -mmin +1 2>/dev/null) ]]; then
      echo "$guard was left by a stopped run; remove it if no scripts/build-local.sh is running." >&2
    fi
    return 1
  fi
  if [[ $(readlink "$lock" 2>/dev/null || true) == "$2" ]]; then rm -f "$lock"; fi
  if ln -sn "$$" "$lock" 2>/dev/null; then taken=1; fi
  rm -f "$guard"
  (( taken ))
}

release_locks() {
  local lock
  for lock in ${held_locks[@]+"${held_locks[@]}"}; do
    if [[ $(readlink "$lock" 2>/dev/null) == "$$" ]]; then rm -f "$lock"; fi
  done
  held_locks=()
}

# ── Running copies ────────────────────────────────────────────────────────────
# A copy launched from anywhere (/Applications, Xcode's DerivedData, a build
# folder) counts: it would keep running the old build, and a second instance
# quits itself at launch.
running_asns() { lsappinfo find "bundleid=$bundle_id" 2>/dev/null || true; }

# lsappinfo answers for the login session, and finds nothing (status 0) when
# it can't reach it (a shell outside the session). A copy of this bundle id in
# the process table still counts as running, so a bundle is never replaced
# under a live app without asking: quitting it then fails, and nothing is
# installed. Probe builds share the app's name but not its bundle id.
app_is_running() { [[ -n $(running_asns) || -n $(running_pids) ]]; }

running_pids() {
  local pid arguments bundle
  while read -r pid arguments; do
    bundle=${arguments%%/Contents/MacOS/*}
    if [[ $bundle == *.app && $(plist_value "$bundle/Contents/Info.plist" CFBundleIdentifier) == "$bundle_id" ]]; then
      printf '%s\n' "$pid"
    fi
  done < <(pgrep -lf -U "$(id -u)" "/${app_name}\\.app/Contents/MacOS/" 2>/dev/null || true)
}

# Foreground while the copy shows in the Dock, UIElement otherwise.
# lsappinfo prints type="…" (older systems: "ApplicationType"="…").
application_type() { # <asn>
  local info
  info=$(lsappinfo info -only applicationtype "$1" 2>/dev/null || true)
  sed -nE 's/.*[[:space:]]type="([^"]*)".*/\1/p; s/.*"ApplicationType"="([^"]*)".*/\1/p' <<<"$info"
}

bundle_path() { # <asn>: where the copy runs from; nothing when that can't be told
  local info
  info=$(lsappinfo info -only bundlepath "$1" 2>/dev/null || true)
  sed -nE 's/.*bundle path="(.*)".*/\1/p; s/.*"LSBundlePath"="(.*)".*/\1/p' <<<"$info"
}

# Whether a running copy has a window open, which quitting would close
# without asking to save:
#   open     it shows in the Dock. macshot does while it has a window open:
#            an image or video editor (minimized too) or Settings.
#   none     it doesn't, and its Info.plist declares $dock_rule_key.
#   unknown  it doesn't, but it is an older build without the key. Such a
#            build leaves the Dock when a capture ends while an editor is
#            minimized, and stays out of it for the editors opened after.
window_state() { # <asn> [its bundle path, when already known]
  local path=${2-}
  if [[ $(application_type "$1") == Foreground ]]; then echo open; return 0; fi
  if (( $# < 2 )); then path=$(bundle_path "$1"); fi
  if [[ -n $path && $(plist_value "$path/Contents/Info.plist" "$dock_rule_key") == true ]]; then
    echo none
  else
    echo unknown
  fi
}

# "open" when a running copy has a window open, else "unknown" when one may
# have, else nothing.
open_window_state() {
  local asn state maybe=""
  while IFS= read -r asn; do
    if [[ -z $asn ]]; then continue; fi
    state=$(window_state "$asn")
    if [[ $state == open ]]; then echo open; return 0; fi
    if [[ $state == unknown ]]; then maybe=unknown; fi
  done <<<"$(running_asns)"
  if [[ -n $maybe ]]; then echo "$maybe"; fi
}

running_copies() { # one line per running copy: where it runs from, and whether a window is or may be open
  local asn path note
  while IFS= read -r asn; do
    if [[ -z $asn ]]; then continue; fi
    path=$(bundle_path "$asn")
    case $(window_state "$asn" "$path") in
      open) note="  (a window is open)" ;;
      unknown) note="  (an older build: an image editor may be open)" ;;
      *) note="" ;;
    esac
    printf '%s%s\n' "${path:-(location unknown)}" "$note"
  done <<<"$(running_asns)"
}

is_interactive() { [[ -t 0 && -t 1 ]]; }

# Says where the running copies run from (a DerivedData or build folder copy
# is otherwise easy to miss), then asks for consent to quit them.
report_and_confirm_quit() { # <what quitting is for> <what happens without it>
  echo "$app_name is running from:"
  running_copies | sed 's/^/  /'
  confirm_quit "$@"
}

# A running copy is quit only with consent: --quit, or a yes on a terminal.
# Without a terminal and without --quit, nothing is quit (as before).
confirm_quit() { # <what quitting is for> <what happens without it>
  local answer
  if (( quit_consent )); then return 0; fi
  if is_interactive; then
    echo "Quitting stops a recording in progress and keeps its take only in macshot's recordings"
    echo "folder (docs/fork.md says where); exports and history writes finish first."
    printf 'Quit it to %s? [y/N] ' "$1"
    read -r answer || answer=""
    case $answer in
      [yY]|[yY][eE][sS]) quit_consent=1; return 0 ;;
    esac
    echo "Left it running; $2." >&2
    return 1
  fi
  echo "Quit it from its menu bar icon, or run this again with --quit to quit it the normal way" >&2
  echo "(exports and history writes finish; a recording in progress is stopped and kept)." >&2
  return 1
}

describe_open_window() { # <open|unknown>
  if [[ $1 == open ]]; then
    echo "$app_name has a window open (an image editor, the video editor or Settings). Quitting closes"
    echo "it without asking to save: an image editor's unsaved capture and annotations are lost."
  else
    echo "$app_name is an older build, which can leave the Dock while an image editor is open (a"
    echo "minimized one), so this script can't tell whether one is. Quitting closes an editor without"
    echo "asking to save: its unsaved capture and annotations are lost."
  fi
}

# Quitting closes every window without asking to save, so a copy with a
# window open, or that may have one (an older build), is asked about right
# before it quits, every time: neither --quit nor a yes given before the
# build covers it (the window may have opened since). Without a terminal,
# nothing is quit.
confirm_quit_with_open_window() { # <what happens without it>
  local answer state
  state=$(open_window_state)
  if [[ -z $state ]]; then return 0; fi
  if is_interactive; then
    describe_open_window "$state"
    printf 'Quit it anyway? [y/N] '
    read -r answer || answer=""
    case $answer in
      [yY]|[yY][eE][sS]) return 0 ;;
    esac
    echo "Left it running; $1." >&2
    return 1
  fi
  describe_open_window "$state" >&2
  if [[ $state == open ]]; then
    echo "Save or close its windows, then run this again ($1)." >&2
  else
    echo "Save your work and quit it from its menu bar icon, then run this again ($1)." >&2
  fi
  return 1
}

# Before a long build: ask now (or stop) rather than after it. A copy with a
# window open, or that may have one, is asked about again just before it
# quits.
confirm_quit_before_build() {
  local state
  report_and_confirm_quit "install the new build" "nothing was built" || return 1
  state=$(open_window_state)
  if [[ -z $state ]]; then return 0; fi
  if ! is_interactive; then
    describe_open_window "$state" >&2
    if [[ $state == open ]]; then
      echo "Save or close its windows, then run this again; --quit doesn't cover them (nothing was built)." >&2
    else
      echo "Save your work and quit it from its menu bar icon, then run this again; --quit doesn't cover an" >&2
      echo "older build (nothing was built)." >&2
    fi
    return 1
  fi
  if [[ $state == open ]]; then
    echo "It has a window open: you'll be asked again just before it quits."
  else
    echo "It may have an image editor open: you'll be asked again just before it quits."
  fi
}

# Asks every running copy to quit the way Quit macshot does, so
# applicationShouldTerminate stops and saves a recording and lets exports
# and history writes finish, then waits up to MACSHOT_QUIT_TIMEOUT seconds.
# Never kill or pkill: macshot's SIGTERM handler re-raises with the default
# action, which skips all of that.
quit_running_copies() {
  local timeout=${MACSHOT_QUIT_TIMEOUT:-120} waited=0
  echo "Quitting ${app_name}…"
  while app_is_running; do
    if (( waited >= timeout )); then
      echo "$app_name is still running after $timeout s; nothing was installed. It may be finishing a" >&2
      echo "recording or an export: let it finish, quit it, then run this again (the build stays in $derived)." >&2
      return 1
    fi
    # Asking again is harmless (a copy already finishing its work ignores it)
    # and reaches a second copy if there is one.
    if (( waited % 5 == 0 )); then send_quit || return 1; fi
    if (( waited > 0 && waited % 15 == 0 )); then
      echo "  still saving (${waited} s; gives up after $timeout s)…"
    fi
    sleep 1
    waited=$((waited + 1))
  done
}

# Fails only when macOS refuses to let this terminal send the request
# (Automation permission); any other error (the app quit meanwhile) just
# means polling goes on.
send_quit() {
  local errors status=0
  errors=$(mktemp "${TMPDIR:-/tmp}/macshot-quit.XXXXXX")
  # The bundle id is an argument, not part of the script text. "is running"
  # never launches the app; "ignoring application responses" doesn't wait
  # for a quit that first finishes a recording.
  osascript - "$bundle_id" >/dev/null 2>"$errors" <<'APPLESCRIPT' || status=$?
on run argv
	set targetID to item 1 of argv
	if application id targetID is running then
		ignoring application responses
			tell application id targetID to quit
		end ignoring
	end if
end run
APPLESCRIPT
  if (( status )) && grep -q -e '-1743' "$errors"; then
    rm -f "$errors"
    echo "macOS didn't let this terminal ask $app_name to quit. Allow it under System Settings ›" >&2
    echo "Privacy & Security › Automation, or quit $app_name from its menu bar icon; nothing was installed." >&2
    return 1
  fi
  rm -f "$errors"
}

# ── LaunchServices ────────────────────────────────────────────────────────────
# Xcode registers every app it builds with LaunchServices, and every copy
# with macshot's bundle id claims its URL schemes and documents. Opening the
# app by bundle id (a notification, System Settings' lists, open -b, a
# macshot: link) can then pick a stale build, and granting a permission to
# that copy breaks the installed app's grant. After installing, only the
# installed app stays registered: stale copies are unregistered when they
# sit in this repository's checkouts and worktrees, Xcode's DerivedData or a
# temporary folder. Copies anywhere else, another /Applications copy above
# all, are listed and never touched.
lsregister_tool() {
  printf '%s\n' "${MACSHOT_LSREGISTER:-/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister}"
}

physical_path() { # the symlink-free path of an existing folder; others as given
  if [[ -d $1 ]]; then (cd "$1" && pwd -P); else printf '%s\n' "$1"; fi
}

# Paths of the bundles registered with $bundle_id, from an lsregister -dump:
# records separated by dashed lines, with "path: <path> (0x…)" and
# "identifier: <id>" fields.
registered_copies() { # <dump file>
  awk -v id="$bundle_id" '
    function flush() {
      if (identifier == id && path != "") print path
      path = ""; identifier = ""
    }
    /^----------/ { flush(); next }
    /^path:/ { path = $0; sub(/^path:[ \t]*/, "", path); sub(/ \(0x[0-9a-fA-F]+\)$/, "", path); next }
    /^identifier:/ { identifier = $0; sub(/^identifier:[ \t]*/, "", identifier); next }
    END { flush() }
  ' "$1"
}

# Folders whose copies are build products: every worktree of this
# repository, the folder the fork keeps its worktrees in, Xcode's
# DerivedData and the temporary folders (as physical paths too, since
# LaunchServices records /tmp as /private/tmp).
build_product_roots() {
  local primary root
  {
    git worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p'
    primary=$(git worktree list --porcelain 2>/dev/null | sed -n '1s/^worktree //p')
    if [[ -n $primary ]]; then printf '%s\n' "$HOME/Developer/worktrees/${primary##*/}"; fi
    printf '%s\n' "$HOME/Library/Developer/Xcode/DerivedData" /tmp /var/folders "${TMPDIR:-/tmp}"
  } | while IFS= read -r root; do
    root=${root%/}
    if [[ -z $root ]]; then continue; fi
    printf '%s\n' "$root"
    physical_path "$root"
  done | sort -u
}

is_stale_build_product() { # <path> <roots, one per line>
  local root
  case $1 in /Applications/*|"$HOME"/Applications/*) return 1 ;; esac
  while IFS= read -r root; do
    if [[ -n $root && $1 == "$root"/* ]]; then return 0; fi
  done <<<"$2"
  return 1
}

# Unregisters stale copies of $bundle_id and, unless uninstalling,
# re-registers $installed so it owns the bundle id and URL schemes.
launchservices_cleanup() { # [--uninstall]
  local lsregister dump path roots keep_installed=1 removed=0 failed=0 kept=()
  local install_root installed_path staged previous
  if [[ ${1:-} == --uninstall ]]; then keep_installed=0; fi
  lsregister=$(lsregister_tool)
  if [[ ! -x $lsregister ]]; then
    echo "lsregister not found; LaunchServices left as it was."
    return 0
  fi
  install_root=$(physical_path "$install_dir")
  installed_path="$install_root/$app_name.app"
  staged="$install_root/.$app_name.app.installing"
  previous="$install_root/.$app_name.app.previous"
  # The build product this install came from (the scan below finds it too,
  # but this works even if the database can't be read).
  if (( keep_installed )) && [[ -n ${app:-} && -d $app ]]; then
    "$lsregister" -u "$(physical_path "$app")" >/dev/null 2>&1 || true
  fi

  dump=$(mktemp "${TMPDIR:-/tmp}/macshot-lsdump.XXXXXX")
  if ! "$lsregister" -dump > "$dump" 2>/dev/null; then
    rm -f "$dump"
    echo "Could not read the LaunchServices database; stale copies were left registered."
  else
    roots=$(build_product_roots)
    while IFS= read -r path; do
      if [[ -z $path ]]; then continue; fi
      if (( keep_installed )) && [[ $path == "$installed_path" ]]; then continue; fi
      if [[ $path == "$installed_path" || $path == "$staged" || $path == "$previous" ]] \
          || is_stale_build_product "$path" "$roots"; then
        if "$lsregister" -u "$path" >/dev/null 2>&1; then
          removed=$((removed + 1))
        else
          failed=$((failed + 1))
        fi
      else
        kept+=("$path")
      fi
    done <<<"$(registered_copies "$dump")"
    rm -f "$dump"
  fi

  if (( keep_installed )); then
    "$lsregister" -f "$installed_path" >/dev/null 2>&1 || true
  fi
  if (( removed )); then
    echo "LaunchServices: unregistered $removed stale build(s) of $bundle_id."
  fi
  if (( failed )); then
    echo "LaunchServices: lsregister -u failed for $failed more (\"$lsregister -dump\" lists what is registered)."
  fi
  if (( ${#kept[@]} )); then
    echo "Also registered as $bundle_id, left alone (not a build folder of this repository):"
    printf '  %s\n' "${kept[@]}"
    echo "  If one of them is stale, delete it or run: $lsregister -u <path>"
  fi
}

# ── Install ───────────────────────────────────────────────────────────────────
# Replaces $installed with the verified build, quitting a running copy first.
# The build is copied next to it before anything is quit, so a folder that
# can't be written (or a full disk) stops the install with the app still
# running; a copy quit for an install that then fails is opened again.
# Sets was_running.
install_app() {
  local staged="$install_dir/.$app_name.app.installing"
  local previous="$install_dir/.$app_name.app.previous"
  was_running=0
  if ! { mkdir -p "$install_dir" && rm -rf "${staged:?}" && ditto "$app" "$staged"; }; then
    rm -rf "${staged:?}" 2>/dev/null || true
    echo "Could not copy the build into $install_dir; nothing was quit or installed." >&2
    return 1
  fi
  if app_is_running; then
    report_and_confirm_quit "install the new build" "nothing was installed" || { rm -rf "${staged:?}"; return 1; }
    confirm_quit_with_open_window "nothing was installed" || { rm -rf "${staged:?}"; return 1; }
    was_running=1
    quit_running_copies || { rm -rf "${staged:?}"; return 1; }
  fi
  # A copy an earlier run couldn't remove (macOS App Management, files
  # another user owns) never blocks this one.
  if [[ -e $previous ]] && ! rm -rf "${previous:?}" 2>/dev/null; then
    previous="$previous.$$"
  fi
  if [[ -d $installed ]] && ! mv "$installed" "$previous"; then
    rm -rf "${staged:?}"
    echo "Could not move the installed $app_name aside in $install_dir; nothing was installed." >&2
    reopen_after_failed_install
    return 1
  fi
  if ! mv "$staged" "$installed"; then
    if [[ -d $previous ]]; then mv "$previous" "$installed"; fi
    echo "Could not install into $install_dir." >&2
    reopen_after_failed_install
    return 1
  fi
  if ! rm -rf "${previous:?}"; then
    echo "Could not remove the previous copy at $previous; delete it yourself." >&2
  fi
  echo "Installed $installed"
}

# The copy install_app quit runs again when the install failed after it.
reopen_after_failed_install() {
  if (( was_running )) && [[ -d $installed ]]; then
    open "$installed" || true
  fi
}

uninstall_app() {
  if app_is_running; then
    report_and_confirm_quit "uninstall it" "nothing was removed" || return 1
    confirm_quit_with_open_window "nothing was removed" || return 1
    quit_running_copies || return 1
  fi
  launchservices_cleanup --uninstall
  rm -f "$derived/dSYMs/.installed"
  if [[ -d $installed ]]; then
    rm -rf "${installed:?}"
    echo "Removed $installed"
  else
    echo "$installed is not installed."
  fi
  echo
  echo "Left in place (remove them yourself if you want them gone):"
  echo "  settings, history and recordings: ~/Library/Containers/$bundle_id"
  echo "  privacy permissions:              tccutil reset All $bundle_id"
  echo "  if Launch at login was on, also remove macshot in System Settings › General › Login Items."
}

# ── First run on a Mac (--setup) ──────────────────────────────────────────────
# Checks what the build needs before spending minutes on it.
setup_preflight() {
  local developer version="" major free_gb xcode_info problems=()
  if ! developer=$(xcode-select -p 2>/dev/null); then
    problems+=("No Xcode is selected. Install Xcode, then run: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer")
  elif [[ $developer == */CommandLineTools* ]]; then
    problems+=("xcode-select points at the Command Line Tools ($developer), which can't build apps. Run: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer")
  elif ! xcode_info=$(xcodebuild -version 2>&1); then
    # Reported like every other problem: under errexit a failing
    # assignment would end --setup without a word.
    xcode_info=${xcode_info%%$'\n'*}
    problems+=("xcodebuild doesn't run${xcode_info:+ ($xcode_info)}. If Xcode was just installed or updated, run: sudo xcodebuild -license accept. Otherwise select a working Xcode: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer")
  else
    version=$(awk 'NR == 1 { print $2 }' <<<"$xcode_info")
    major=${version%%.*}
    if [[ ! $major =~ ^[0-9]+$ ]] || (( major < 26 )); then
      problems+=("Xcode ${version:-(unknown version)} is too old: macshot needs Xcode 26 or later (the macOS 26 SDK).")
    elif ! xcodebuild -checkFirstLaunchStatus >/dev/null 2>&1; then
      # Not fatal: Xcode also reports this for optional components it hasn't
      # installed, and builds work anyway. The build log says if it matters.
      echo "Note: Xcode reports unfinished first-launch tasks. If the build fails, run: sudo xcodebuild -runFirstLaunch"
    fi
  fi
  free_gb=$(df -Pk . | awk 'NR == 2 { print int($4 / 1048576) }' || true)
  if [[ -n $free_gb ]] && (( free_gb < 8 )); then
    problems+=("Only $free_gb GB is free on this disk; a first build needs about 8 GB.")
  fi
  if (( ${#problems[@]} )); then
    echo "Not ready to build:" >&2
    printf '  - %s\n' "${problems[@]}" >&2
    return 1
  fi
  echo "Xcode $version, $free_gb GB free: ready to build."
}

create_signing_identity() { scripts/create-local-signing-identity.sh; }

# The stable signing identity that keeps permissions across rebuilds. It is
# created only here, under the explicit --setup flag, after saying what
# changes (the identity script itself is never run implicitly).
setup_signing_identity() {
  local answer fallback
  if [[ -n ${MACSHOT_SIGN_IDENTITY:-} ]]; then
    echo "Signing with MACSHOT_SIGN_IDENTITY ($MACSHOT_SIGN_IDENTITY)."
    return 0
  fi
  if grep -q '"macshot Local Signing"' <<<"$(security find-identity -p codesigning 2>/dev/null || true)"; then
    echo "The \"macshot Local Signing\" identity is already in your keychain."
    return 0
  fi
  cat <<'EOF'
macOS ties Screen Recording and the other permissions to the app's signature. To keep
them across rebuilds, scripts/create-local-signing-identity.sh adds a self-signed
"macshot Local Signing" certificate and its private key to your login keychain and
trusts it for code signing only (macOS asks for your password for that). The key never
leaves this Mac. To remove it later: security delete-identity -c "macshot Local Signing"
EOF
  if is_interactive; then
    printf 'Create it now? [Y/n] '
    read -r answer || answer=""
    case $answer in
      [nN]|[nN][oO])
        fallback=$(resolve_identity)
        if [[ $fallback == - ]]; then
          echo "Skipped: the app is signed ad hoc, so macOS asks for permissions again after every rebuild."
        else
          echo "Skipped: the app is signed with the Apple identity $fallback from your keychain instead."
        fi
        return 0
        ;;
    esac
  fi
  create_signing_identity
}

setup_checklist() { # <opened: 0|1>
  local state="installed in $install_dir and running"
  if (( ! $1 )); then state="installed in $install_dir (not opened: --no-open)"; fi
  cat <<EOF

$app_name is $state. Next:
  1. Grant Screen Recording when it asks (System Settings › Privacy & Security ›
     Screen & System Audio Recording), then capture from its menu bar icon.
  2. Microphone, camera and keystroke permissions are asked for when you first
     turn those recording options on.
  3. To update: git pull, then scripts/build-local.sh (it asks to quit macshot,
     installs and reopens it; your settings and permissions stay).
  4. Branches, syncing with upstream, backing up the signing identity and fixing
     permissions: docs/fork.md
EOF
}

install_lock() { # one install at a time per bundle id, across checkouts
  local tmp=${TMPDIR:-/tmp}
  printf '%s/macshot-install-%s.lock\n' "${tmp%/}" "$bundle_id"
}

# Does what the options ask for.
run() {
  variant=normal
  universal=0
  quit_consent=0
  local install=1 open_app=1 uninstall=0 setup=0 arg
  for arg in "$@"; do
    case "$arg" in
      --offline) variant=offline ;;
      --setup) setup=1 ;;
      --build-only) install=0 ;;
      --no-open) open_app=0 ;;
      --quit|-y) quit_consent=1 ;;
      --universal) universal=1 ;;
      --uninstall) uninstall=1 ;;
      -h|--help) usage; return 0 ;;
      *) echo "Unknown option: $arg (see --help)" >&2; return 2 ;;
    esac
  done

  cd "$(dirname "${BASH_SOURCE[0]}")/.."
  configure_variant
  install_dir=${MACSHOT_INSTALL_DIR:-/Applications}
  install_dir=${install_dir%/}
  installed="$install_dir/$app_name.app"

  if (( uninstall )); then
    acquire_lock "$(install_lock)" "$installed"
    uninstall_app
    return 0
  fi

  mkdir -p "$derived"
  acquire_lock "$derived/.build-local.lock" "$derived"
  if (( setup )); then
    setup_preflight
    setup_signing_identity
  fi
  if (( install )) && app_is_running; then
    confirm_quit_before_build
  fi

  identity=$(resolve_identity)
  describe_build
  archs=$(target_archs)
  build_app
  prepare_bundle
  sign_app
  verify_bundle "$app" "$bundle_id" "$variant" "$archs"
  keep_dsyms

  if (( ! install )); then
    echo "Built $app"
    return 0
  fi
  acquire_lock "$(install_lock)" "$installed"
  install_app
  mark_installed_dsyms
  launchservices_cleanup
  if (( open_app )); then
    open "$installed"
  elif (( was_running )); then
    echo "$app_name was quit and not reopened (--no-open)."
  fi
  if (( setup )); then
    setup_checklist "$open_app"
  fi
}

# The EXIT trap: releases the locks, and fails a run that stopped before it
# was done. The status alone can't tell: after a `set -u` error macOS's bash
# 3.2 starts this trap with $? still 0, so a run that had built nothing used
# to exit 0, and fork CI passed without building the app. Only a run that
# got to its end sets $finished.
finished=0
on_exit() {
  local status=$?
  release_locks
  if (( status == 0 && ! finished )); then
    echo "scripts/build-local.sh stopped before it was done." >&2
    status=1
  fi
  exit "$status"
}

main() {
  trap on_exit EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  run "$@"
  finished=1
}

# Sourcing the script (scripts/test-build-local.sh does) defines the functions
# without building anything. The exit keeps bash from reading on in this file
# after a long build, in case it was edited meanwhile.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  main "$@"
  exit $?
fi
