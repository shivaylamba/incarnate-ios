# Research behind the December 2026 changes

This note records what was found, where it came from, and which code change it drove. "Measured" means measured in this repository. Numbers quoted from other projects are labelled with their source and were not reproduced here unless stated.

## 1. Diarization

### Root cause of the measured failures: an outdated FluidAudio pin

The app pinned FluidAudio `915a392` (3 January 2026). FluidAudio fixed several bugs between that commit and `v0.18.5` (28 November 2026), and they line up with the failures in `EVALUATION.md`:

| Observed here | Fix upstream | Source |
|---|---|---|
| Erratic AHC threshold sweeps ("the higher cutoff was not stricter", 0.45 → 77% DER) | The threshold was inverted: the old `t` cut the dendrogram at `sqrt(2 − 2t)`, so the default 0.60 behaved like a 0.894 cut. It is now applied directly (pyannote parity). | FluidAudio #802 (`df1417ce`) |
| Assignment was the most recoverable error (oracle clustering lowered DER on 5/5 clips) | Missing pyannote **constrained assignment**: two local speakers in one 10 s window could snap to the same centroid. Also, the speaker-count constraint was compared with the wrong count. | #802 |
| Two TTS voices collapsed to one label | Frames with no cluster votes were tie-broken to cluster 0, absorbing whole turns. Digital silence (TTS fixtures) pulled the FBank mean to the log floor and blurred voices. | #751 (`186a3ad2`), #981 (`3e5a323b`) |
| 0 ms of reference overlap recovered | The community preset trimmed the second speaker out of every overlap (`exclusiveSegments: true`). FluidAudio measured 6–8 points more missed speech and 4–5 points more DER as a result. | #1081 (`d28bde8d`) |
| Short-span embeddings unreliable | Zero-padding short spans into the 10 s window lost the voice. On AMI, 1–4 s spans reached the right centroid 25–36% of the time zero-padded versus 81%+ tiled. | #968 (`a5f70903`) |
| Non-deterministic supplied-count results | K-Means re-clustering with a random seed and a single init | #735 (`9c20d9bc`) |

**Consequence:** the threshold sweeps and calibration in `EVALUATION.md` were measured on a clustering port that has since been fixed. They should be re-run; old values do not carry over (convert with `sqrt(2 − 2·old)` if needed).

