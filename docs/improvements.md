# Incarnate Edge: improvements PRD

**Status:** draft for review · **Date:** 2 December 2026 · **Based on:** on-device testing of the iPhone 15 build

This document turns the first on-device test campaign into a prioritised list of improvements. Each requirement cites the measurement behind it and the acceptance test that will close it. It covers the seven POC objectives (transcription, speaker intelligence, linguistic and paralinguistic signals, local LLM insights, personalization, real-time habitics, and efficiency, privacy and model choice).

Shareable scorecard of the same results: https://claude.ai/artifact/PHrH3eh2xpTvzVHvrb6HkY (private until shared).

---

## 1. Background

### 1.1 What was tested

| Item | Detail |
| --- | --- |
| Device | iPhone 15 (`iPhone15,4`), 6 GB RAM, iOS 27.2, no Apple Intelligence |
| Build | Release, signed with the increased-memory entitlement, llama.cpp b8500 with Metal, Core ML on the Neural Engine |
| Harness | New in-app self-test (`-SelfTest` launch argument, `App/SelfTest.swift`), driven from a Mac by `scripts/device-selftest.sh` |
| Transcript gold | `Fixtures/TranscriptGold.json` (12 cases, 12 items) and `Fixtures/HeldOutGold.json` (11 meetings, 22 items) |
| Audio gold | 7 synthetic clips from `scripts/make-audio-fixtures.py` (macOS voices, scheduled speaker spans) |
| Models | Qwen3-1.7B and Qwen3-4B-Instruct-2507 (Q4_K_M), Parakeet TDT v3, Community-1 diarizer, Nemotron 3 |

Scoring matches `Sources/ExtractEval`: a finding counts when its kind matches and it cites at least one gold evidence row, one-to-one. Word error rate (WER) and diarization error rate (DER) use `ConversationCore.Evaluation`.

### 1.2 Headline results

| Area | Result on iPhone 15 | Verdict |
| --- | --- | --- |
| Transcription | WER 0% on clear turn-taking; 12.5% single speaker; 22.6% overlapped speech. ASR 0.21 s for a 25.5 s clip (warm) | Good on clean audio |
| Speaker separation | DER 3.0–4.8% and correct count on distinct voices; **44.6%** on two similar voices (merged into one) | Fails on similar voices |
| Backchannels | "Uh huh" dropped by ASR; 1 of 2 speakers found | Fails |
| Wearer ID | Correct "absent" on the absent-wearer clip; **abstained on every other clip** (2.4–7.5 s clean speech vs 8 s required) | Not demonstrated |
| Extraction, Qwen3-1.7B | 5/12 main (P 0.56), 4/22 held-out (P 0.44), 1/5 speech-to-findings | Not usable |
| Extraction, Qwen3-4B | 4/5 speech-to-findings on the phone, 0 wrong; host harness 12/12 and 21/22 | Usable, slow |
| LLM latency | 1.7B: 8–36 s per short transcript (mean 16 s). 4B: ~110 s for a 6-sentence conversation | 4B too slow for real time |
| Memory | 4,281 MB available to the app; 4B needs ~3,400 MB; audio stage peak 1,963 MB | 4B fits |
| Structured output | 0 parse failures across 23 cases | Good |
| Battery, heat, Airplane mode, real voices | Not measured | Open |

The phone reproduces the host harness within one item (1.7B: 5/12 vs 6/12 main, 4/22 vs 4/22 held-out). Extraction quality is therefore a model and prompt property, not a device defect.

### 1.3 Fixed during testing (this branch)

