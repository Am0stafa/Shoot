#!/bin/bash
# Build macshot from this checkout, sign it, and install it in /Applications.
#
#   scripts/build-local.sh               build, sign, install and open macshot
#   scripts/build-local.sh --offline     the same for "macshot Offline" (no upload code)
#   scripts/build-local.sh --build-only  build and sign into build/local only
#   scripts/build-local.sh --no-open     install without opening the app
#   scripts/build-local.sh --uninstall   remove the installed app (add --offline for that variant)
#
# Permissions: macOS ties Screen Recording, Accessibility, microphone and
# camera permission to the app's signature. Without a signing certificate the
# app is signed ad hoc, and that signature changes with every build, so macOS
# asks for permission again after each rebuild. Run
# scripts/create-local-signing-identity.sh once to create a stable
# "macshot Local Signing" certificate; this script then signs with it and the
# permissions survive rebuilds. MACSHOT_SIGN_IDENTITY (a certificate name or
# SHA-1) picks another identity.
#
# Updates: a build made from source never updates itself (see
# macshot/Services/BuildOrigin.swift). Pull the latest code and run this again.
set -euo pipefail

cd "$(dirname "$0")/.."

variant=normal
install=1
open_app=1
uninstall=0
for arg in "$@"; do
  case "$arg" in
    --offline) variant=offline ;;
    --build-only) install=0 ;;
    --no-open) open_app=0 ;;
    --uninstall) uninstall=1 ;;
    -h|--help) sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $arg (see --help)" >&2; exit 2 ;;
  esac
done

if [[ $variant == offline ]]; then
  bundle_id=com.sw33tlie.macshot.offline
  app_name="macshot Offline"
  derived=build/local-offline
else
  bundle_id=com.sw33tlie.macshot.macshot
  app_name=macshot
  derived=build/local
fi
installed="/Applications/$app_name.app"

require_not_running() {
  if pgrep -f "$installed/Contents/MacOS/" >/dev/null 2>&1; then
    echo "$app_name is running. Quit it from its menu bar icon (Quit macshot), then run this again." >&2
    echo "(Quitting first lets a recording or history save finish.)" >&2
    exit 1
  fi
}

if (( uninstall )); then
  require_not_running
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
  exit 0
fi

# ── Signing identity ──────────────────────────────────────────────────────────
resolve_identity() {
  if [[ -n ${MACSHOT_SIGN_IDENTITY:-} ]]; then
    printf '%s\n' "$MACSHOT_SIGN_IDENTITY"
    return
  fi
  # Without -v: an untrusted self-signed identity is not listed as "valid".
  # Sign by SHA-1 so two certificates with the same name can't be ambiguous.
  local listing sha
  listing=$(security find-identity -p codesigning 2>/dev/null || true)
  for name in "macshot Local Signing" "Developer ID Application:" "Apple Development:"; do
    sha=$(printf '%s\n' "$listing" | awk -v n="\"$name" 'index($0, n) { print $2; exit }')
    if [[ -n $sha ]]; then
      printf '%s\n' "$sha"
      return
    fi
  done
  printf '%s\n' "-"
}
identity=$(resolve_identity)

# ── Build ─────────────────────────────────────────────────────────────────────
version=$(sed -nE 's/^## \[([0-9][^]]*)\].*/\1/p' CHANGELOG.md | head -1)
build_number=$(git rev-list --count HEAD 2>/dev/null || echo 1)
args=(
  -project macshot.xcodeproj
  -scheme macshot
  -configuration Release
  -destination 'platform=macOS'
  -derivedDataPath "$derived"
  # The system git needs no keychain access for public packages; Xcode's own
  # Git client can stall on a keychain prompt while resolving them.
  -scmProvider system
  -packageAuthorizationProvider netrc
  CODE_SIGNING_ALLOWED=NO
  MARKETING_VERSION="${version:-0.0.0}"
  CURRENT_PROJECT_VERSION="$build_number"
)
if [[ $variant == offline ]]; then
  args+=(
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) OFFLINE'
    PRODUCT_BUNDLE_IDENTIFIER="$bundle_id"
    PRODUCT_NAME="$app_name"
    INFOPLIST_KEY_CFBundleDisplayName="$app_name"
    INFOPLIST_KEY_CFBundleName="$app_name"
    INFOPLIST_KEY_SUFeedURL="https://raw.githubusercontent.com/sw33tLie/macshot/main/appcast-offline.xml"
  )
fi

mkdir -p "$derived"
log="$derived/build.log"
echo "Building $app_name ${version:-?} (build $build_number)…"
if ! xcodebuild "${args[@]}" build >"$log" 2>&1; then
  grep -E "error:" "$log" | sort -u | head -20 >&2 || true
  echo "Build failed. Full log: $log" >&2
  exit 1
fi
app="$derived/Build/Products/Release/$app_name.app"

entitlements=macshot/macshot.entitlements
if [[ $variant == offline ]]; then
  # Match the release workflow: the offline app has no Google sign-in URL
  # scheme, and Sparkle's services are named after its bundle id.
  plist="$app/Contents/Info.plist"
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
fi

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
echo "Signing with ${identity/#-/an ad hoc signature}…"
while IFS= read -r -d '' item; do sign "$item"; done < <(find "$app/Contents" -name '*.xpc' -print0)
while IFS= read -r -d '' item; do sign "$item"; done < <(find "$app/Contents" -name '*.app' -print0)
autoupdate="$app/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate"
[[ -f $autoupdate ]] && sign "$autoupdate"
while IFS= read -r -d '' item; do sign "$item"; done < <(find "$app/Contents" -name '*.dylib' -print0)
while IFS= read -r -d '' item; do sign "$item"; done < <(find "$app/Contents" -name '*.framework' -print0)
sign --entitlements "$entitlements" "$app"
codesign --verify --deep --strict "$app"

if codesign -d -r- "$app" 2>&1 | grep -q cdhash; then
  echo
  echo "Note: signed ad hoc, so macOS will ask for Screen Recording (and other"
  echo "permissions) again after every rebuild. Run"
  echo "scripts/create-local-signing-identity.sh once to keep them."
  echo
fi

if (( ! install )); then
  echo "Built $app"
  exit 0
fi

# ── Install ───────────────────────────────────────────────────────────────────
require_not_running
staged="/Applications/.$app_name.app.installing"
previous="/Applications/.$app_name.app.previous"
rm -rf "${staged:?}" "${previous:?}"
ditto "$app" "$staged"
if [[ -d $installed ]]; then
  mv "$installed" "$previous"
fi
if ! mv "$staged" "$installed"; then
  [[ -d $previous ]] && mv "$previous" "$installed"
  echo "Could not install into /Applications." >&2
  exit 1
fi
rm -rf "${previous:?}"
echo "Installed $installed"

if (( open_app )); then
  open "$installed"
fi
