#!/bin/bash
# Build the real app in a private source copy and drive the launch notice for
# recovered recordings: the scan, the notice's layout in every language,
# hiding during captures, leaving on its own, and answering it (click, Open).
# Then discard a take: it must reach the user's Trash from inside the sandbox,
# and stay in the library, with a message, on a volume that has no Trash.
# Renders only the probe's own windows to PNGs. Runs sandboxed with the
# shipping entitlements under its own bundle id, so its recording library is a
# fixture in its own container; touches no real preferences or recordings, and
# in the Trash only the fixture it put there.
set -euo pipefail
cd "$(dirname "$0")/.."
probe_directory=$(mktemp -d "${TMPDIR:-/tmp}/macshot-recovery-probe.XXXXXX")
cp -R macshot macshotOCRService macshot.xcodeproj "$probe_directory/"
cp scripts/probe-recovered-recordings.swift "$probe_directory/macshot/main.swift"
echo "PROBE DIRECTORY: $probe_directory"
# Reuse an existing package checkout instead of fetching the packages again.
packages=()
[[ -d build/spm ]] && packages=(-clonedSourcePackagesDirPath "$PWD/build/spm")
xcodebuild -project "$probe_directory/macshot.xcodeproj" -scheme macshot -configuration "${CONFIGURATION:-Release}" \
  -derivedDataPath "$probe_directory/build" -destination 'platform=macOS' \
  ${packages[@]+"${packages[@]}"} -scmProvider system -packageAuthorizationProvider netrc \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= \
  MACSHOT_BUNDLE_ID=com.macshot.recovery-probe \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) OFFLINE' \
  build > "$probe_directory/build.log" 2>&1 || { grep -E "error:" "$probe_directory/build.log" | head -20; exit 1; }
apps=("$probe_directory"/build/Build/Products/*/*.app)
probe_bundle=${apps[0]}
codesign --force --sign - --entitlements "$probe_directory/macshot/macshot.entitlements" "$probe_bundle"
echo "PROBE APP: $probe_bundle"

# A small disk image whose .Trashes is a file, so macOS finds no Trash on it.
# It is mounted in the temporary folder that belongs to the probe's sandbox,
# the one place outside its container where the app may write.
volume="$(getconf DARWIN_USER_TEMP_DIR)com.macshot.recovery-probe/no-trash"
mkdir -p "$volume"
hdiutil create -quiet -size 40m -fs HFS+ -volname "macshot probe" "$probe_directory/no-trash.dmg"
detach_volume() {
  hdiutil detach -quiet "$volume" || hdiutil detach -quiet -force "$volume" || true
  rmdir "$volume" 2>/dev/null || true
}
trap detach_volume EXIT
hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$volume" "$probe_directory/no-trash.dmg"
rm -rf "$volume/.Trashes"
: > "$volume/.Trashes"

open -n -W --stdout "$probe_directory/run.log" --stderr "$probe_directory/run.err" "$probe_bundle" \
  --args -volumeWithoutTrash "$volume"
cat "$probe_directory/run.log"
echo "OUTPUT: $HOME/Library/Containers/com.macshot.recovery-probe/Data/Library/Application Support/recovered-recordings-probe"
grep -q "^DONE failures=0$" "$probe_directory/run.log"