| Fix | Evidence | Files |
| --- | --- | --- |
| **Speech-to-findings returned nothing.** Parakeet word timings blur at pauses: the last word before a pause stretched over the silence (1840–4240 ms against speaker activity ending at 2411 ms) and the next turn's first word ended 7 ms before its speaker began. The strict ≥50% coverage rule left both without a speaker, so every sentence was split across two rows and every quote was rejected. Added `SpeakerTimeline.turnAttribution`: majority overlap, else nearest speaker within 1 s; ties and overlap stay unattributed. Rows now split only on speaker change. | Before: 11 broken rows, 0 findings, 3 rejected. After: 6 clean rows, 0 rejected; 4B finds 4/5 | `Sources/ConversationCore/Timeline.swift`, `App/AudioPipeline.swift`, `Tests/ConversationCoreTests/TimelineTests.swift` |
| **No way to test on a device.** Added the `-SelfTest` mode with per-case scoring, raw model output (before validation) and incremental results, plus the Mac driver script. | Used for every number in this document | `App/SelfTest.swift`, `App/IncarnateEdgeApp.swift`, `scripts/device-selftest.sh` |

---

## 2. Goals and non-goals

**Goals for the next phase**
1. Make the founder demo reliable: speech to transcript to speakers to evidence-backed findings, offline, on a 6 GB iPhone.
2. Replace synthetic-only evidence with real recordings scored against a cloud reference (AssemblyAI).
3. Close each P0 objective with a measured pass or a measured, explained fail.

**Non-goals for this phase**
- Shipping automatic real-time nudges (P2: design and latency study only).
- Supporting arbitrary third-party GGUF files (see R-10 for the scoped version).
- Clinical or diagnostic claims about speech behaviour.

---

## 3. Requirements

Priorities: **P0** blocks the demo or a P0 objective · **P1** needed for the wearable story · **P2** later. Effort: S (≤2 days), M (≤1 week), L (>1 week).

### R-1 Default to the model that fits, not the one the phone's RAM size suggests (P0, S)

