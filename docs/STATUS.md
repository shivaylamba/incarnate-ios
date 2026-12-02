# Status

## December 2026 update (changes on top of the Devin build)

Research notes and sources: [RESEARCH.md](RESEARCH.md). Host extraction measurements: [EVALUATION.md](EVALUATION.md#host-extraction-harness).

**Verified in this update.** These checks ran on Linux x86_64 with Swift 6.2.4:
- The portable `ConversationCore` builds, and its tests pass, including new suites for session-level wearer matching, solo spans, cross-kind reconciliation and the commitment-owner rule.
- Extraction quality was measured with `extract-eval` against llama.cpp b8500 (the same commit the app pins), using the app's own prompts, chunking and validator.

**Not verified.** The app target and the Apple-only code paths below have **not been compiled**, because there is no Xcode or iOS SDK here. Build on a Mac before relying on them.

| Area | Change | Why (evidence) |
| --- | --- | --- |
| FluidAudio | `915a392` (Jan 2026) → `v0.18.5`. `AsrManager` is now an actor with explicit `TdtDecoderState` | Upstream fixes match the measured failures: inverted AHC threshold, no constrained assignment, overlap trimmed, zero-vote spans, digital-silence FBank. See RESEARCH §1 |
| Offline diarization | Threshold in pyannote semantics, overlap kept, constrained assignment, step 0.1, no minimum segment, zero-vote re-embed, batch 8, a supplied count used as a min/max bound | FluidAudio overlap-scored AMI-IHM DER 20.3% → 18.3%. Batch 8 peaks at about 100 MB versus about 400 MB |
| Speaker embeddings | Zero-padded `SpeakerVector` → tiled `embedSpans`. Wearer templates versioned, so re-enrollment is required | FluidAudio #968: 1–4 s spans matched the right centroid 25–36% of the time zero-padded versus 81%+ tiled |
| Wearer | Closed-set decision per session (`WearerSession`), with a margin over the runner-up and window margins | Absolute cosine thresholds do not transfer within one room. Thresholds are uncalibrated hypotheses |
| Replay speakers | Rolling VBx windows plus a tracker → streaming Nemotron 3 (`fast32-split-w8a8`, pinned with checksums) | The arrival-order speaker cache keeps labels stable. The tracker had raised switches from 18/96 to 41/94 |
| Compute | Core ML on the Neural Engine on device (CPU in the Simulator). llama.cpp Metal on device | Both were CPU-only before, which wasted the iPhone's accelerators |
| Extraction | Default Qwen3-4B-Instruct-2507 with focused v2.1 passes, one context per chunk with KV prefix reuse, a bounded grammar `ws`, and commitment-owner and self-assigned-action rules. Qwen3-1.7B adds cross-kind reconciliation. A memory guard and the increased-memory entitlement are added | Held-out F1 0.24 → 0.76 (see EVALUATION). The unbounded grammar lost whole chunks to runaway whitespace |

**Still blocked:**
- Apple Foundation Models and SpeechTranscriber need a physical Apple Intelligence iPhone. In the Simulator, Foundation Models also need a native (non-VM) Mac with Apple Intelligence enabled; the test host was a VM.
- Physical microphone capture, energy, device memory and airplane-mode checks are not done.
- All diarization and wearer numbers below predate the FluidAudio upgrade, so re-run them.

## Previous status (Devin build)


- Environment inspected; simulator builds only, no signing identities.
- P0 transcript: TXT imported through Files on virtual iPhone 17 / iOS 26.5. Portable tests cover canonical round-trip, malformed timestamps, long-turn coverage, dedupe, and evidence rejects.
- Apple Foundation Models: directly executed generation on the Mac and both iPhone simulators. The macOS 26.6.2 `VirtualMac2,1` host reports `deviceNotEligible`. Both simulators report available but generation failed (ModelManagerServices 1026 on iOS 26.5 and 1019 on iOS 27.0 in direct probes). The guided meeting run also failed on iOS 26.5 (0/1 chunks completed). Native quality and timing are unavailable; physical iPhone not tested.
- Apple Speech: the app includes an explicit en-US AssetInventory setup and a SpeechAnalyzer/SpeechTranscriber batch provider. On iOS 26.5, the runtime reports unavailable/unsupported and the install request fails with `SFSpeechErrorDomain Code 1` (not subscribed to `transcription.en`). The alternating fixture returned no Apple ASR output; there was no automatic fallback. Parakeet remains the default; see [evaluation](EVALUATION.md).
- Qwen2.5-1.5B-Instruct Q4_K_M: real llama.cpp b8500 CPU inference from a verified Files-imported model, 1 completed chunk and 1 evidence-validated objective on the four-line synthetic meeting (2.27 s). Limited recall; not a quality claim.
- Extraction follow-up: optional Qwen2.5-3B-Instruct Q4_K_M with one constrained pass per finding kind recovered all four meeting findings (versus one of four), with one extra unsupported commitment and one missed deadline. The simulator run took 20.95 s; not a general quality or device-performance result. The 3B is under the non-commercial Qwen Research License.
- Qwen3-1.7B (Apache-2.0 upstream) is now the default; 1.5B and 3B remain selectable. Its commitment prompt copies the promising speaker ID and literal deadline into separate fields. The meeting simulator run showed `A` and `Friday` in the structured fields (22.09 s, one complete chunk). The earlier 6.43 s single-pass run omitted those fields; do not compare the earlier latency as if it measured the new prompt.
- The previous five-pass 1.5B experiment recovered 2/4 expected findings but produced three unsupported outputs in 16.82 s. Optional 1.5B retains its single pass.
- Longer TXT simulator check: with smaller-piece retries on generation limit, the then-default 1.5B processed the 116-line, 924-word fixture from 5/8 complete in 318.46 s to 8/8 complete in 193.62 s, with eight evidence rejects. This checks completion, not finding recall or physical-device performance.
- P0 audio: WAV import, real Parakeet ASR and Community-1/VBx diarization completed on the iOS 26.5 simulator; exported an audio session and benchmark CSV through Files. The alternating-speaker synthetic clip yielded 50/50 recognized words but diarization merged two reference voices into one anonymous label (53.25% DER); an inference success, not a quality pass.
- P0 metrics: tested interval math, overlap, attribution, timed pace/pauses, candidates, and unavailable values. Exported measured behavior and per-stage timing. See [evaluation](EVALUATION.md) for denominators and limits.
- Automatic diarization now tries isolated-turn count estimation when VBx returns only one speaker. On the two synthetic clips, macOS probes improved DER from 53.25% to 4.52% and 51.46% to 3.18%; the iOS 26.5 UI showed both voices on the original without a supplied count. None of five VoxConverse clips qualified for refinement (6.66–23.67% DER unchanged); overlap and real-audio separation remain weak.
- Five-clip stage probes found that oracle cluster assignment reduced DER on every recording; oracle segmentation and overlap retention alone did not reliably reduce DER. AHC 0.75 improved two development clips but neither held-out clip, and a CAM++/AHC host probe did not beat baseline on any clip. The automatic default remains 0.60; real-audio separation is not fixed. See [stage and calibration results](EVALUATION.md#stage-probes-and-threshold-calibration).
- P1 wearer: a conservative cutoff and full three-second evidence requirement reduce false accepts by abstaining more often. On four offline reference-separated VoxConverse evaluation clips, false accepts fell from 151/201 to 0/201, but only 50/112 target windows matched. These within-recording probes do not validate cross-session identity or interventions.
- P1 delivery: simulator displayed 6.17 and 7.22 semitones for the two separated assisted tracks on the original synthetic clip (11.6 semitones for the old merged track). The app detected a written partial-word restart and adjacent repetition on an imported TXT fixture. No human or clinical validation.
- Batch Parakeet delivery candidates use word spans and abstain without eligible timing. The simulator imported and exported a 44.1 kHz stereo AAC M4A; its 15 eligible word pairs yielded zero candidates. Positive timing cases are unit-tested, not validated on recorded disfluencies. The M4A run missed all annotated overlap.
- P1 personalization: three synthetic sessions (534 explicitly attributed words) unlocked contextual filler review on the simulator. No automatic identity or habit inference; no validation on human sessions.
- P1 microphone and paced replay: AVAudioEngine input is permission-gated and shares bounded Parakeet block processing with replay. The iOS 26.5 VM offered no supported mic input after granting permission. File-fed replay completed 25.481 s with seven gaps (2,900 ms) and latest block latency of 874 ms. Physical microphone capture, incremental identity, and interventions are not validated.
- P1 rolling replay diarization: tried a 20 s / 5 s candidate with minimum speech, centroid warm-up, and temporal continuity preference. Across five VoxConverse host clips, tracked DER improved on four but switches increased overall (18/96 to 41/94 eligible pairs). The app retains 10 s windows and 5 s hops; label stability remains unresolved. Simulator verified the candidate's 20 s window, not stable identity. See [evaluation](EVALUATION.md#paced-replay).
- P2 manual phone haptic demo: off by default, explicit opt-in, configurable cooldown (60 s default), and three slots per app session. Simulator verified the consent and cooldown flow, not physical feedback. Automatic audio-triggered interventions and adaptive scheduling remain deferred; neither microphone nor replay events trigger haptics.
- Physical-device and airplane-mode validation not run.
