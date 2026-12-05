#!/usr/bin/env bash
# Builds, signs and installs Incarnate Edge on a USB/Wi-Fi-paired iPhone, then copies the pinned
# model files into the app's Documents folder so they can be imported from Files.
#
#   TEAM_ID=ABCDE12345 BUNDLE_ID=com.yourname.incarnateedge scripts/build-iphone.sh
#
# Optional: MODEL=qwen3-1.7b|qwen3-4b|both (default: both), DEVICE=<udid or name>, CONFIG=Release|Debug.
# Needs: macOS with Xcode 26+ signed in to your Apple ID (Xcode > Settings > Accounts), CMake
# (brew install cmake), the iPhone on iOS 26+ with Developer Mode on (Settings > Privacy & Security).
set -euo pipefail
cd "$(dirname "$0")/.."

: "${TEAM_ID:?Set TEAM_ID to your Apple Developer Team ID (Xcode > Settings > Accounts > your team)}"
: "${BUNDLE_ID:?Set BUNDLE_ID to a bundle identifier you own, e.g. com.yourname.incarnateedge}"
MODEL="${MODEL:-both}"
CONFIG="${CONFIG:-Release}"

step() { printf '\n==> %s\n' "$*"; }

step "Checking tools"
xcodebuild -version
command -v cmake >/dev/null || { echo "CMake not found: brew install cmake"; exit 1; }

step "Finding the iPhone"
devices_json="$(mktemp)"
xcrun devicectl list devices --json-output "$devices_json" >/dev/null
UDID="$(python3 - "$devices_json" "${DEVICE:-}" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
want = sys.argv[2]
found = []
for d in data.get("result", {}).get("devices", []):
    hw, props = d.get("hardwareProperties", {}), d.get("deviceProperties", {})
    if hw.get("platform") != "iOS":
        continue
    udid, name = hw.get("udid", ""), props.get("name", "")
    if not want or want in (udid, name, d.get("identifier", "")):
        found.append((udid, name, hw.get("productType", "")))
if not found:
    sys.exit("No paired iPhone found. Connect it, unlock it and tap Trust; enable Developer Mode.")
if len(found) > 1 and not want:
    sys.exit("Several iPhones found; set DEVICE to one of: " + ", ".join(f"{n} ({u})" for u, n, _ in found))
udid, name, product = found[0]
print(udid)
print(f"Using {name} ({product}, {udid})", file=sys.stderr)
PY
)"
rm -f "$devices_json"

step "Building llama.cpp b8500 (Metal for the device slice)"
scripts/build-llama.sh

step "Downloading pinned models (checksums verified)"
scripts/download-audio-models.sh
case "$MODEL" in
  qwen3-1.7b) scripts/download-gguf.sh qwen3-1.7b ;;
  qwen3-4b) scripts/download-gguf.sh qwen3-4b ;;
  both) scripts/download-gguf.sh qwen3-1.7b; scripts/download-gguf.sh qwen3-4b ;;
  *) echo "MODEL must be qwen3-1.7b, qwen3-4b or both"; exit 2 ;;
esac

build() {
  xcodebuild -project IncarnateEdge.xcodeproj -scheme IncarnateEdge -configuration "$CONFIG" \
    -destination "platform=iOS,id=$UDID" -derivedDataPath DerivedData-device -allowProvisioningUpdates \
    DEVELOPMENT_TEAM="$TEAM_ID" PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" CODE_SIGN_STYLE=Automatic \
    SWIFT_VERSION=5.0 "$@" build
}

step "Recording build identity (shown in the app's Settings)"
BUILD_INFO=Fixtures/BuildInfo.json
cp "$BUILD_INFO" "$BUILD_INFO.bak"
trap 'mv -f "$BUILD_INFO.bak" "$BUILD_INFO"' EXIT
COMMIT="$(git rev-parse HEAD 2>/dev/null || echo unknown)"
BRANCH="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)"
DIRTY=false; [[ -n "$(git status --porcelain --untracked-files=no 2>/dev/null)" ]] && DIRTY=true
printf '{"commit": "%s", "branch": "%s", "date": "%s", "dirty": %s}\n' "$COMMIT" "$BRANCH" "$(date -u +%Y-%m-%dT%H:%MZ)" "$DIRTY" > "$BUILD_INFO"
echo "  $BRANCH@${COMMIT:0:7}$([[ $DIRTY == true ]] && echo ' (uncommitted changes)')"

step "Building and signing the app ($CONFIG)"
if ! build; then
  # Some teams cannot provision the increased-memory-limit entitlement. Retry without entitlements;
  # the app still checks free memory before loading a model.
  echo "Signed build failed; retrying without the increased-memory-limit entitlement."
  build CODE_SIGN_ENTITLEMENTS=""
fi
APP="DerivedData-device/Build/Products/$CONFIG-iphoneos/IncarnateEdge.app"
[[ -d "$APP" ]] || { echo "Build product not found at $APP"; exit 1; }

step "Installing on the iPhone"
xcrun devicectl device install app --device "$UDID" "$APP"

step "Copying model files into the app's Documents (visible in Files > On My iPhone > Incarnate Edge)"
copy() {
  xcrun devicectl device copy to --device "$UDID" --domain-type appDataContainer \
    --domain-identifier "$BUNDLE_ID" --source "$1" --destination "Documents/$2" >/dev/null
}
for gguf in .local/qwen3-1.7b-q4_k_m.gguf .local/qwen3-4b-instruct-2507-q4_k_m.gguf; do
  [[ -f "$gguf" ]] && { echo "  $(basename "$gguf")"; copy "$gguf" "$(basename "$gguf")"; }
done
while read -r _ path; do
  copy ".local/AudioModels/$path" "AudioModels/$path"
done < Fixtures/AudioModels.sha256
echo "  AudioModels/ ($(wc -l < Fixtures/AudioModels.sha256 | tr -d ' ') files)"
[[ -f Fixtures/Meeting.txt ]] && copy Fixtures/Meeting.txt Meeting.txt

step "Launching"
xcrun devicectl device process launch --device "$UDID" "$BUNDLE_ID" || true

cat <<'DONE'

Installed. On the iPhone:
  1. If iOS says "Untrusted Developer": Settings > General > VPN & Device Management > trust your team
     (needs internet once).
  2. Open Incarnate. On first launch it installs the models it finds in its Files folder by itself
     (about a minute, checksums verified), then opens on "Today".
  3. Tap the red record button, talk, tap stop: the transcript, speakers, decisions and follow-ups
     appear after a minute or two, all computed on the phone. "Try a sample" works without recording.
  4. The engineering workbench and self-test are under Settings (top-left) > Developer tools.
DONE
