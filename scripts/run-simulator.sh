#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
device="${1:?Usage: scripts/run-simulator.sh <booted-simulator-UDID>}"
[[ -d .local/LlamaRuntime.xcframework ]] || scripts/build-llama.sh
xcodebuild -project IncarnateEdge.xcodeproj -scheme IncarnateEdge \
  -destination "platform=iOS Simulator,id=$device" -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO SWIFT_VERSION=5.0 build
xcrun simctl install "$device" DerivedData/Build/Products/Debug-iphonesimulator/IncarnateEdge.app
if [[ "${STAGE_LOCAL_FIXTURES:-0}" == 1 ]]; then
  root="$(xcrun simctl get_app_container "$device" ai.incarnate.edge data)"
  mkdir -p "$root/Documents"
  cp -n Fixtures/Meeting.txt "$root/Documents/"
  for path in .local/qwen2.5-{1.5b,3b}-instruct-q4_k_m.gguf .local/qwen3-1.7b-q4_k_m.gguf .local/qwen3-4b-instruct-2507-q4_k_m.gguf .local/AudioFixtures/*.wav; do
    [[ ! -f "$path" ]] || cp -n "$path" "$root/Documents/"
  done
  if [[ -d .local/AudioModels && ! -e "$root/Documents/AudioModels" ]]; then
    cp -R .local/AudioModels "$root/Documents/"
  fi
fi
xcrun simctl launch "$device" ai.incarnate.edge