**Problem.** New installs on phones under 7.5 GB physical RAM default to Qwen3-1.7B (`IncarnateEdgeApp.swift`). On the iPhone 15 the 1.7B found 1/5 items end to end and 4/22 held-out, while the 4B loaded with about 870 MB to spare (4,264 MB available against the guard's ~3,400 MB) and found 4/5.

**Requirements**
- Choose the default from `os_proc_available_memory()` at first launch: Qwen3-4B when available memory ≥ model size + 900 MB + 300 MB margin, else 1.7B.
- Keep the existing pre-load memory guard and its message.
- In Settings, label the 1.7B as "low memory fallback, lower accuracy".

**Acceptance.** Fresh install on iPhone 15 selects Qwen3-4B; on a simulated low-memory condition it selects 1.7B and says why.

### R-2 Cut Qwen3-4B extraction latency (P0, M)

**Problem.** ~110 s for a 6-sentence conversation (five focused passes). Acceptable for an after-meeting summary, too slow for a live demo and far from real time.

**Requirements**
- Measure per-pass prefill and decode time on device; record them in the self-test.
- Evaluate, in order: fewer passes (merge low-yield kinds), smaller `n_ctx` sized to the chunk, larger `n_batch` for prefill, decode token caps per kind, and running extraction incrementally per finished turn so results appear during the meeting.
- Show per-pass progress in the UI ("Decisions 2/5") instead of a single spinner.

**Acceptance.** ≤45 s for the 6-sentence clip with held-out recall ≥0.90 and precision ≥0.60 on the host harness, and no regression on the phone.

### R-3 Extraction quality gaps (P0, M)

**Evidence.**
- 4B labelled a conditional promise ("I can review the budget if the numbers arrive today") as an action item, so the owner rule rejected it; the expected conditional commitment was missed.
- 1.7B copied prompt examples into output ("Paint the sign green"; segment ID `demo99`) and mislabelled commitments as decisions ("Book the room").
- 1.7B invented a commitment from a negation ("We did not approve the renewal").

**Requirements**
- Add conditional-commitment examples to the commitment pass and a validator note: a first-person promise with a condition is a commitment with status `uncertain`.
- Reject any finding whose evidence cites a segment ID not present in the chunk before the quote check, and count it separately as "example copy" in reports.
- Add the device failures above to `HeldOutGold.json`-style regression cases (kept out of prompt tuning).

**Acceptance.** Speech-to-findings 5/5 on `alternating.wav` with 4B; zero example-ID findings across both gold sets.

### R-4 Long meetings on device (P0, M)

**Problem.** Only short cases have run on the phone. The 920-line `long_input` case and a 30–60 minute real meeting are untested for time, memory and chunk failures.

**Requirements**
- Self-test option `-SelfTestIncludeLong` already exists; run it with 4B and record per-chunk time, failures and peak memory.
- Keep cross-chunk de-duplication and evidence merge; report chunks failed in the UI.
- Thermal state sampled during the run (see R-9).

**Acceptance.** `long_input` completes with 0 failed chunks and no memory termination; time per 1,000 words reported.

### R-5 Speaker separation for similar voices and short turns (P0, L)

**Evidence.** DER 44.6% on two similar voices (merged into one speaker); backchannel clip found 1 of 2 speakers; contrasting voices 3.0%.

**Requirements**
- Build a real-audio evaluation set first (R-12); do not tune on synthetic voices alone.
- Expose "Expected speakers" prominently in the import flow and pass it through; measure DER with and without it.
- Evaluate the streaming Nemotron diarizer (already bundled) for batch files against Community-1/VBx on the same clips.
- Keep short turns: test a lower minimum segment for speech under 1 s, scored on backchannel cases.

**Acceptance.** On the real-audio set: DER ≤15% with two speakers of the same gender, backchannels attributed to the right speaker in ≥70% of cases, no regression on distinct voices.

### R-6 Word timing quality at pauses (P1, S)

**Problem.** Fixed for speaker attribution (§1.3), but the stretched word spans remain in the data: "Friday." spans 2.4 s, which inflates speaking time and lowers words-per-minute and pause counts.

**Requirements**
- When merging Parakeet sub-word tokens into words, do not extend a word's end time with a trailing punctuation token; cap a single word's duration (for example 1.2 s) and record the trim as a quality flag.
- Split long same-speaker rows at sentence ends instead of a hard 24-word cut, so quotes are less likely to cross rows.

**Acceptance.** On `alternating.wav`, no word longer than 1.2 s; pause durations within 150 ms of the fixture schedule (R-8).

### R-7 Wearer identification that decides (P1, M)

**Evidence.** The session rule needs ≥8 s of clean single-speaker speech. Test clips gave 2.4–7.5 s, so it abstained everywhere except the absent-wearer clip, where it correctly said "absent".

**Requirements**
- Add synthetic fixtures with 10–20 s per speaker and a mixed set where the wearer speaks 30–60% of the time.
- Accumulate clean speech across the whole session before deciding, and show "Need N more seconds of your voice" instead of a silent abstain.
- Calibrate the threshold and margin on real enrollments (R-12): report true accept, false accept and abstain rates.
- Enrollment UX: guided 20–30 s reading with a quality check before saving.

**Acceptance.** On real two-person recordings ≥2 minutes long: ≥90% correct wearer, ≤2% false accept, abstain ≤10%.

### R-8 Measure the paralinguistic signals (P0, M)

**Problem.** Pace, pauses, pitch, overlap and restart candidates are computed and exported, but their accuracy has never been scored. Synthetic voices contain no fillers or restarts.

**Requirements**
- Score pause and turn timing against the fixture schedule (exact start and end per utterance) and words per minute against the known word counts.
- Score pitch on synthetic voices against an offline reference (for example a standard pitch tracker run on the same WAV).
- For fillers, restarts and repetitions, use the real-audio set with hand labels (R-12).
- Measure the Enriched Conversation Trace: bytes per minute of conversation for the session JSON, with and without word-level data.

**Acceptance.** Pause timing within ±150 ms for ≥90% of pauses; WPM within ±5%; filler recall and precision reported on real audio; trace size per hour reported.

### R-9 Battery, heat and sustained load (P0, M)

**Problem.** All runs were ≤7 minutes with the phone charging over USB, so battery drain could not be measured. Thermal state was recorded once at start.

**Requirements**
- Self-test samples `ProcessInfo.thermalState`, battery level (`UIDevice.batteryLevel`), available memory and per-stage time every 30 s.
- Add a soak mode that loops the full pipeline for a set duration (30–60 min), started over USB and then run unplugged; results pulled afterwards.
- Report energy as battery % per hour of audio processed, and time spent in each thermal state.

**Acceptance.** A 60-minute unplugged soak completes without termination; report shows battery %/hour and thermal timeline; throttling (if any) is quantified as slowdown per stage.

### R-10 Privacy proof and model choice (P0 privacy, P1 BYOM, S–M)

**Problem.** No Airplane-mode run has been done. Model choice is limited to four pinned Qwen files matched by size and SHA-256.

**Requirements**
- Self-test records network reachability at start and asserts no outgoing connections during inference (run with Airplane mode on; log any `URLSession` use).
- BYOM, scoped: accept a user-supplied GGUF if it is a supported architecture with a Qwen-style chat template, fits the memory guard, and passes a short structured-output smoke test on import; label it "unverified".
- Apple Foundation Models comparison requires an iPhone 15 Pro or later with Apple Intelligence; schedule on such a device with the same gold sets.

**Acceptance.** Full self-test passes in Airplane mode; one non-pinned GGUF imports, runs the smoke test and appears as unverified; Apple FM scored on both gold sets.

### R-11 ASR disfluency preservation and cloud comparison (P0, M)

**Evidence.** Parakeet dropped "uh huh" (backchannel WER 10%). Filler, stutter and restart preservation is unproven; no AssemblyAI or Deepgram comparison exists.

**Requirements**
- Score filler-aware and filler-stripped WER separately (already supported by `Evaluation.wordError`) on real audio with verbatim references.
- Import AssemblyAI JSON (words with timestamps and speaker labels) as a reference format in the self-test, so each real recording is scored against it for WER, timestamps and DER.
- Decide whether one ASR pass can produce raw and cleaned transcripts: keep the raw token stream and derive the cleaned text, and measure what is lost.
- If Parakeet systematically drops fillers, evaluate a verbatim-capable on-device ASR alternative on the same set before changing the default.

**Acceptance.** Report on ≥10 real recordings: WER vs AssemblyAI, filler recall, median word-timestamp error, and a go/no-go on replacing AssemblyAI.

### R-12 Real-audio evaluation set (P0, M; blocks R-5, R-7, R-8, R-11)

**Requirements**
- 10–20 recordings, 2–5 minutes each, captured on the iPhone (and later the wearable): 2–4 speakers, at least four with same-gender pairs, natural fillers and restarts, some crosstalk, quiet room and noisy settings (café, metro), varied phone positions.
- For each: AssemblyAI transcript as the reference, hand-checked speaker turns, filler labels, and consent from every speaker.
- Stored outside git (`.local/`), with a manifest and checksums in the repo.

**Acceptance.** Set exists, manifest committed, self-test scores it end to end.

### R-13 Real-time habitics feasibility (P2, L)

**Requirements**
- Measure live-microphone latency on the phone: speech to transcript word, speech to speaker label, and speech to event (monologue >60 s, interruption, pace above personal baseline).
- Prototype event detection on the live path with cooldowns and stale-event suppression (drop a nudge if its event is older than a set limit when ready).
- Haptic nudge behind explicit consent, logging every nudge for review.

**Acceptance.** Median event-to-haptic latency reported; false nudge rate on scripted sessions; a short user study plan.

### R-14 Personalization baselines (P1, M)

**Requirements**
- Per-user baselines for WPM, pause length and filler rate over ≥3 sessions, with confidence shown until enough data exists.
- Express deviations relative to the user's own baseline (for example +9% vs +50% at the same 180 WPM).
- Validate on multi-session real recordings of the same speakers (R-12).

**Acceptance.** Baselines stabilise within ±10% after 3 sessions on the real set; reviewers rate personalised insights as relevant in a small blind review.

### R-15 Test and developer workflow (P1, S)

**Problems seen.** Every on-device run needed the Mac: the phone dropped off USB when it auto-locked, the self-test can only start from a launch argument, and iOS needed internet once to verify the developer profile.

**Requirements**
- Hidden "Run self-test" entry in Settings (debug builds and TestFlight) that runs the same suite and shares results through Files.
- Self-test keeps the screen awake (done) and writes results incrementally (done).
- Document device prerequisites in the README: Developer Mode, trust the developer profile with internet on, Auto-Lock off during runs.
- Distribute demo builds through TestFlight to avoid profile-trust issues on founders' phones.

**Acceptance.** A tester without a Mac can run the self-test and send results.

---

## 4. Roadmap

| Phase | Scope | Exit criteria |
| --- | --- | --- |
| **0. Demo readiness** (this week) | R-1, R-3 (validator part), R-10 Airplane-mode run, R-15 docs | Rehearsed founder demo offline with Qwen3-4B; checklist in the scorecard passes |
| **1. Real-data validation** (2–3 weeks) | R-12, R-11, R-5, R-8, R-9, R-2, R-4 | Each P0 objective has a measured result on real recordings and a 60-minute soak |
| **2. Wearable story** (next) | R-7, R-14, R-10 BYOM and Apple FM, R-6 | Wearer ID and personalization measured on real multi-session data |
| **3. Real time** | R-13 | Latency study and nudge prototype with user feedback |

## 5. Decisions needed

1. **Latency target** for insights: after the meeting (minutes acceptable) or during it (seconds)? This decides how far R-2 must go.
2. **Wearer threshold trade-off:** abstain more or risk false attribution? R-7 calibrates, but the product default is a policy choice.
3. **Recording consent and storage** for the real-audio set (R-12).
4. **BYOM scope:** pinned list only, or verified import of any compatible model (R-10)?
5. **Test hardware:** an iPhone 15 Pro or later for the Apple Foundation Models comparison.

## 6. Reproducing the measurements

```bash
# Build and install once (see README), then:
python3 scripts/make-audio-fixtures.py            # synthetic clips into .local/AudioFixtures
BUNDLE_ID=<bundle id> DEVICE=<udid> scripts/device-selftest.sh                                      # everything, default models
BUNDLE_ID=<bundle id> DEVICE=<udid> scripts/device-selftest.sh --no-install -- -SelfTestOnly audio  # audio only
BUNDLE_ID=<bundle id> DEVICE=<udid> scripts/device-selftest.sh --no-install -- -SelfTestModel 4b -SelfTestFixtures alternating
```

Results land in `.local/SelfTest/<timestamp>/results.json` with per-case predictions, misses, raw model output for the speech-to-findings step, word timings and speaker intervals.

## 7. Status after the first implementation pass (2 December 2026)

Branch `improvements-from-device-tests`. Core changes have unit tests (65 passing on Linux). The iOS app code has not been built on a Mac yet; the GGUF actor was type-checked in Swift 6 mode and linked against llama.cpp b8500 on Linux. Quality numbers are from the host harness (`extract-eval`, Qwen3-4B-Instruct-2507, greedy decoding); they need confirming on the phone with the self-test.

| Item | Status | What changed | Evidence so far |
| --- | --- | --- | --- |
| R-1 | Done, needs device check | First launch picks Qwen3-4B when available memory ≥ size + 900 MB + 300 MB, else 1.7B with a message; 1.7B labelled "low memory fallback, lower accuracy". `-SimulateAvailableMemoryMB N` tests the fallback. | `ModelSizingTests` (iPhone 15's 4,264 MB → 4B) |
| R-2 | Partly done, needs device | Per-pass prefill/decode timing and token counts in the self-test; context sized to the chunk; grammar checked on the greedy token first and on the full vocabulary only when rejected (llama.cpp `common_sampler_sample`); per-pass progress in the UI. Compact JSON measured but **not adopted** (see below). | Phone timing not measured yet |
| R-3 | Done on host | Self-assigned first-person "action items" become commitments (uncertain if conditional); self-assigned requests keep their kind without an owner; an offer and its action item, or a request and its acceptance, are no longer counted twice; refusals are not open commitments; example-ID copies counted. Commitment prompt covers offers ("I can X if Y"). `Fixtures/DeviceRegressionGold.json` added. | See table below |
| R-5 | Instrumented | `-SelfTestExpectedSpeakers N`, `-SelfTestCompareExpectedSpeakers`. Nemotron batch comparison not done. | Needs real audio (R-12) |
| R-6 | Done, needs device check | Word grouping moved to `ConversationCore.ASRWordGrouping`: punctuation does not extend a word, spans clamped to detected speech and capped at 1.2 s (`word_span_trimmed` flag), rows split at sentence ends (12+ words) with a 48-word hard cap. | `WordGroupingTests` reproduce the "Friday." 1840–4240 ms trace |
| R-7 | Partly done | Session decision "Need N more seconds of your voice"; two longer fixtures (`wearer-long`, `wearer-mixed`) in `make-audio-fixtures.py`. Calibration needs real enrollments. | `WearerSessionTests` |
| R-8 | Instrumented | Pause timing (±150 ms) and WPM scored against the fixture schedule; trace bytes per minute with and without words. | `TimingEvaluationTests` |
| R-9 | Instrumented | 30 s samples (thermal, battery, memory, stage); `-SelfTestSoakMinutes N` with battery %/hour and time per thermal state. | Needs an unplugged run |
| R-10 | Partly done | Network path record and a log of any URLSession request during the self-test. BYOM not done (scope decision needed). | Needs an Airplane-mode run |
| R-11 | Instrumented | `<clip>.assemblyai.json` reference: WER with and without fillers, DER, word-start error, filler recall. | `ReferenceTranscriptTests` |
| R-15 | Done | Settings › Diagnostics › Run self-test (debug and TestFlight) with Share results; gold sets bundled; README device prerequisites. | — |

**Extraction quality, host harness (P / R / F1):**

| Gold set | v2.1 (before) | v2.2 (this branch) |
| --- | --- | --- |
| Main, 12 items | 0.67 / 1.00 / 0.80 | **0.75 / 1.00 / 0.86** |
| Held-out, 22 items | 0.64 / 0.95 / 0.76 | **0.67 / 1.00 / 0.80** (all 22 found; 0.62 / 0.95 / 0.75 before the refusal rule) |
| Device regression, 8 items | — | 1.00 / 1.00 / 1.00 (rules were written against this set, so it is not independent) |

The alternating clip's text now gives 5/5, including the conditional "I can review the budget if the numbers arrive today" (status uncertain). Run-to-run variation of about one case was seen with llama-server prompt caching.

**Sampling change checked on the host.** The new `GGUFReasoning` (grammar checked on the greedy token first, context sized to the chunk) and the previous one were run on the same transcripts with the same weights through llama.cpp b8500 on a 4-core Linux CPU: findings were **identical**, and total time fell from 120.3 s to 98.5 s (−18%) on `r01_alternating_script` and from 68.6 s to 57.3 s (−16%) on `r02_conditional_offer`. Only 6–9 of about 190 generated tokens per pass needed the full-vocabulary grammar pass. The per-pass timings show where the time goes: on r01, decoding 657 tokens took about 84 s and prefill about 13 s, so generated tokens dominate. The phone's share of grammar overhead should be larger, because Metal makes the model itself faster; measure with the self-test.

**Compact JSON grammar (no newlines or indentation)** cut generated tokens by 37–46% and host model time by about a third, but held-out recall fell to 0.86 (P 0.73, F1 0.79), below R-2's 0.90 bar, so the app keeps the current grammar. It remains an option for a "fast mode" (`extract-eval 4b-v2-compact`).

**Still needs the phone or real recordings:** latency against the 45 s target, word-timing and pause accuracy on `alternating.wav`, the 60-minute unplugged soak, an Airplane-mode run, the real-audio set (R-12) for R-5/R-7/R-11, regenerating fixtures on a Mac for the new wearer clips, Apple Foundation Models on an iPhone 15 Pro or later.
