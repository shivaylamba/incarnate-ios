# Evaluation

Tested virtual iPhone 17 (`iPhone18,3`), iOS 26.5 (23F73), debug app build 1, Apple Silicon macOS host. CPU inference; no external inference fallback. Results below are single measured runs, not medians or physical-iPhone claims.

## Transcript

Files import of the synthetic four-turn `Fixtures/Meeting.txt` on Qwen2.5-1.5B-Instruct Q4_K_M / llama.cpp b8500. One completed chunk, one accepted objective, no rejected findings, and one exact evidence ID/quote validated; extraction took 2.268 s. Expected commitment, decision and question were not returned. No aggregate or per-kind score was measured on the 13 synthetic gold cases in `Fixtures/TranscriptGold.json`. Exact evidence validity is not an entailment measure.

Apple Foundation Models calls executed, but no native generation succeeded. An earlier iOS 26.5 run showed Model Catalog / UnifiedAssetFramework Code 5000. The follow-up separates framework availability from the result of a direct, plain-text generation call:

| Runtime | Availability | Actual generation result |
| --- | --- | --- |
| macOS 26.6.2 (25G83), `VirtualMac2,1` | `unavailable(.deviceNotEligible)` | `assetsUnavailable`: “This device does not support Apple Intelligence.” |
| iPhone 17 simulator, iOS 26.5 | `available` | `GenerationError -1`, underlying `ModelManagerServices.ModelManagerError 1026` |
| iPhone 17 simulator, iOS 27.0, Xcode 27 RC (27A266a) | `available` | `LanguageModelError -1`, underlying `ModelManagerServices.ModelManagerError 1019` |

On the host, System Settings exposed Siri but no Apple Intelligence pane or download control; Siri was off and its disabled language field showed English (United States). Foundation reported host locale `en_001` and preferred language `en-001`. The direct device-eligibility result is the host blocker, not evidence that changing locale or enabling Siri would enable the model. The underlying simulator errors above do not establish exactly why the simulator's readiness disagrees with generation.

In the iOS 26.5 app, selecting Apple and analyzing the same meeting produced **0 complete, 1 failed** chunk. Native reasoning recall and timing are unavailable, not zero. The successful GGUF comparison below is not an Apple-vs-GGUF quality result. Evidence: `apple-host-siri-settings.png`, `apple-fm-fixture-blocker.png`, and `apple-fm-{host,ios26,ios27}.log` under `.local/evidence/`.

### Meeting recall follow-up

On the same simulator and four-turn fixture, the optional pinned Qwen2.5-3B-Instruct Q4_K_M (`7dabda4`) with five focused grammar-constrained passes per chunk took **20.954 s** for one successful chunk, excluding model load. All four expected findings matched by kind and original evidence ID, with descriptions checked against the source: objective (s001), decision (s002), commitment (s003), and open question (s004).

| Configuration | Matched | Outputs | Finding recall | Finding precision |
| --- | ---: | ---: | ---: | ---: |
| 1.5B, original single pass | 1 | 1 | 1/4 | 1/1 |
| 1.5B, focused passes (not adopted) | 2 | 5 | 2/4 | 2/5 |
| 3B, focused passes | 4 | 5 | 4/4 | 4/5 |

The extra 3B commitment misclassified the pilot objective despite an exact source quote. The real commitment had the correct owner A but omitted Friday. Exact evidence validation rejected none of the five 3B outputs; it does not check meaning. Intermediate prompt-only 1.5B trials did not improve the meeting result enough to replace the original path. These measurements do not isolate model size from prompt design, and one synthetic case does not establish recall on the other fixtures. The 3B artifact is optional and for non-commercial evaluation under its research license.

Applying the same five focused passes to the default 1.5B completed one chunk in 16.821 s and correctly recovered the decision and open question. It did not recover the original objective with supporting evidence or the real commitment: the objective cited the report promise and inherited its deadline, and the pilot goal was wrongly emitted as both a commitment and an action item. All five candidates passed literal quote validation. With three unsupported outputs and roughly 7.4× baseline latency on this case, the focused 1.5B path was not adopted. Evidence: `recall-15-focused-session.json`, `recall-15-focused-first.png`, and `recall-15-focused-findings.png`.

### Qwen3 candidate comparison (before promotion)

On iPhone 17 simulator / iOS 26.5, the pinned Bartowski Qwen3-1.7B Q4_K_M candidate (Apache-2.0 upstream weights) and the default 1.5B used single-pass constrained JSON on three cases from `Fixtures/TranscriptGold.json`. Each run finished one chunk. Time excludes loading. Counts require matching kind and semantic content; missing metadata is flagged separately. The answered-question gold case expects nothing returned.

| Fixture | Default 1.5B | Optional Qwen3 1.7B |
| --- | --- | --- |
| Meeting (4 expected) | 1 matched / 1 accepted, 0 rejected, 2.27 s | 4 matched / 4 accepted, 0 rejected, 6.43 s; commitment omits structured owner and deadline |
| Conditional (1 expected) | 0 matched / 1 accepted, 0 rejected, 2.46 s; treated the conditional promise as open and omitted its condition | 0 matched / 0 accepted, 1 rejected, 2.23 s |
| Answered question (0 expected) | 0 matched / 1 accepted, 0 rejected, 2.62 s; returned the answer as resolved | 0 matched / 0 accepted, 1 rejected, 2.42 s |

