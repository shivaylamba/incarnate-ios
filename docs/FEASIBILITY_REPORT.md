# Feasibility report

| Requirement | Tested result | Next experiment |
| --- | --- | --- |
| TXT/canonical JSON | Viable: TXT in Files UI, canonical JSON in portable tests, session JSON exported | Test messy customer-format transcripts with consent |
| Apple native reasoning | Not viable on the tested runtime. The host was a macOS VM, which Apple does not support for Apple Intelligence, and the Simulator borrows the host's model | Physical Apple Intelligence iPhone, or a native (non-VM) Apple-silicon Mac with Apple Intelligence on |
| Long transcripts | Promising: portable chunking/coverage and dedupe pass; real model stress not run | Measure partial failures and recall on long real runs |
| Local batch ASR | Promising: successful synthetic WAV, 0/50 word errors | Test real multi-speaker audio, noisy and overlapping clips |
| Anonymous diarization and alignment | Re-test needed: FluidAudio was upgraded from its Jan 2026 pin to v0.18.5. That version fixes an inverted clustering threshold, missing constrained assignment, trimmed overlap, zero-vote spans and digital-silence features, so earlier DER numbers predate the fixes | Re-run VoxConverse and synthetic clips on device; use real-speech synthetic mixtures |
| Observable behavior | Promising: deterministic metric tests and measured export; accuracy depends on stage coverage | Score event precision/recall and pacing error with human gold |
| Benchmarks and export | Viable in the workbench: JSON/CSV exported and scored; single simulator timing | Physically benchmark memory, latency, energy and thermal behavior |
| Wearer identity | Implemented, not validated: session-level closed-set decision (one speaker at most, margin over the runner-up) on tiled span embeddings. Earlier results used zero-padded embeddings | Calibrate thresholds on 20+ consented recordings (about 3,000 impostor windows for a 1% false-accept rate) |
| Pitch and disfluencies | Candidate fillers/repetitions only; attributed pitch, restarts and stutters not tested or implemented | Assess acoustic coverage and annotation agreement |
| Personalized fillers | Not tested or implemented | Validate per-person frequency across held-out sessions |
| BYOM | Promising: Qwen3-4B-Instruct-2507 with focused v2.1 passes scored F1 0.76 on 11 held-out synthetic meetings (recall 0.95, precision 0.64), against 0.24 for the earlier Qwen3-1.7B default. Measured on a host with identical weights and greedy decoding; iPhone latency and memory not measured | Device run with Metal and KV prefix reuse; human-labelled real meetings; check the injected-instruction false positive |
| Live capture/replay | Paced replay speakers now use streaming Nemotron 3 (arrival-order labels), replacing rolling VBx windows; not run yet. Simulator microphone unsupported on a VM host | Measure label switches, DER and lag on device; physical mic |
| Habitics and adaptive scheduling | Not tested or implemented | Validate a consented device-local haptic sink and compare scheduling |
| Physical-device offline execution | Not tested: no signed phone | Repeat in airplane mode and instrument traffic after setup |

No external ASR comparison, production-readiness claim, or wearable hardware result is supported. See [evaluation](EVALUATION.md) for measured values and methods.
