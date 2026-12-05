#!/usr/bin/env bash
# Runs the app's on-device self-test (App/SelfTest.swift) on a connected iPhone and pulls the results.
#
#   BUNDLE_ID=com.yourname.incarnateedge DEVICE=<udid> scripts/device-selftest.sh [--no-install] [-- extra app args]
#
# Expects scripts/build-iphone.sh to have run once (app built, GGUF and AudioModels copied to Documents).
# Pushes Fixtures/*Gold.json and .local/AudioFixtures (scripts/make-audio-fixtures.py) to Documents/SelfTest,
# launches the app with -SelfTest, waits for "SELFTEST DONE", and copies results.json and progress.log
# to .local/SelfTest/<timestamp>/. Extra app args, e.g. -- -SelfTestModel 1.7b, are passed through.
set -euo pipefail
cd "$(dirname "$0")/.."

: "${BUNDLE_ID:?Set BUNDLE_ID to the bundle identifier of the installed app}"
: "${DEVICE:?Set DEVICE to the iPhone UDID (xcrun devicectl list devices)}"
CONFIG="${CONFIG:-Release}"
TIMEOUT="${TIMEOUT:-3600}"
install=1
extra=()
while (($#)); do
  case "$1" in
    --no-install) install=0 ;;
    --) shift; extra=("$@"); break ;;
    *) echo "unknown option $1"; exit 2 ;;
  esac
  shift
done

copy_to() {
  xcrun devicectl device copy to --device "$DEVICE" --domain-type appDataContainer \
    --domain-identifier "$BUNDLE_ID" --source "$1" --destination "Documents/$2" >/dev/null
}
copy_from() {
  xcrun devicectl device copy from --device "$DEVICE" --domain-type appDataContainer \
    --domain-identifier "$BUNDLE_ID" --source "Documents/$1" --destination "$2" >/dev/null 2>&1
}

if ((install)); then
  echo "==> Installing"
  xcrun devicectl device install app --device "$DEVICE" "DerivedData-device/Build/Products/$CONFIG-iphoneos/IncarnateEdge.app" >/dev/null
fi

echo "==> Pushing fixtures to Documents/SelfTest"
for gold in Fixtures/*Gold.json; do copy_to "$gold" "SelfTest/$(basename "$gold")"; done
if [[ -d .local/AudioFixtures ]]; then
  for f in .local/AudioFixtures/*.wav .local/AudioFixtures/*.gold.json .local/AudioFixtures/*.assemblyai.json .local/AudioFixtures/*.deepgram.json .local/AudioFixtures/*.reference.txt; do
    if [[ -f "$f" ]]; then copy_to "$f" "SelfTest/$(basename "$f")"; fi
  done
else
  echo "    no .local/AudioFixtures (run scripts/make-audio-fixtures.py); audio cases will be skipped"
fi

echo "==> Launching with -SelfTest ${extra[*]:-}"
# "--" keeps devicectl from parsing the app's own dash arguments as its options.
xcrun devicectl device process launch --device "$DEVICE" --terminate-existing "$BUNDLE_ID" -- -SelfTest ${extra[@]+"${extra[@]}"} >/dev/null

out=".local/SelfTest/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$out"
echo "==> Waiting (results in $out)"
start=$SECONDS
seen=0
while (( SECONDS - start < TIMEOUT )); do
  sleep 15
  if copy_from SelfTest/progress.log "$out/progress.log"; then
    lines=$(wc -l < "$out/progress.log")
    if (( lines > seen )); then sed -n "$((seen + 1)),${lines}p" "$out/progress.log"; seen=$lines; fi
    grep -q "SELFTEST DONE" "$out/progress.log" && break
  fi
done
copy_from SelfTest/results.json "$out/results.json" || echo "results.json not found"
grep -q "SELFTEST DONE" "$out/progress.log" 2>/dev/null || echo "Self-test did not finish within ${TIMEOUT}s (app crashed, was killed, or is still running)."
echo "==> $out"