Across these three cases, finding recall and precision were 1/5 and 1/3 for the previous default, and 4/5 and 4/4 for Qwen3. Precision here is only over accepted outputs; it does not count evidence rejections, and the 1.5B's resolved answer is counted as extra relative to the empty gold. The optional 3B comparison above is meeting-only and used focused passes. This small set does not validate general extraction quality. Meeting evidence: `qwen3-meeting.json` and `qwen3-meeting-model.png` (a separate simulator run, 7.25 s).

Qwen3 is now the default for new preferences. It retains the baseline output for non-commitment findings and uses a second grammar-constrained pass with an owner/deadline example for commitments. The same meeting on iOS 26.5 completed one chunk at 22.09 s and showed the commitment with structured owner A and deadline Friday. Evidence: `qwen3-default-commitment.png`. The three-case comparison above predates the second pass.

### Longer transcript workflow

Four concatenations of the `source` fields in `Fixtures/TranscriptGold.json` (116 lines, 924 whitespace-delimited words, 4,708 bytes) were imported as one TXT through Files. Default single-pass 1.5B extraction processed eight chunks on iOS 26.5. Five succeeded; chunks 1, 5, and 6 failed after retries with “GGUF did not produce a complete extraction within the output limit.” The app reported 318.46 s, including retries and excluding model load. This verifies multi-chunk import and visible partial failures, not finding recall on long meetings. Evidence: `long-transcript-progress.png` and `long-transcript-result.png`.

With output-limit recovery, the same fixture and default model completed **8/8** initial chunks with **zero failed**, eight rejected candidates, and **193.62 s** of model time including retries and excluding loading. On the 768-token limit, the app discards the incomplete response and bisects the input, keeping source IDs and offsets. Recovery is bounded to three splits along a branch; an unrecovered leaf reports its nested chunk path, and the initial chunk counts as failed even if another branch completes. Splitting can remove context across the boundary and this run did not measure recall. Simulator evidence: `long-transcript-recovered.png`.

## Batch audio

### Apple Speech comparison

On iOS 26.5, the app requested en-US assets via `AssetInventory`. The runtime reported `SpeechTranscriber.isAvailable = false` and `unsupported`. The request failed with `SFSpeechErrorDomain Code 1: Cannot check the download status, ai.incarnate.edge is not subscribed to transcription.en`. A separate macOS Swift process also returned unavailable/unsupported and the equivalent error for `swift-frontend`; an explicit locale reservation returned `false`. The API has an automatic locale reservation step in `assetInstallationRequest`; these results do not show that an app-specific entitlement is missing. A standalone iOS 27.0 Swift probe also reported unavailable/unsupported, with `SFSpeechErrorDomain Code 4: Some modules are configured with an unsupported configuration.`

| Same input: `alternating.wav` | ASR setup | ASR inference | WER |
| --- | ---: | ---: | ---: |
| Parakeet TDT v3, prior measured run | 4.934 s | 2.959 s | 0 errors / 50 words |
| Apple SpeechTranscriber en-US | Not measured | Not run: unsupported runtime assets | Unavailable |

The Apple-provider fixture export had no raw ASR result or ASR timing; independent diarization still ran. No other ASR provider was substituted. Evidence: `apple-speech-asset-blocker.png`, `apple-speech-fixture-blocker.png`, and `apple-speech-alternating{,-score}.json`.

### Parakeet baseline

`alternating.wav`: 25.480 s, mono 16 kHz, two alternating macOS TTS voices; gold intervals use scheduled clip activity, not human annotation. FluidAudio `915a392`, Parakeet TDT v3 `7dd20fe`, Community-1 VBx `7eab74f`.

| Stage | Elapsed (s) |
| --- | ---: |
| Decode | 0.042 |
| ASR model load | 4.934 |
| ASR inference | 2.959 |
| Diarizer model load | 0.270 |
| Diarization inference | 2.311 |
| Alignment and metrics | 0.010 |
| End-to-end | 10.540 |

ASR inference RTF 0.116; end-to-end RTF 0.414. Installed model files: 504,729,889 bytes. Process-lifetime peak RSS via `getrusage`: 2,007,646,208 bytes (not incremental model footprint).

- Filler-preserving and filler-stripped WER: 0/50 (case and punctuation ignored).
- DER: 53.25%, with 107 ms missed, 551 ms false alarm and 7,098 ms speaker confusion over 14,565 reference speaker-ms. Six intervals were returned but all had the same anonymous speaker label. The scorer uses global one-to-one label matching, no boundary collar, and includes overlap; overlap precision/recall are undefined for this non-overlapping clip.
- The audio JSON contains 50 timestamped words, raw ASR, anonymous intervals, ten metric entries and one eligible rolling pace window. Metrics depending on accurate attribution are not validated by this run.
- Warm repeats, human-labeled audio, behavior-event accuracy, energy and network instrumentation were not measured.

