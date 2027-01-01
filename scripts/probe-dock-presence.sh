#!/bin/bash
# Check, with real editor windows, when macshot keeps its Dock icon
# (macshot/Services/DockPresence.swift), and what scripts/build-local.sh
# then sees through lsappinfo before it quits a running copy. Builds the
# real editor into an isolated app (its own bundle id and sandbox container)
# from a private source copy whose main.swift is
# scripts/probe-dock-presence.swift. The app pauses at each checkpoint while
# this script asks build-local.sh's own open_window_state. Prints PASS/FAIL
# and fails if anything does, keeping its build folder for a look; after a
# pass it removes the folder.
set -euo pipefail
cd "$(dirname "$0")/.."
repository=$PWD
probe_id=com.macshot.dock-presence-probe
probe_directory=$(mktemp -d "${TMPDIR:-/tmp}/macshot-dock-presence-probe.XXXXXX")
cp -R macshot macshotOCRService macshot.xcodeproj "$probe_directory/"
cp scripts/probe-dock-presence.swift "$probe_directory/macshot/main.swift"
echo "PROBE DIRECTORY: $probe_directory"
packages=()
if [[ -d build/spm/checkouts ]]; then
  # This checkout's packages, already fetched: no network, no keychain.
  packages=(-clonedSourcePackagesDirPath "$repository/build/spm" -skipPackageUpdates)
fi
xcodebuild -project "$probe_directory/macshot.xcodeproj" -scheme macshot -configuration Release \
  -derivedDataPath "$probe_directory/build" -destination 'platform=macOS' \
  -scmProvider system -packageAuthorizationProvider netrc -onlyUsePackageVersionsFromResolvedFile \
  ${packages[@]+"${packages[@]}"} \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= \
  MACSHOT_BUNDLE_ID="$probe_id" \
  build > "$probe_directory/build.log" 2>&1 || { grep -E "error:" "$probe_directory/build.log" | head -20; exit 1; }
probe_bundle="$probe_directory/build/Build/Products/Release/macshot.app"
codesign --force --sign - --entitlements "$probe_directory/macshot/macshot.entitlements" "$probe_bundle"
echo "PROBE APP: $probe_bundle"

# Sourced, build-local.sh only defines its functions.
# shellcheck source=scripts/build-local.sh
source scripts/build-local.sh
bundle_id=$probe_id app_name=macshot
if app_is_running; then
  echo "A copy of the probe is already running; quit it and run this again." >&2
  exit 1
fi

log="$probe_directory/run.log"
: > "$log"
open -n --stdout "$log" --stderr "$probe_directory/run.err" "$probe_bundle"
failures=0 handled=0 finished=0 deadline=$((SECONDS + 180))
while (( SECONDS < deadline && ! finished )); do
  # Whole lines only: read skips a line still being written until it ends.
  while IFS= read -r line; do
    handled=$((handled + 1))
    case $line in
      "CHECKPOINT "*)
        read -r _ name expected <<<"$line"
        state=$(open_window_state)
        if [[ ${state:-none} == "$expected" ]]; then
          echo "PASS: build-local.sh sees '${state:-none}' at $name"
        else
          echo "FAIL: build-local.sh sees '${state:-none}' at $name, expected '$expected'"
          failures=$((failures + 1))
        fi
        ;;
      DONE*) echo "$line"; finished=1 ;;
      FAIL:*) echo "$line"; failures=$((failures + 1)) ;;
      *) echo "$line" ;;
    esac
  done < <(tail -n "+$((handled + 1))" "$log")
  sleep 0.2
done
if (( ! finished )); then
  echo "FAIL: the probe didn't finish within 180 s (log: $log, errors: $probe_directory/run.err)"
  failures=$((failures + 1))
fi
echo "Dock presence probe: $failures failure(s)"
if (( failures )); then
  echo "Kept for a look: $probe_directory"
  exit 1
fi
# Everything it found is printed above; the build is about 700 MB.
for _ in 1 2 3 4 5 6 7 8 9 10; do if app_is_running; then sleep 1; fi; done
rm -rf "${probe_directory:?}"
