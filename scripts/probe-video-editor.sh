#!/bin/bash
# Build the real app in a private source copy with the Studio probe as its
# entry point, and open a video in the real editor.
#
# Usage: scripts/probe-video-editor.sh /path/to/fixture.mp4 [--audio-merge] [--normal] [--app PATH]
#        scripts/probe-video-editor.sh --build-only [--normal]
#
#   --audio-merge  open the audio mixer with the fixture first
#   --normal       the normal variant's interface instead of the offline one
#                  (never signed in to an upload provider)
#   --build-only   build and print the app's path, for runs with --app
#   --app PATH     use an app built earlier instead of building again
#
# Scripted runs: PROBE_COMMANDS names a file whose lines are commands (see
# `probe(_:)` in VideoEditorWindowController); each line appended to it runs
# once and prints its result to run.log. PROBE_OUT is where snapshots go,
# PROBE_VIDEO opens that file in place of a private copy (its project is saved
# beside it) and PROBE_ROOT is treated as the recordings folder.
#
# Saves replace only the private copy printed below; the input is untouched.
# The probe has a bundle id and a home folder of its own: no real preferences,
# recordings or history are read or written, and it never takes the focus.
set -euo pipefail
cd "$(dirname "$0")/.."

usage() { sed -n '5,6s/^# //p' "$0" >&2; exit 2; }
probe_source=""
probe_app=""
probe_audio_merge=false
probe_build_only=false
probe_conditions="OFFLINE VIDEO_EDITOR_PROBE"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --audio-merge) probe_audio_merge=true ;;
    --normal) probe_conditions="VIDEO_EDITOR_PROBE" ;;
    --build-only) probe_build_only=true ;;
    --app) [[ $# -ge 2 && -d "$2" ]] || usage; probe_app=$2; shift ;;
    -*) echo "Unknown probe option: $1" >&2; usage ;;
    *) [[ -z "$probe_source" && -f "$1" ]] || usage; probe_source=$1 ;;
  esac
  shift
done
[[ $probe_build_only == true || -n "$probe_source" || -n "${PROBE_VIDEO:-}" ]] || usage

probe_directory=$(mktemp -d "${TMPDIR:-/tmp}/macshot-source-editor-probe.XXXXXX")
echo "PROBE DIRECTORY: $probe_directory"

if [[ -z "$probe_app" ]]; then
  cp -R macshot macshotOCRService macshot.xcodeproj "$probe_directory/"
  cp scripts/probe-video-editor.swift "$probe_directory/macshot/main.swift"
  # Reuse an existing package checkout instead of fetching the packages again.
  packages=()
  [[ -d build/spm ]] && packages=(-clonedSourcePackagesDirPath "$PWD/build/spm")
  # Unsandboxed, unlike the other probes, so that scripted runs can hand it
  # fixtures and collect its pictures anywhere.
  xcodebuild -project "$probe_directory/macshot.xcodeproj" -scheme macshot -configuration "${CONFIGURATION:-Release}" \
    -derivedDataPath "$probe_directory/build" -destination 'platform=macOS' \
    ${packages[@]+"${packages[@]}"} -scmProvider system -packageAuthorizationProvider netrc \
    CODE_SIGNING_ALLOWED=NO MACSHOT_BUNDLE_ID=com.macshot.source-editor-probe MACSHOT_PRODUCT_NAME="Studio Probe" \
    "SWIFT_ACTIVE_COMPILATION_CONDITIONS=\$(inherited) $probe_conditions" \
    build > "$probe_directory/build.log" 2>&1 || { grep -E "error:" "$probe_directory/build.log" | sort -u | head -20; exit 1; }
  probe_app="$probe_directory/Studio Probe.app"
  mv "$probe_directory"/build/Build/Products/*/"Studio Probe.app" "$probe_app"
  # Ad hoc and without entitlements: signing needs no identity here.
  codesign --force --deep --sign - "$probe_app" 2>> "$probe_directory/build.log"
  rm -rf "$probe_directory/build" "$probe_directory/macshot" "$probe_directory/macshotOCRService" "$probe_directory/macshot.xcodeproj"
fi
echo "PROBE APP: $probe_app"
[[ $probe_build_only == true ]] && exit 0

mkdir -p "$probe_directory/home/Library/Preferences"
if [[ -z "${PROBE_VIDEO:-}" ]]; then
  cp "$probe_source" "$probe_directory/input.mp4"
  export PROBE_VIDEO="$probe_directory/input.mp4"
  echo "Saving in this editor replaces only: $PROBE_VIDEO"
fi
export PROBE_AUDIO_MERGE=$probe_audio_merge
export PROBE_OUT=${PROBE_OUT:-$probe_directory}
CFFIXED_USER_HOME="$probe_directory/home" "$probe_app/Contents/MacOS/Studio Probe" \
  > "$probe_directory/run.log" 2> "$probe_directory/run.err"
cat "$probe_directory/run.log"