```sh
swift run edge-score .local/AudioFixtures/alternating.gold.json .local/evidence/audio-alternating.json
```

The ignored `.local/evidence/` directory on the development machine contains simulator screenshots, original JSON/CSV exports and the score JSON from the synthetic fixture. Reproduce by exporting to On My iPhone and copying the exports from the simulator's Documents directory (`xcrun simctl get_app_container <UDID> ai.incarnate.edge data`).

### Diarization follow-up

On the same simulator, a rough pitch check on the scheduled speech spans estimated medians of about 174 Hz (Samantha), 110 Hz (Fred) and 111 Hz (Daniel). The contrast fixture replaces Fred with Daniel without changing the text or turn schedule. Different pitch medians do not prove speaker separability in the model’s embedding space.

| Fixture (voices) | AHC distance cutoff | Speaker count | Output labels | DER | Miss / false alarm / confusion (ms) |
| --- | ---: | --- | ---: | ---: | --- |
| Alternating (Samantha / Fred) | 0.60 | Automatic | 1 | 53.25% | 107 / 551 / 7,098 |
| Alternating (Samantha / Fred) | 0.85 | Automatic | 1 | 53.25% | 107 / 551 / 7,098 |
| Contrast (Samantha / Daniel) | 0.60 | Automatic | 1 | 51.46% | 0 / 436 / 6,626 |
| Alternating (Samantha / Fred) | 0.60 | Supplied: 2 | 2 | 48.44% | 17 / 562 / 6,477 |

The picker controls a Euclidean distance cutoff on normalized AHC embeddings, not a final VBx similarity threshold. The previous higher cutoff was not stricter. With the known count supplied, the baseline second label covered only the final 1,001 ms. The contrast fixture uses 13,724 reference speaker-ms versus 14,565 on the original; its lower automatic DER is not a tuning improvement. Baseline reports and scorer output are under `.local/evidence/diar-{contrast-060,original-085,original-supplied-2}*.json`.

#### Why the synthetic tracks merge

On the pinned CPU Core ML models, embeddings extracted independently from the scheduled turns show that the voices are distinguishable in this fixture: Samantha–Fred cross-voice cosine mean 0.729 (range 0.671–0.769), Samantha–Daniel 0.834 (0.795–0.859), Fred–Daniel 0.838 (0.781–0.878). Same-voice cosine was at least 0.901 within each fixture. The default pipeline assigned only one reconstructed label, but its first segmentation window actually contained two active local speaker tracks: 154 and 197 frames for the original. It was not a single-track segmentation for that window.

On the original, the offline extractor took the fallback soft masks for 39/39 embeddings (36/39 on contrast). In the pinned extractor, activity above 0.001 on multiple tracks is excluded from the clean mask, and a clean-mask duration below one second causes fallback. Many exported spans therefore cover almost the entire multi-turn ten-second window. AHC initialized three clusters on the original, and 30/39 embeddings were assigned to one of the three centroids before reconstruction; all reconstructed speech had one final label. This localizes the loss downstream of initial voice evidence, but does not isolate the individual effects of mask contamination, VBx and reconstruction. Full-window vectors, isolated-turn vectors and logs are in `.local/evidence/diar-*base*`, `diar-*turn-vectors*`, and `.local/diar-*-base.log`.

#### Assisted isolated-turn clustering

When a count of 2–6 is supplied, try repeatable clusters on isolated 1.5–10 s detected speech islands from automatic VBx, using the pinned embedding model. Accept only if every island has an embedding, no output overlap is detected, each of the exact number of groups has at least two islands, and the weakest within-group cosine exceeds the strongest cross-group cosine by at least 0.05. Groups need not have equal airtime. If the evidence is insufficient, re-run the original supplied-count VBx path. If refinement succeeds, the audio report labels the method and feeds the same intervals to word alignment, pitch, behavior and wearer matching.

On the iOS 26.5 simulator, supplying two speakers recovered both voices across all six turns. The original fell from 48.44% supplied-count VBx DER to **4.52%** (107 ms missed, 551 ms false alarm, zero confusion; 2.881 s diarization). Contrast reached **3.18%** (436 ms false alarm, zero miss/confusion; 2.432 s diarization), versus 51.46% automatic and 50.87% with the original supplied-count VBx in the macOS probe. The original's anonymous tracks yielded 175.91/143.90 WPM at 80% word attribution coverage and pitch spreads of 6.17/7.22 semitones at 85%/76% confident-frame coverage. These are synthetic, assisted results. Evidence: `diar-final-alternating*.json`, `diar-assisted-isolated-turns.png`, `diar-assisted-contrast.png`, and `diar-assisted-per-speaker-pitch.png`.

#### Real-audio calibration check

