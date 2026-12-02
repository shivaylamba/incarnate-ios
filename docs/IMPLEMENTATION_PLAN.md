# Implementation plan

Greenfield repository. Host: Apple Silicon macOS 26.6, Xcode 26.6
(17F113), Swift 6.3.3, iOS simulator SDK 26.5; Xcode 27 RC also installed.
Two virtual iPhone 17s are booted (iOS 26.5 and 27.0). No valid signing
identity or physical iPhone; signed hardware performance and airplane-mode
validation are out of scope on this host. Simulator builds disable signing.

1. Create an Xcode workbench with portable SwiftPM core, canonical import,
   evidence validation, bounded semantic processing, and gold cases. Probe
   Foundation Models at runtime; its SDK exposes guided generation and
   availability. If unavailable on the VM, use pinned llama.cpp and a
   verified Qwen GGUF to exercise the same semantic path.
2. Decode WAV/M4A using AVFoundation and evaluate pinned FluidAudio
   Parakeet and an offline diarizer. Gate asset setup explicitly; avoid
   concurrent residency of heavy models. Align timelines separately.
3. Compute deterministic delivery metrics and export measured evaluation.
   Run simulator flows and document what they do and do not establish.
4. Attempt hardware-independent P1 experiments in priority order after P0;
   defer unmeasurable or unstable features rather than mock them.

Only synthetic fixtures, model references and verified configuration enter
Git. No transcript/audio requests or cloud inference.