**Change:** pin `v0.18.5` (`84f3724`). `AudioPipeline.diarizerConfig` sets:
- threshold in the new semantics (default 0.60)
- overlap kept
- constrained assignment on
- step ratio 0.1 with no minimum segment duration (FluidAudio's overlap-scored AMI-IHM DER went from 20.3% to 18.3%)
- zero-vote re-embedding on
- segmentation batch 8 (about 100 MB peak versus about 400 MB at 32, same output; FluidAudio warns that 400 MB risks a jetsam kill on iPhone)
- chunk embeddings exposed

A supplied speaker count becomes a min/max bound. Setting `numSpeakers` always forces K-Means and disables constrained assignment.

Reference numbers (FluidAudio `Documentation/Benchmarks.md`, overlap-scored, no collar): pyannote community-1 publishes VoxConverse 11.2%, AMI-IHM 17.0% and DIHARD III 20.2%. FluidAudio's port gives 18.3% on AMI-IHM at step 0.1.

### Same bug inside the app: zero-padded span embeddings

`AudioPipeline.SpeakerVector` (isolated-turn refinement, wearer windows, enrollment) zero-padded each 1.5–10 s clip into the 160,000-sample model window. This is the bug from #968, so every app-side embedding had it. It is a plausible cause of the measured wearer score overlap (other speakers 0.654–0.896 versus target 0.894–0.924).

**Change:** use FluidAudio `OfflineDiarizerManager.embedSpans`, which repeats each span to fill the window and re-centres the filter bank on frames that are not silent. Enrollment now uses 3 s speech windows to match the test windows. Stored templates are versioned (`Wearer-v2`), and v1 templates are deleted with a notice to re-enroll.

### Streaming speakers for replay and live audio

Re-running an offline diarizer on rolling windows permutes labels on every run, and a centroid tracker cannot fully undo that. The app measured switches rising from 18/96 to 41/94. FluidAudio's own windowed manager reports 38–56% DER on AMI.

Streaming Sortformer with an arrival-order speaker cache keeps a slot's identity for the whole stream (Streaming Sortformer, arXiv 2507.18446). Nemotron 3 Diarization extends this to 8 speakers at 10 ms resolution (arXiv 2611.12246; FluidAudio #883). FluidAudio's port is frame-exact between streaming and offline paths. It reports AMI DER 9.36–9.53 for its `fast*` presets on NVIDIA's forced-alignment protocol, which is not comparable with the `only_words` figures above.

**Change:** paced replay now uses `Nemotron3Diarizer`, preset `fast32-split-w8a8` (about 2.9 s lookahead, about 99 MB, OpenMDW 1.1). It is pinned at `FluidInference/nemotron-3-diarization-coreml@25a90f9`, with SHA-256s from the Hugging Face LFS metadata.

**Caveats:**
- The paper lists VoxConverse among its training data, so do not judge it on VoxConverse clips.
- No A-series iPhone benchmark exists yet.
- A final offline pass that remaps live labels to an offline result is not implemented.

If an embedding-based streaming tracker is ever needed again, the reference recipe is diart (Coria et al., arXiv 2109.06483): 5 s buffer, 0.5 s step, Hungarian matching of local to global speakers, and tuned `tau_active` / `rho_update` / `delta_new` values.

### Synthetic fixtures

TTS voices look alike to speaker embedders: vocoder fingerprints, and sampled TTS voices average about 0.5 cosine to each other (Synth2Aug, arXiv 2011.11818). Digital silence also corrupts features (#981).

**Recommendation:** build test clips from real single-speaker corpora (LibriSpeech, VCTK) with realistic pauses, 10–20% overlap and backchannels (Landini et al., arXiv 2204.00890). Add a noise floor around −60 dBFS. Keep TTS as a separate stress slice.

## 2. Wearer identification

Fixed absolute thresholds fail within one room: everyone shares the microphone and the acoustics, so other speakers' cosines rise. The standard practice, from NIST SRE summed-channel conditions, is to diarize first, score each cluster, and decide per cluster.

**Change:** `ConversationCore.WearerSession`, with tests.
1. Each diarized speaker gets a centroid from its solo (non-overlap) speech.
2. At most one speaker is the wearer. The best centroid must clear a floor, lead the runner-up by a margin, and have at least 8 s of clean speech. Otherwise the session abstains.
3. Windows count as the wearer's only inside that speaker, and must beat every other speaker's centroid by a margin.

**Not done, and why:**
- **AS-norm.** WeSpeaker ResNet34 Vox1-O EER 0.867% → 0.787%, 1.959% → 1.726% on Vox1-H (WeSpeaker VoxCeleb v2 recipe). It needs a bundled cohort. VoxCeleb's terms are "research purposes"; Common Voice (CC0) would be the safer source. Not bundled.
- **Global-mean centering.** Part of the WeSpeaker scoring recipe. `WearerSession.centered` is ready but needs a mean vector estimated on public speech.
- **Personal VAD / TS-VAD** (arXiv 1908.04284, 2204.03793, 2005.07272): need training. Out of scope.

**Calibration:** the floors and margins are hypotheses. Doddington's rule of 30 means estimating a 1% false-accept rate needs about 3,000 impostor windows from 20 or more recordings. The previous 0/201 bounds the false-accept rate at about 1.5% (95% confidence) on one clip family only.

## 3. On-device extraction (GGUF)

**Measured here:** see the table in `EVALUATION.md` under "Host extraction harness". These are quality numbers for identical weights with greedy decoding, so they do not depend on the device. The timings are Linux CPU only.

**Research points used:**
- Per-type decomposition helps small models extract (ChatIE, arXiv 2302.10205). The app's focused per-kind passes follow it.
- Constrained decoding helps structured extraction (JSONSchemaBench, arXiv 2501.10868). It mainly hurts reasoning-heavy tasks ("Let Me Speak Freely?", arXiv 2408.02442).
- Qwen3 structured output should run without thinking. Qwen3-4B-Instruct-2507 is a non-thinking model (Apache-2.0).
- Use greedy decoding with no repetition penalties, because penalties work against verbatim quoting.

**Model candidates (licences checked on the model cards via search snippets; verify before shipping):**
- Qwen3-4B-Instruct-2507: Apache-2.0, Q4_K_M 2.50 GB.
- Qwen3-1.7B: Apache-2.0.
- LFM2-1.2B-Extract: LFM Open License with a US$10M revenue cap, now deprecated by Liquid.
- Gemma 4: Apache-2.0, but about 5 GB for E4B.
- Qwen2.5-3B: Qwen Research License (non-commercial).

**Device notes:**
- The llama.cpp build had Metal disabled, so iPhones ran on the CPU. Metal is now on for device builds.
- Multi-pass extraction re-prefills the transcript for every pass. Reusing the transcript KV cache across passes (`llama_memory_seq_rm` back to the shared prefix) is the main remaining latency lever.
- iPhone per-app memory is limited to about 6 GB even with `increased-memory-limit`. A 4B Q4 model plus a 4k KV cache needs about 3.2–3.5 GB.

## 4. Apple Foundation Models and Speech

- **Foundation Models in the iOS Simulator** uses the host Mac's model. It needs a native (non-VM) Apple-silicon Mac on a matching macOS with Apple Intelligence enabled and downloaded. Apple DTS says Apple Intelligence is not available in macOS VMs (Apple Developer Forums threads 787199 and 790860). The measured host was `VirtualMac2,1`.
- UAF 5000 means no FM assets on the host. ModelManagerError 1026 is tied to mismatched Xcode, SDK and OS versions (threads 842733 and 840291). An iOS 27 simulator also needs a macOS 27 host.
- **SpeechTranscriber** is unavailable in the Simulator (`isAvailable == false`; threads 802969 and 806765). "Not subscribed to transcription.en" follows from the `.unsupported` status. `reserve(locale:)` returning `false` means "already reserved", not a failure.
- **Fallback:** use `DictationTranscriber` on devices without SpeechTranscriber.
- **Conclusion:** both need a physical Apple Intelligence iPhone (15 Pro or later) for validation. That is the single largest remaining blocker.

## 5. Fillers

- Parakeet appears to be trained on normalised text and drops hesitations, so filler counts remain lower bounds.
- CrisperWhisper (arXiv 2408.16589) is verbatim but its weights are non-commercial.
- Whisper with a filler-style prompt (WhisperKit, MIT) is permissive but unreliable.
- The "uhm" Core ML frame detector is source-available with commercial terms. PodcastFillers is non-commercial.
- Not implemented. The suggested experiment is a filler pass over pauses, merged with Parakeet by timestamp, scored against verbatim annotations of consented speech.