Two [VoxConverse](https://github.com/joonson/voxconverse) clips (`bwzyf`, `eziem`) were obtained via the [VoxConverse subset mirror](https://huggingface.co/datasets/aminulpalash506/voxconverse-30-subset) and matched by interval times to the official dev RTTMs. The dataset is distributed for research under CC BY 4.0; original video owners retain copyright. Audio is not committed. DER uses the repository scorer without a forgiveness collar; no reference transcript was used. Results below are serialized macOS CPU probes with the same pinned Core ML models, not iPhone benchmarks.

| Fixture | Automatic 0.60 | Automatic 0.30/0.45, 0.2 hop ratio | Automatic 0.60, 0.4 hop ratio | With supplied count |
| --- | ---: | ---: | ---: | ---: |
| `bwzyf` · 80.17 s, four speakers | 23.67% | 23.67% | 23.92% | 25.82% · 4, isolated-turn refinement declined |
| `eziem` · 178.46 s, eight speakers | 14.67% | 77.49% | 13.96% | Outside the app’s supported count range |

The automatic `eziem` run missed all 12,320 ms of reference overlap. On these real clips, different-speaker and same-speaker isolated embedding cosine ranges overlapped; the synthetic margins do not generalize. The wider hop made a small gain on one clip and a small loss on the other, and a tighter AHC cutoff severely regressed `eziem`. Lowering the embedding clean-mask minimum from 1.0 s to 0.35 s improved contrast to 44.99% but left original and `bwzyf` unchanged and regressed `eziem` to 77.58%. There is no evidence to change the default or ship a real-audio threshold; more independent recordings and overlap coverage are required. No alternate model was validated.

#### Automatic count estimation

If automatic VBx collapses to one track, search the complete-linkage hierarchy for the highest-margin 2–6 speaker partition under the same repeatability and isolation requirements. If no partition qualifies, keep the VBx result. This does not alter the speech boundaries or invent overlap. In serialized macOS CPU probes, original/contrast synthetic DER changed from 53.25%/51.46% to 4.52%/3.18%, with zero confusion. The original iOS 26.5 UI showed six intervals across two anonymous tracks with no supplied count (`automatic-isolated-turns.png`).

Additional research-only VoxConverse clips from the same mirror were matched to official dev RTTMs by their exact interval time pairs. None of the five recordings triggered refinement, so all baseline scores are unchanged. This error decomposition scores final intervals; it does not isolate raw segmentation errors from reconstruction.

| Clip | DER, before → after | Missed / false alarm / confusion (ms) | Recovered overlap |
| --- | ---: | ---: | ---: |
| bwzyf | 23.67% → 23.67% | 0 / 1,555 / 14,600 | No reference overlap |
| eziem | 14.67% → 14.67% | 15,237 / 745 / 8,908 | 0 / 12,320 ms |
| zidwg | 8.23% → 8.23% | 1,370 / 1,624 / 10,800 | No reference overlap |
| jtagk | 14.02% → 14.02% | 1,681 / 16,178 / 17,293 | No reference overlap |
| dbugl | 6.66% → 6.66% | 27,863 / 4,498 / 21,341 | 0 / 19,080 ms |

An iOS 26.5 app run on `bwzyf` with four supplied speakers declined isolated-turn refinement and scored **7.47% DER** through the existing VBx path (`diar-final-vox-bwzyf*.json`). This differs from the same setting in the host probe and is not an improvement attributable to isolated-turn clustering. Two tracks had enough confident frames for pitch (10.18/12.00 semitones); the other two correctly reported unavailable (`diar-vox-bwzyf-pitch.png`). The track metrics are not ground-truth speaker metrics.

#### Stage probes and threshold calibration

Five macOS CPU probes used the same VoxConverse audio and zero-collar DER. Oracle segmentation substitutes reference activity on the model's frame grid, then re-extracts embeddings and runs ordinary clustering/reconstruction. Oracle clustering keeps the system masks and available embeddings, replacing only their cluster assignments with the reference speaker having the most weighted activity; it cannot split a mixed local track. Raw reconstruction uses the system assignments before merging/sanitizing; overlap-preserving reconstruction omits overlap exclusion. These counterfactuals interact and their DER differences are not additive.

| Clip | System | Oracle segmentation | Oracle clustering | Raw reconstruction | Preserve overlap |
| --- | ---: | ---: | ---: | ---: | ---: |
| bwzyf | 23.67% | 21.46% | 8.47% | 23.67% | 23.67% |
| eziem | 14.67% | 75.69% | 12.73% | 11.44% | 13.11% |
| zidwg | 8.23% | 44.07% | 4.75% | 8.30% | 8.23% |
| dbugl | 6.66% | 9.09% | 5.61% | 6.70% | 6.88% |
| jtagk | 14.02% | 17.69% | 9.82% | 14.03% | 14.02% |

Assignment was the most consistent source of recoverable error in these probes: oracle assignments lowered DER on all five clips. The oracle-mask regressions show that better activity masks alone do not guarantee better learned assignments; applying both oracles brought `eziem` and `zidwg` to 11.81% and 3.93%. Preserving overlaps recovered 6,129 ms on `eziem` and 3,670 ms on `dbugl` rather than zero in the final system output, but did not consistently reduce overall DER. The scorer measures overlap time, not the accuracy of the two simultaneous labels.

For a small retrospective development/held-out split within the official VoxConverse dev data, rank the AHC initialization thresholds by mean DER on `bwzyf`, `eziem`, and `zidwg`, leaving VBx and other settings fixed. The 0.45, 0.55, 0.60, 0.65, and 0.75 settings averaged 49.91%, 49.88%, 15.52%, 15.44%, and 12.97% respectively. The selected 0.75 improved two dev clips but neither held-out clip (`dbugl`, `jtagk`). This is not a blind benchmark: the 0.60 scores were already known.

| Split | Clip | 0.60 → 0.75 DER | CAM++ + AHC at 0.60 |
| --- | --- | ---: | ---: |
| Development | bwzyf | 23.67% → 16.25% | 23.67% |
| Development | eziem | 14.67% → 14.67% | 77.49% |
| Development | zidwg | 8.23% → 7.99% | 45.01% |
| Held out from tuning | dbugl | 6.66% → 6.66% | 72.50% |
| Held out from tuning | jtagk | 14.02% → 14.02% | 23.34% |

The alternate host probe used 3D-Speaker CAM++ via sherpa-onnx 1.12.40 (`3dspeaker_speech_campplus_sv_zh-cn_16k-common.onnx`, SHA-256 `e6af4d4c444f3dab01d991bb9b7d5af98eb979e329f6c8880a19d5553561ed25`), not Community-1's WeSpeaker ResNet34. It extracted vectors from the system mask bounding spans, padded spans shorter than 200 ms, and used AHC without the incompatible WeSpeaker PLDA/VBx backend. The resulting scores test an alternate embedding/clustering path; they do not isolate architecture from masking and backend changes. Neither experiment justified a new automatic default. The app retains 0.60 and the existing selectable 0.75 option. Local evidence: `stage-*-{system,oracle}.log`, `calibrate-*.json`, and `campplus-*.json` under `.local/evidence/`; host instrumentation is not part of the shipped app.

### Wearer enrollment and matching

Enrolled on 17.947 s of Samantha TTS and tested different text on the same simulator. The pinned Community-1 FBank/embedding models ran locally; the template averages normalized embeddings from non-overlapping enrollment windows. Cosine similarity ≥0.70 was treated as a match, <0.65 as unknown, and intermediate/insufficient/overlap evidence as abstention. These were fixed engineering hypotheses before the runs, not calibrated thresholds. Window reference labels were assigned using the scheduled activity, not the diarizer's anonymous labels.

| Fixture | Reference wearer windows | Reference other windows | False accepts | False rejects (unknown only) | Abstentions |
| --- | ---: | ---: | ---: | ---: | ---: |
| Alternating (Samantha / Fred) | 3 | 3 | 0/3 | 0/3 | 2/6 |
| Wearer absent (Fred / Daniel) | 0 | 3 | 1/3 | N/A | 2/3 |

Across these fixtures, false acceptance was 1/6 (16.7%), false rejection was 0/3, and abstention was 4/9 (44.4%). No wearer window abstained. The Daniel false accept is a material failure; these small TTS samples do not establish performance on people, same-room impostors, or missed diarization overlap. Evidence: `wearer-enrolled.png`, `wearer-matches.png`, `wearer-deleted.png`, `wearer-present.json`, and `wearer-absent-result.json`.

**Real-speech check, offline:** Using the existing Core ML vector recipe, an anonymous target on each of the two VoxConverse clips was enrolled from a reference-isolated stretch (16 s versus 24 s, in four-second windows). Non-overlapping three-second test windows were disjoint from enrollment, with 150 ms RTTM boundary protection. These are idealized, reference-separated within-recording comparisons, not app-driven enrollment, cross-session validation, or identity verification. At the current 0.70 threshold, both enrollment lengths accepted 6/6 target windows and falsely accepted 1/3 other windows on `bwzyf`. At 24 s, a threshold of 0.75 calibrated on `bwzyf` removed its one false accept and reduced target matches to 5/6, with one abstention. On the separate `eziem` clip, both thresholds and enrollment lengths accepted 4/4 target windows but also **18/22 other-speaker windows**. With the 24 s template, target cosine range was 0.894–0.924, versus 0.654–0.896 for others: there is no clean separating threshold even in that idealized test. Longer enrollment and threshold tuning are not validated fixes; do not use wearer matches for interventions. No thresholds changed. Evidence: `wearer-held-out-{summary,scores}.json`.

**Conservative follow-up:** With the same model and normalized multi-segment enrollment centroid, use a 0.90 acceptance floor (the smallest hundredth above the largest known impostor score on `eziem`), return unknown below 0.75, and abstain in between or without a full three-second, exclusively attributed window. Calibration clip `eziem` changed from 18/22 false accepts to 0/22 and from 4/4 target matches to 3/4, with one target abstention. The other four clips, with six clean four-second enrollment pieces per target and non-overlapping reference-isolated test audio, yielded:

| Clip | Other false accepts, before → after | Target matches, before → after | Target unknown / abstain after | Other abstain after |
| --- | ---: | ---: | ---: | ---: |
| bwzyf | 1/3 → 0/3 | 6/6 → 2/6 | 1 / 3 | 0 |
| zidwg | 14/20 → 0/20 | 17/17 → 14/17 | 0 / 3 | 11 |
| jtagk | 0/13 → 0/13 | 41/42 → 17/42 | 1 / 24 | 0 |
| dbugl | 136/165 → 0/165 | 47/47 → 15/47 | 0 / 32 | 85 |

The four evaluation clips total 0/201 false accepts, 2/112 target windows labeled unknown, and 60/112 target abstentions (50/112 matched). Overall abstention was 156/313 windows. In the simulator, after enrollment the synthetic wearer-absent file showed three abstentions and no matches; all three detected turns were too short to score (`wearer-conservative-abstention.png`). This is not authentication, a population FAR estimate, or a fix for diarization leakage or cross-session enrollment.

### Pitch and disfluency candidates

The original alternating fixture displayed 11.6 semitones of p10–p90 pitch spread for the merged S1 track on the simulator; this is not a per-person result. Normalized autocorrelation uses 40 ms frames at a 20 ms hop, 60–500 Hz search, 0.75 minimum correlation, and requires at least 25 confident frames covering 30% of eligible frames. Detected overlap is excluded; missed diarization overlap and speaker confusion can still contaminate results. Untimed text and low-coverage audio do not yield a pitch estimate.

Files import of `I I can re- review this well-known case.` displayed one adjacent repetition and one explicit restart with source evidence. Candidates are transcript observations, not clinical detection; ASR can omit these cues. Simulator screenshots: `pitch-audio.png`, `restart-candidates.png`.

Batch Parakeet candidates now require two valid, nonoverlapping word timings in one segment, at most 500 ms apart. The reported span covers the two recognized words. Missing timestamps, long gaps, and overlapping word times cannot create a candidate. A restart still requires a dashed partial word in the ASR output; this does not detect untranscribed sounds. The stereo AAC M4A backchannel fixture (44.1 kHz, 7.030 s) decoded and ran locally on iOS 26.5 with no stage errors: Parakeet took 4.016 s, Community-1 took 1.971 s, and 15 eligible pairs produced zero repetitions or explicit restarts. This is a simulator import and negative-path check, not a recall result. Against the backchannel reference, WER was 10% (two omitted words out of 20) and DER was 48.04%, with none of 554 ms of reference overlap detected. Evidence: `m4a-import.png`, `m4a-delivery-candidates.png`, `m4a-timed-candidates.json`, and `m4a-timed-candidates-score.json`.

### Personalized fillers

The simulator showed “Insufficient history” at two synthetic sessions and 349 explicitly attributed words, and unlocked review at three sessions and 534 words. The manually mapped speaker was A in each file; the other speaker’s words were excluded. “You know” appeared in three sessions, at 0.75 per 100 words overall (latest 1.08, prior 0.57). Context examples were displayed and the phrase was manually confirmed. Recurring words and two- or three-word phrases need at least three occurrences across two sessions; they remain unreviewed until confirmed or dismissed. Topic phrases can meet those counts and are not automatically marked as fillers. These are synthetic workflow checks, not personalization quality results. Screenshots: `fillers-insufficient.png`, `fillers-reviewed.png`.

### Paced replay

Files import and Start delivered the alternating fixture in 100 ms frames against a monotonic clock. Parakeet transcribed blocks of up to 3 s without future audio; this does not maintain cross-block recognition context or run incremental diarization. A frame over 600 ms late or an undersized contiguous block is recorded as a gap. In one simulator run, the source position reached 25.481 s with seven gaps totaling 3,200 ms and 1,060 ms latest nonempty block latency (block-end availability to result, not word-level latency). No microphone, wearable, haptics or live identity was exercised; interventions are disabled. Screenshots: `replay-running.png`, `replay-finished.png`.

AVAudioEngine microphone capture now requests permission explicitly and feeds a bounded in-memory buffer to the same Parakeet block consumer as file replay. On iOS 26.5 the permission prompt appeared; after allowing access the app reported “No supported microphone input is available.” The file-fed check of the shared consumer completed the 25.481 s alternating clip, with seven gaps totaling 2,900 ms and 874 ms latest block latency. The file path does not verify AVAudioEngine PCM capture or conversion on physical hardware. Evidence: `microphone-permission.png`, `microphone-no-input.png`, and `microphone-file-fed-replay.png`.

Rolling speaker inference uses local Community-1 in parallel with ASR. It sees only audio up to the window end, can skip stale hops, and does not inherit ASR drops. Each replay keeps up to 12 centroids in memory. Matching favors shared speech in the overlapping portion of adjacent windows, then clear cosine matches to existing centroids; a one-to-one assignment prevents duplicate IDs within a window. Unmatched labels receive new IDs. This does not split a merged speaker track or establish wearer identity.

A macOS CPU probe ran the same 10 s trailing windows and 5 s hops without pacing or concurrent ASR. For each window, only predictions after the previous window end were appended, with no retroactive remapping. Both rolling variants used identical diarizer outputs. “Batch” is one full-file Community-1 pass, without isolated-turn refinement. DER uses one global assignment with no collar; switches count changes in the unique predicted label covering at least half of a reference speaker interval across successive eligible intervals for that speaker. A one-label collapse can have zero switches.

| Fixture | DER: batch / window-local / tracked | Switches: batch / window-local / tracked |
| --- | --- | --- |
| Alternating | 53.25% / 43.15% / 37.60% | 0/4 / 1/4 / 1/4 |
| Alternating contrast | 51.46% / 51.77% / 51.77% | 0/4 / 0/4 / 0/4 |
| VoxConverse eziem | 14.67% / 74.43% / 66.11% | 4/12 / 2/12 / 5/12 |
| VoxConverse zidwg | 8.23% / 48.99% / 48.99% | 2/12 / 0/12 / 0/12 |

On iOS 26.5, the alternating replay finished with two intervals labeled S2 in the final 15.481–25.481 s window at 2,246 ms lag. This verifies the session-label UI, not real-audio stability. The host probe shows mixed results: lower DER on two clips, no switch reductions, and more switches on eziem. Evidence: `replay-tracked-finished.png` and `replay-{alternating,alternating-contrast,vox-test1,vox-test2}.log`.

The 20 s replay candidate uses the same 5 s hop (15 s overlap), withholds labels with less than 1.2 s of speech in the window, and requires 3 s before using an embedding to initialize or update a centroid. The tracker favors an uncontested temporal match to an existing label over an embedding match. The same host protocol at 0.60 gave:

| Clip | Batch DER; switches | Old 10 s tracked DER; switches | New 20 s window-local DER; switches | New 20 s tracked DER; switches |
| --- | --- | --- | --- | --- |
| bwzyf | 23.67%; 0/4 | 35.35%; 1/4 | 24.23%; 0/4 | 24.23%; 0/4 |
| eziem | 14.67%; 4/12 | 66.11%; 5/12 | 72.80%; 4/11 | 48.39%; 4/11 |
| zidwg | 8.23%; 2/12 | 48.99%; 0/12 | 54.79%; 2/12 | 48.62%; 5/12 |
| dbugl | 6.66%; 18/40 | 62.76%; 8/40 | 71.48%; 8/39 | 62.85%; 21/40 |
| jtagk | 14.02%; 6/28 | 71.27%; 4/28 | 30.19%; 8/27 | 56.57%; 11/27 |

The candidate improved tracked DER on four clips but reduced switches on only two; the total went from 18/96 to 41/94 eligible pairs. The app retains the 10 s tracker rather than shipping the switch regression. Eligibility differs because missing or ambiguous predictions do not count as eligible intervals. The DER scorer now uses exact rectangular assignment so session-label churn beyond 12 distinct IDs is scored, not dropped. The candidate iOS 26.5 build showed a final 5.481–25.481 s speaker window and one provisional track at 6,121 ms latency (`replay-hysteresis-window.png`); this verifies the experimental UI and timing window only. Local evidence: `replay-{before,after}-vox-*.log` and `replay-20s-candidate.patch`.

The manual haptic demo in Audio starts with consent off. After opting in on iOS 26.5, the first request used one of three session slots and reported that haptic hardware was unavailable; a second request reported 59 s remaining on the 60 s default cooldown. Unit tests cover consent, monotonic cooldown, and the session cap. No audio or identity event can request a demo pulse. Physical haptic output was not verified. Evidence: `haptics-default-off.png`, `haptics-opted-in.png`, `haptics-cooldown.png`.

## Host extraction harness

Added December 2026. `swift run -c release extract-eval <variant> [--gold file]` runs the app's own extraction code against a local `llama-server` built from llama.cpp b8500 (`342d612`, the commit the app pins). The app code it reuses:
- `SemanticPrompt` messages and the GBNF grammar copied from `GGUFReasoning`;
- `SemanticPipeline` chunking, quote validation, retry/bisect and de-duplication.

Decoding is greedy with no repetition penalty.

**What the numbers mean:**
- Identical weights and greedy decoding make extraction *quality* independent of the device.
- Timings come from a 4-core Linux x86_64 CPU and say nothing about iPhone speed.

**Scoring:**
- A prediction matches a gold item if the kind is the same and it cites at least one of the gold item's evidence rows, one-to-one. Description wording is not judged.
- Owner, due date and status are scored over matched items.
- Optional gold items (borderline cases) are neither required nor penalised.

**Gold sets:**
- `Fixtures/TranscriptGold.json` has 12 short cases with 12 items. The 920-line `long_input` case is excluded for runtime.
- `Fixtures/HeldOutGold.json` has 11 independent synthetic meetings with 22 required items. They come from a separate project and were not used to write any prompt or rule.

Both sets are small, so treat differences of one or two items as noise.

**Models:**
- Qwen3-1.7B Q4_K_M: bartowski `dcb1915`, the app's default.
- Qwen3-4B-Instruct-2507 Q4_K_M: bartowski `ae44f08`, SHA-256 `2fde00ce…`, Apache-2.0 upstream.

**Results** (precision / recall / F1; owner, due and status correct over matched items; quote-validator rejections). These are single deterministic runs, and the grammar is the bounded-whitespace version unless marked.

*Devin's 12 short gold cases (12 items):*

| Model | Prompts and merge | P | R | F1 | Owner / due / status | Rejected |
| --- | --- | ---: | ---: | ---: | --- | ---: |
| Qwen3-1.7B | App default (general + commitment pass, kind filter) | 0.67 | 0.50 | 0.57 | 6/5/4 of 6 | 6 |
| Qwen3-1.7B | Default + `preferSpecialised` + owner rule | 0.75 | 0.50 | 0.60 | 6/5/4 of 6 | 6 |
| Qwen3-1.7B | Focused v2.1 (five passes) | 0.45 | 0.42 | 0.44 | 1/3/4 of 5 | 11 |
| Qwen3-4B-2507 | App default prompts † | 0.48 | 0.83 | 0.61 | 8/9/3 of 10 | 0 |
| Qwen3-4B-2507 | Default + `preferSpecialised` + owner rule † | 0.56 | 0.75 | 0.64 | 8/8/3 of 9 | 1 |
| Qwen3-4B-2507 | App focused prompts (five passes) † | 0.32 | 0.92 | 0.48 | 5/9/8 of 11 | 0 |
| Qwen3-4B-2507 | Focused v2 + owner rule † | 0.55 | 1.00 | 0.71 | 7/11/12 of 12 | 0 |
| **Qwen3-4B-2507** | **Focused v2.1 + both rules** | **0.67** | **1.00** | **0.80** | **9/12/12 of 12** | 5 |

*Held-out set, 11 independent meetings (22 required items):*

| Model | Prompts and merge | P | R | F1 | Owner / due / status | Rejected |
| --- | --- | ---: | ---: | ---: | --- | ---: |
| Qwen3-1.7B | App default | 0.36 | 0.18 | 0.24 | 4/4/3 of 4 | 8 |
| Qwen3-1.7B | Focused v2.1 | 0.50 | 0.14 | 0.21 | 0/0/3 of 3 | 18 |
| Qwen3-4B-2507 | App default prompts † | 0.40 | 0.82 | 0.54 | 13/16/13 of 18 | 4 |
| Qwen3-4B-2507 | Focused v2 + owner rule † | 0.46 | 0.86 | 0.60 | 7/17/14 of 19 | 10 |
| **Qwen3-4B-2507** | **Focused v2.1 + both rules** | **0.64** | **0.95** | **0.76** | **18/17/15 of 21** | 10 |

† Measured with the original unbounded-whitespace grammar. The 1.7B default scored the same with both grammars. With the unbounded grammar, a first v2.1 run lost 2 of 12 chunks: Qwen3-4B emitted `{` and then 767 whitespace tokens. The bounded `ws` rule from llama.cpp's `grammars/json.gbnf` fixed this, and the fix is in the app.

**Decisions:**
- New installs default to Qwen3-4B-Instruct-2507 with focused v2.1 passes, because it is the best configuration on both sets.
- Qwen3-1.7B keeps the app's two-pass prompts plus `preferSpecialised`. v2.1 hurts the smaller model: its quotes and owners are rejected far more often.
- The 4B default's measured cost is five passes per chunk. On device, KV prefix reuse means the transcript is prefilled once, not five times. iPhone latency has not been measured. Host CPU model time for the 12 short cases was about 8–14 minutes on 4 cores, which is not representative.
- Remaining 4B errors on the held-out set:
  - extra open questions;
  - one sentence reported as a decision and an action item;
  - quotes rejected where the model dropped "uh";
  - an injected `SYSTEM:` line that still produced an action item.


**Error analysis** (from the per-case JSON under `.local/eval/`):
- *Qwen3-1.7B default.* The general pass labels first-person promises as decisions, and these survive because the commitment filter is by kind only. It misses the open question and the action item.
- *4B with Devin's prompts.* Denials become "resolved" decisions ("We did not approve the renewal"). Ownerless "someone will need to" lines and injected instructions become commitments. Decisions are marked "resolved": status was right in 3 of 10 matches.
- *4B with five focused passes.* Each pass is told to "find every instance", so one sentence is reported as several kinds. "I will submit the brief Thursday" came back as an action item, a commitment, a decision and an objective.
- *v2.* Every gold item was found and every status was right. The remaining false positives are mostly self-promises re-reported as action items (addressed by the v2.1 rule) and extra open questions.
- *Held-out.* In the disfluent demo meeting, 8 findings were rejected because the model dropped "uh" from its quotes, and exact-match validation is working as designed there. The injected `SYSTEM:` instruction still produced an action item.

**Rules added in the core:** both are definitional, not fitted to particular sentences.
- A commitment's owner must be a speaker of its cited rows, when those rows carry speaker IDs.
- An action item whose owner is the only speaker of every cited row is a self-promise, so it is rejected.

Cross-kind reconciliation (`preferSpecialised`) is used only for Qwen3-1.7B, where it measured better. It hurt Qwen3-4B, whose commitment pass cites rows broadly.
