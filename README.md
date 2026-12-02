# Incarnate Edge for iOS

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

In **Settings**, import the pinned Qwen GGUF and install the `AudioModels` folder from Files → On My iPhone → Incarnate Edge. **Local GGUF · Qwen3 1.7B** is the default when no preference is saved. Importing weights does not change the selected provider. The tested simulators reported Apple Foundation Models available, but actual generation failed; the Mac VM reported ineligible. See [evaluation](docs/EVALUATION.md) for runtime errors.

In **Audio → Batch audio**, select **Apple SpeechTranscriber (en-US)** and **Install Apple Speech Assets (en-US)** to request the system-managed assets. The tested iOS 26.5 simulator returned an unsupported runtime status and did not install the assets. Parakeet is the default; choosing Apple does not silently switch providers.

For the optional 3B recall experiment, review the [Qwen Research License (non-commercial evaluation only)](https://huggingface.co/Qwen/Qwen2.5-3B-Instruct-GGUF/blob/7dabda4d13d513e3e842b20f0d435c732f172cbe/LICENSE), run `scripts/download-gguf.sh 3b`, stage and import it, then select **Local GGUF · 3B**. The faster optional 1.5B artifact uses Apache-2.0; download with `scripts/download-gguf.sh 1.5b` and select **Local GGUF**.

The default download is the pinned third-party Bartowski Q4_K_M quantization of [Qwen3-1.7B](https://huggingface.co/Qwen/Qwen3-1.7B), whose upstream weights are Apache-2.0. See [the fixture results](docs/EVALUATION.md) for accuracy and latency tradeoffs.

## Five-minute demo

1. After setup, enable airplane mode on a physical device if available (this has not been verified here). On the simulator, use the staged files.
2. In **Transcript**, import `Meeting.txt`, analyze locally, open an evidence quote, and export session JSON. The tiny demo model can miss findings.
3. In **Audio**, import `alternating.wav`, inspect the speaker timeline and measured behavior, and save the JSON report. Anonymous labels are not wearer identity; compare the predicted count with the two reference voices.
4. In **Benchmarks**, inspect stage timings and export CSV. Check [evaluation](docs/EVALUATION.md) for quality denominators and [feasibility](docs/FEASIBILITY_REPORT.md) for the untested areas.

See [architecture](docs/ARCHITECTURE.md), [privacy](docs/PRIVACY.md), and [status](docs/STATUS.md).
