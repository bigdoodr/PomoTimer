#!/bin/zsh
# Raw App Store captures for PomoLedger, without UI tests.
#
# Builds a Debug copy (screenshot mode is Debug-only) and launches each scene with
# -screenshotScene <scene>. The app shows made-up data and never touches your real files.
#
# Run from the repo:
#   iPhone 6.9":  zsh scripts/capture_screenshots.sh
#   iPad 13":     PREFIX=ipad13 zsh scripts/capture_screenshots.sh
#   iPhone Duo:   PREFIX=duo_outer zsh scripts/capture_screenshots.sh
#                 PREFIX=duo_inner zsh scripts/capture_screenshots.sh   (unfold the simulator first)
#   Mac:          PREFIX=mac zsh scripts/capture_screenshots.sh
#   Some scenes:  SCENES="01:resume 04:recap" zsh scripts/capture_screenshots.sh
#   Other device: DEVICE_NAME="iPhone 17 Pro Max" zsh scripts/capture_screenshots.sh
# Mac captures need a Retina display, and the first run asks for Screen Recording permission for
# your terminal app.
# Scenes: resume, suggestions, focus, recap, week, summary, and hyperfocus (Mac only).
set -euo pipefail

PREFIX=${PREFIX:-iphone69}
OUT=${OUT:-"$HOME/Library/Mobile Documents/com~apple~CloudDocs/ClaudeCoWork/Personal-App-Development/PomoLedger/raw"}
BUNDLE="rocks.scruggsfam.PomoLedger"
DD=${DD:-/tmp/pomoledger-capture-dd}
WAIT=${WAIT:-6}
BUILD_ARGS=(${=BUILD_ARGS:-})
SCENE_ARRAY=(${=SCENES:-01:resume 02:focus 03:recap 04:suggestions 05:week 06:summary})

DISPLAY_ARG=()   # the Duo has two screens, so simctl must be told which one
case "$PREFIX" in
  iphone69) MATCH="iPhone .* Pro Max"; EXPECT="1320x2868" ;;
  ipad13)   MATCH="iPad Pro 13-inch.*"; EXPECT="2064x2752" ;;
  duo_outer) MATCH="iPhone Duo"; EXPECT="1398x2034"; DISPLAY_ARG=(--display=1) ;;
  duo_inner) MATCH="iPhone Duo"; EXPECT=""; DISPLAY_ARG=(--display=3) ;;   # 2007x2853 or 2853x2007
  mac)      MATCH=""; EXPECT="" ;;
  *)        MATCH=${DEVICE_NAME:?Set DEVICE_NAME for a custom PREFIX}; EXPECT="" ;;
esac
MATCH=${DEVICE_NAME:-$MATCH}

[[ -d PomoLedger.xcodeproj ]] || { echo "Run this from the PomoTimer repo."; exit 1; }
mkdir -p "$OUT"

check() {   # file scene
  local dims
  dims=$(sips -g pixelWidth -g pixelHeight "$1" | awk '/pixelWidth/{w=$2}/pixelHeight/{h=$2}END{print w"x"h}')
  if [[ -n "$EXPECT" && "$dims" != "$EXPECT" ]]; then
    echo "Check $2: $dims, expected $EXPECT"
  else
    echo "$2: $dims"
  fi
}

build() {   # destination
  xcodebuild -project PomoLedger.xcodeproj -scheme PomoLedger -configuration Debug \
    -destination "$1" -derivedDataPath "$DD" "${BUILD_ARGS[@]}" build -quiet
}

if [[ "$PREFIX" == mac ]]; then
  [[ -n "${SCENES:-}" ]] || SCENE_ARRAY+=(07:hyperfocus)
  build "platform=macOS"
  for entry in "${SCENE_ARRAY[@]}"; do
    num=${entry%%:*}; scene=${entry#*:}
    file="$OUT/mac_${num}_${scene}.png"
    log=$(mktemp)
    open -n -F --stdout "$log" "$DD/Build/Products/Debug/PomoLedger.app" --args -screenshotScene "$scene" \
      -AppleShowScrollBars WhenScrolling
    window=""
    for _ in {1..60}; do
      window=$(sed -n 's/^POMOLEDGER_WINDOW=//p' "$log")
      [[ -n "$window" ]] && break
      sleep 0.5
    done
    if [[ -n "$window" ]]; then
      screencapture -x -o -l "$window" "$file" && check "$file" "$scene"
    else
      echo "$scene: the app didn't report its window"
    fi
    pkill -f "PomoLedger -screenshotScene $scene" || true   # only the copy started above
    sleep 1
  done
  exit 0
fi

UDID=$(xcrun simctl list devices available -j | /usr/bin/python3 -c '
import json, re, sys
found = [d for _, ds in sorted(json.load(sys.stdin)["devices"].items(), reverse=True)
         for d in ds if re.fullmatch(sys.argv[1], d["name"])]
found.sort(key=lambda d: d["state"] != "Booted")
print(found[0]["udid"] if found else "")' "$MATCH")
[[ -n "$UDID" ]] || { echo "No simulator matches '$MATCH'."; xcrun simctl list devices available; exit 1; }
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b >/dev/null
build "id=$UDID"
xcrun simctl install "$UDID" "$DD/Build/Products/Debug-iphonesimulator/PomoLedger.app"
xcrun simctl ui "$UDID" appearance light
xcrun simctl status_bar "$UDID" override --time "9:41" --batteryState charged --batteryLevel 100 \
  --cellularBars 4 --wifiBars 3 || true

for entry in "${SCENE_ARRAY[@]}"; do
  num=${entry%%:*}; scene=${entry#*:}
  file="$OUT/${PREFIX}_${num}_${scene}.png"
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl launch "$UDID" "$BUNDLE" -screenshotScene "$scene" >/dev/null
  sleep "$WAIT"
  # Capture to /tmp first: the simulator can't always write to iCloud Drive folders.
  tmp=$(mktemp -d)/shot.png
  xcrun simctl io "$UDID" screenshot "${DISPLAY_ARG[@]}" --type=png "$tmp" >/dev/null
  mv -f "$tmp" "$file"; check "$file" "$scene"
done
echo "Files are in $OUT"
