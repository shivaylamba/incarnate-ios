# Incarnate Edge for iOS

> **Trying the app?** See [the demo guide](docs/DEMO.md): record a conversation and get who spoke, decisions, follow-ups and open questions, all on the iPhone. The engineering workbench is under Settings › Developer tools.

A native SwiftUI feasibility workbench for local transcript extraction, batch speech recognition, anonymous diarization and deterministic delivery metrics. It is not a production app or an AssemblyAI replacement.

## Run on an iOS 26 simulator

From the repository root, using Xcode 26.6 on Apple Silicon:

```sh
swift test
scripts/build-llama.sh
scripts/download-gguf.sh
scripts/download-audio-models.sh
scripts/make-audio-fixtures.py
xcrun simctl list devices booted
STAGE_LOCAL_FIXTURES=1 scripts/run-simulator.sh <booted-simulator-UDID>
```

The llama build uses CMake; audio fixture generation uses Python 3, macOS `say` and FFmpeg. Downloads are explicit, pinned and kept in ignored `.local/`. The checked-in Xcode project does not require XcodeGen to build. The simulator command sets `CODE_SIGNING_ALLOWED=NO SWIFT_VERSION=5.0` for the pinned FluidAudio dependency. A physical iPhone build needs an iOS 26 device and a signing team; it was not tested.

In **Settings**, import the pinned Qwen GGUF and install the `AudioModels` folder from Files → On My iPhone → Incarnate Edge. **Local GGUF · Qwen3 4B Instruct** (Qwen3-4B-Instruct-2507, about 2.5 GB, Apache-2.0) is the default when no preference is saved. It needs roughly 3.4 GB of free memory, and the app refuses to load it with a clear message on phones that can't fit it. Qwen3 1.7B (`scripts/download-gguf.sh qwen3-1.7b`) remains available for those phones. Importing weights does not change the selected provider. The tested simulators reported Apple Foundation Models available, but actual generation failed; the Mac VM reported ineligible. See [evaluation](docs/EVALUATION.md) for runtime errors.

In **Audio → Batch audio**, select **Apple SpeechTranscriber (en-US)** and **Install Apple Speech Assets (en-US)** to request the system-managed assets. The tested iOS 26.5 simulator returned an unsupported runtime status and did not install the assets. Parakeet is the default; choosing Apple does not silently switch providers.

For the optional 3B recall experiment, review the [Qwen Research License (non-commercial evaluation only)](https://huggingface.co/Qwen/Qwen2.5-3B-Instruct-GGUF/blob/7dabda4d13d513e3e842b20f0d435c732f172cbe/LICENSE), run `scripts/download-gguf.sh 3b`, stage and import it, then select **Local GGUF · 3B**. The faster optional 1.5B artifact uses Apache-2.0; download with `scripts/download-gguf.sh 1.5b` and select **Local GGUF**.

The default download is the pinned third-party Bartowski Q4_K_M quantization of [Qwen3-4B-Instruct-2507](https://huggingface.co/Qwen/Qwen3-4B-Instruct-2507), whose upstream weights are Apache-2.0. See [the fixture results](docs/EVALUATION.md) for accuracy and latency tradeoffs.

## Install on your iPhone (one command)

Device prerequisites, once per phone:
1. **Developer Mode** on: Settings → Privacy & Security → Developer Mode (the phone restarts).
2. Plug it into the Mac, unlock it and tap **Trust**.
3. After the first install, **trust the developer profile** (Settings → General → VPN & Device Management) **with internet on**: iOS verifies the profile online once. After that the app runs offline, including in Airplane mode.
4. Set **Auto-Lock to Never** (Settings → Display & Brightness) while the Mac installs files or runs the self-test, or the USB connection drops.

Then, on a Mac with Xcode 26+ signed in to your Apple ID:

```sh
TEAM_ID=ABCDE12345 BUNDLE_ID=com.yourname.incarnateedge scripts/build-iphone.sh
```

The script builds llama.cpp with Metal, downloads the pinned models (checksums verified), signs and installs the app, and copies the model files into the app's Documents. On the phone, open Settings in the app and import them from Files → On My iPhone → Incarnate Edge.

On an iPhone 15 (6 GB, no Apple Intelligence):
- A fresh install picks the model from the memory the app may actually use: Qwen3-4B when about 3.7 GB is free (the iPhone 15 measured about 4.3 GB), otherwise Qwen3-1.7B with a message explaining why. The 1.7B is labelled a low-memory fallback with lower accuracy; on the device it found few items. Download both (`MODEL=both`, the default) and import them. If the 4B doesn't fit at analysis time, the app says so instead of crashing.
- Apple Foundation Models is unavailable, so use Local GGUF.
- Parakeet ASR and diarization do not need Apple Intelligence.

The first time, iOS asks you to trust the developer profile (Settings → General → VPN & Device Management) and needs internet to verify it. Set Auto-Lock to Never while the Mac talks to the phone, or the connection drops.

### On-device self-test

The app has a test mode that runs the real pipelines on the phone and scores them against known answers: transcript extraction on both gold sets, then transcription, speakers, wearer matching and speech-to-findings on the synthetic clips.

```sh
python3 scripts/make-audio-fixtures.py
BUNDLE_ID=com.yourname.incarnateedge DEVICE=<udid> scripts/device-selftest.sh
```

Pass app options after `--`: `-SelfTestModel 1.7b|4b`, `-SelfTestOnly extraction|audio`, `-SelfTestFixtures alternating,overlap`, `-SelfTestIncludeLong`, `-SelfTestExpectedSpeakers N`, `-SelfTestCompareExpectedSpeakers`, `-SelfTestSoakMinutes 60` (start over USB, then unplug for battery data). `-SelfTestDiarizationSweep` compares speaker settings (before/after, quiet-speaker check, thresholds, Nemotron) on every clip with gold; `-SelfTestReferenceSemantics` also compares findings with those extracted from a cloud reference transcript. Create references for authorized recordings with `scripts/cloud-reference.py --consent` (Mac only, opt-in) and summarise results with `scripts/benchmark-report.py`. See [the live-test follow-up](docs/LIVE-TEST-FOLLOWUP.md). An AssemblyAI or Deepgram transcript saved as `.local/AudioFixtures/<name>.assemblyai.json` / `<name>.deepgram.json` is pushed with the clip and used as a scoring reference.

**Without a Mac:** debug and TestFlight builds have **Settings → Diagnostics → Run self-test**. It uses the bundled gold transcripts (and any clips already in Files → Incarnate Edge → SelfTest), then offers **Share results** for `results.json`. Results and a progress log are copied to `.local/SelfTest/<timestamp>/`. Findings from the first iPhone 15 campaign and the resulting work list are in [improvements](docs/improvements.md).

## Five-minute demo

1. After setup, enable airplane mode on a physical device if available (this has not been verified here). On the simulator, use the staged files.
2. In **Transcript**, import `Meeting.txt`, analyze locally, open an evidence quote, and export session JSON. The tiny demo model can miss findings.
3. In **Audio**, import `alternating.wav`, inspect the speaker timeline and measured behavior, and save the JSON report. Anonymous labels are not wearer identity; compare the predicted count with the two reference voices.
4. In **Benchmarks**, inspect stage timings and export CSV. Check [evaluation](docs/EVALUATION.md) for quality denominators and [feasibility](docs/FEASIBILITY_REPORT.md) for the untested areas.

See [architecture](docs/ARCHITECTURE.md), [privacy](docs/PRIVACY.md), [status](docs/STATUS.md) and [research notes](docs/RESEARCH.md). The December 2026 changes are summarised at the top of [status](docs/STATUS.md).

### Host extraction evaluation (no device needed)

```sh
# Build llama.cpp b8500 (the app's pinned commit) for the host, then:
llama-server -m .local/qwen3-4b-instruct-2507-q4_k_m.gguf -c 4096 --port 8080 &
swift run -c release extract-eval 4b-v2                                    # Fixtures/TranscriptGold.json
swift run -c release extract-eval 4b-v2 --gold Fixtures/HeldOutGold.json   # independent held-out set
```
