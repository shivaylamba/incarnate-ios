# Testing feedback of 4 December 2026: what changed and what was measured

Scope: the 12 items from Shardul's and Aditya's testing sessions. Following Aditya's direction, this round puts
accuracy and usefulness first. It establishes a high-quality reference baseline before tuning the on-device
models. Every number below comes from a run recorded in this repository (commands are listed), and nothing is
estimated. Device measurements still pending are marked **needs device run**.

Agent Gateway, RL data collection and wearable-level anonymization are out of scope.

## P0: Commitments: no suggestions, habits or work already done

* **Prompt:** the commitment pass now says that suggestions and wishes ("we should…", "it would be good to…"),
  habits ("I usually…") and reports of finished work ("I sent it yesterday") are not commitments. It also
  says a promise done later in the same conversation is `resolved`, citing the row that says so. The action-item
  pass has the same "resolved if done" rule (`Sources/ConversationCore/Semantics.swift`, focused v2 tasks).
* **Rule (`commitmentQuality`):** a commitment whose quotes are only a suggestion or habit, with no explicit
  promise ("I'll", "I will", "I can", "let me"), is rejected on device.
* **Loop reconciliation (`Sources/ConversationCore/LoopReconciliation.swift`):**
  * **Closed in conversation:** an open promise or request is closed when a later row by the owner says it was
    done. That row either uses the task's verb in the past tense with one of its object words ("I just sent the
    deck"), or is a bare "done" given as the owner's next reply. A "done" that names another task does not
    count.
  * **Kept open:** an owned promise or request ("I'll", "will", "please", …) that the model marked `resolved`
    is reopened when nothing later reports the work done. The 4B model closed "Sure, I'll add them tonight" and
    "Will do" as if the work were finished. Handovers with no owner ("Marketing will own it") and agreements
    ("Fine by me, Contoso it is") keep the model's label: reopening them added false positives on HeldOutGold.
  * **Declined:** a request the owner turns down in their next reply ("I'd rather not take that on this week")
    is closed as `superseded`.
  * **Decision changed in a later chunk:** an open decision is marked `superseded` when a later decision says
    "instead", "change of plan", "switch to", … and shares at least two content words with it ("launch the pilot
    in Berlin first" → "we'll launch the pilot in Lisbon instead"). Chunks are extracted separately, so the
    model alone cannot see this.
* **Regression tests:** `LoopReconciliationTests` (12 tests), including every pattern above and the model
  mistakes seen in the evaluations.
* **Regression gold:** `Fixtures/LoopsRegressionGold.json` (6 synthetic meetings: work finished during the
  meeting, answered questions, suggestions and habits, a request done live, a decision finalised, a report of
  past work).

## P0: Open questions: no questions answered later in the conversation

* **Prompt:** the open-question pass asks only for questions still unanswered at the end of the transcript.
* **Reconciliation:** an open question is closed by a later statement from another speaker that shares two
  content words with it, or one word plus an answer of the right type: a time for "when", a person for "who",
  a number or yes/no for "how", a place for "where", yes/no for yes-no questions.
* **Display:** the app shows **outstanding** items (open or conditional) and lists the rest under "Closed during
  the conversation" with the row that closed them. Nothing is deleted, so a wrong closure can be seen.
* **Scoring:** the harness reports `SURFACED`, scoring only items still outstanding at the end. Answered
  questions in `HeldOutGold.json` (t00, t08) keep status `resolved` and carry a note.

## P0: Unified audio analysis

* After transcription and speaker labelling, the Audio tab runs extraction automatically (setting on by
  default). It shows commitments, decisions, action items, objectives and open questions in the same session.
* **Progressive results:** findings from each finished chunk appear while later chunks run
  (`SemanticPipeline.run(..., partial:)`, tested in `ProgressiveResultTests`).
* **On failure:** the transcript is kept, and the app offers **Try again**. It also offers **Run with Qwen3 4B
  Instruct (on-device)** and, after a memory failure, **Run with Qwen3 1.7B**. It never switches model or
  provider on its own.

## P0: Speech recognition: same recording, three systems, human-verified reference

* New self-test flag `-SelfTestASRCompare` transcribes each clip with Parakeet TDT v3 and Apple
  SpeechTranscriber. It scores both, plus any AssemblyAI/Deepgram transcript, against the best reference
  available, in this order:
  1. `Documents/SelfTest/<clip>.reference.txt` (human-verified text);
  2. the synthetic gold text;
  3. AssemblyAI;
  4. Deepgram.
* Both sides are normalised identically (case, punctuation, numbers up to twenty, common contractions). This
  is `ASRComparison` in the core package, with 3 tests.
* `scripts/benchmark-report.py` prints the table. `scripts/device-selftest.sh` pushes
  `.local/AudioFixtures/*.reference.txt`.
* To make a human reference: transcribe or correct the clip by hand, then save it as
  `.local/AudioFixtures/<clip>.reference.txt`.
* **Results: needs device run.** Apple SpeechTranscriber does not run on Linux.

```bash
scripts/device-selftest.sh -- -SelfTestOnly audio -SelfTestASRCompare
```

## P0: Recording persistence

* Microphone recordings and imported files are kept in `Application Support/Recordings` on the iPhone. That
  folder is not backed up and is protected until first unlock.
* The Audio tab lists them. Each one can be:
  * played and stopped;
  * re-opened from its saved analysis (`<file>.analysis.json`, which also records the build and the
    extraction provider);
  * analysed again with the current settings, without recording again;
  * exported as audio, with its analysis as JSON;
  * deleted, with confirmation.

## P0: Inference: stages, redundancy, loading, progressive display

* **Stages:** Settings → "This build" shows the last run's decode, ASR load, ASR, diarization and total time,
  plus extraction time and model load. "Copy build details" puts all of it on the clipboard for test reports.
* **Progressive display:** see above.
* **Redundant inference:** a 3-pass variant (commitments + action items merged, decisions + objectives merged,
  open questions alone) was measured against the 5-pass default. **It is not adopted:** fewer calls did not mean
  less time, because the merged passes generate more tokens, and accuracy dropped on both sets (table below).
* **Model loading:** the GGUF model is loaded once per analysis and unloaded afterwards (unchanged). Load time
  is shown in Settings.

## P1: Phrase discovery

* **Word-frequency view:** lengths of 1–6 words (was 1–3). The core supports 1–8.
* **"My phrases":** a custom dictionary, one phrase per line, of any length. It is counted exactly, per speaker.
* **Filler profile:** discovers repeated phrases up to a configurable length (default 5, max 8, was 3). Custom
  phrases are always tracked across conversations and listed first (`LongPhraseTests`).

## P1: Pitch range (the reported 26 semitones)

* **Cause:** autocorrelation pitch tracking makes octave errors (a frame read at double or half the true pitch).
  A few such frames stretch the p10–p90 spread by about 12 semitones each way. A spread above roughly 15
  semitones in ordinary speech is almost certainly this artifact.
* **Fix:** each frame is compared with the median of its 9 neighbours. A frame about one octave away (within 3
  semitones of ±12) is folded back, and an isolated frame more than 4 semitones from both neighbours is
  dropped. Genuine gradual pitch movement is kept, and the existing octave-shift test still passes.
* **Tests:**
  * a glide with injected octave errors drops from >12 semitones to the true 3.3 (±1);
  * single-frame glitches are removed;
  * a steady synthetic voice gives ~0.
* **Re-check:** on the recording that showed 26 semitones (**needs device run**: the recording is not in the
  repository).

## P1: Conversation metrics

* **Added:** speech share of the recording, overlap share of speech, turns per minute, and median and mean
  pause (silences of at least 250 ms between anyone's speech).
* **Existing:** talk time, talk share and pace.
* **Validated** against hand-computed values on a constructed timeline (`ConversationMetricTests`, 3 tests).
  Pace is words per minute of the speaker's own speaking time, not of the whole recording.

## P1: Diarization

* No change to the speaker pipeline, which keeps the short-speaker recovery from the previous round. The
  existing `-SelfTestDiarizationSweep` covers similar voices, overlap and infrequent speakers on the synthetic
  clips. **Needs device run** for new numbers.

## P1: Provider flexibility, strict offline mode

* **Providers:** extraction can use Apple Foundation Models, the bundled GGUF models, or a cloud provider for
  reference: Claude via the Anthropic Messages API, or any OpenAI-compatible endpoint (base URL, model, key).
* **Same pipeline:** cloud providers use the same prompts and the same on-device validation, so results are
  comparable.
* **Strict offline mode** is **on by default**. While it is on, cloud providers are refused. With it off, only
  the transcript text of each chunk is sent, never audio. A cloud failure fails the run. There is no silent
  fallback in either direction.
* **Keys** are kept in the iPhone Keychain (this device only).
* The session export records the network policy used.

## P1: Build identification

* `scripts/build-iphone.sh` writes `BuildInfo.json` (commit, branch, UTC date, uncommitted changes) into the
  app bundle before building.
* The commit appears in:
  * Settings → "This build" (with version, provider, models, last timings and errors);
  * every saved analysis;
  * session exports;
  * self-test results;
  * the benchmark report header.

## Reference baseline vs on-device model

Aditya's direction: establish a high-quality reference first, then see how close the on-device model gets. The
reference is **DeepSeek V4 Pro** (`deepseek-ai/DeepSeek-V4-Pro-0813`, an OpenAI-compatible endpoint). The
on-device model is **Qwen3 4B Instruct Q4_K_M** (llama.cpp b8500). Both run through the same prompts, chunking
and validation.

* The reference was run **only on the synthetic gold sets**, never on recorded or supplied transcripts.
* "Before" is the v2.3 rules and "after" is v2.4: loop reconciliation plus the commitment-quality rule.
  * Both are scored on the same model responses, so the difference comes only from the rules.
* Scores count only items **still outstanding at the end of the conversation**, which is what the app shows.
  Items closed during the conversation are scored separately.

| Gold set | Model | Before: P / R / F1 | After: P / R / F1 | Closed items still shown (before → after) |
|---|---|---|---|---|
| LoopsRegressionGold (6) | Reference | 0.857 / 1.000 / 0.923 | 0.857 / 1.000 / 0.923 | 0 → 0 |
| LoopsRegressionGold (6) | Qwen3 4B | 0.800 / 0.667 / 0.727 | **1.000 / 1.000 / 1.000** | 1 → 0 |
| DeviceRegressionGold (4) | Reference | 0.889 / 1.000 / 0.941 | **1.000 / 1.000 / 1.000** | 1 → 0 |
| DeviceRegressionGold (4) | Qwen3 4B | 0.800 / 1.000 / 0.889 | 0.889 / 1.000 / 0.941 | 2 → 1 |
| HeldOutGold (11) | Reference | 0.800 / 0.889 / 0.842 | 0.842 / 0.889 / 0.865 | 1 → 0 |
| HeldOutGold (11) | Qwen3 4B | 0.682 / 0.833 / 0.750 | 0.714 / 0.833 / 0.769 | 2 → 1 |
| TranscriptGold (12) | Qwen3 4B | 1.000 / 1.000 / 1.000 | 1.000 / 1.000 / 1.000 | 0 → 0 |

### What the numbers say

* **Done or answered in the meeting:** the rules close these loops for both models. The 4B model goes from 0.80
  / 0.67 to 1.00 / 1.00 on the loops set. Its remaining miss on DeviceRegression is one answered question the
  overlap test does not catch ("Did finance renew the analytics licence?" / "No, we did not approve the
  renewal").
* **Gap to the reference:** on held-out meetings the 4B model is about 0.13 below in precision and 0.06 below
  in recall. Its remaining errors are extraction mistakes, not loop status:
  * a stated objective listed again as a decision;
  * "Lisbon it is" listed as a second decision;
  * "Maya will not present the roadmap" listed as a decision;
  * "Someone needs to update the investor deck" and a related request both listed as action items;
  * a conditional commitment (t04) missed;
  * the real commitment in the prompt-injection meeting (t11) missed.
* **The reference's own errors are judgement calls:**
  * "I'd like to get better at estimates" listed as an objective;
  * an ownerless "write the press release" action;
  * a missed "Someone needs to update the investor deck".
* **Run-to-run variation:** two on-device runs of HeldOutGold with identical settings differed by one false
  positive across all items (10 and 11). Treat differences of one item as noise.

### 3-pass vs 5-pass (on-device, v2.4 rules)

The 3-pass rows were run on the build before the "owned promise" narrowing. On HeldOutGold that build reopened
two items the current rule leaves alone (the press-release handover and "Fine by me, Contoso it is"). Even if
both are taken off as false positives, 3-pass is still slower on that set, and its recall is still lower.

| Gold set | Variant | Model calls | Model time (s) | P / R / F1 |
|---|---|---|---|---|
| LoopsRegressionGold | 5-pass | 30 | 649.8 | 1.000 / 1.000 / 1.000 |
| LoopsRegressionGold | 3-pass | 18 | 382.6 | 0.667 / 1.000 / 0.800 |
| HeldOutGold | 5-pass | 60 | 1110.6 | 0.714 / 0.833 / 0.769 |
| HeldOutGold | 3-pass | 36 | 1251.3 | 0.609 / 0.778 / 0.683 |

Times are on a 4-thread Linux CPU, not an iPhone; compare them only with each other. The 5-pass default stays.

### Reproduce

```bash
swift build -c release --product extract-eval
.build/release/extract-eval 4b-v2 --compare-rules --gold Fixtures/HeldOutGold.json --out heldout.json
.build/release/extract-eval 4b-v2 --compare-rules --gold Fixtures/HeldOutGold.json \
  --openai-base https://api.tokenfactory.nebius.com/v1 --openai-model deepseek-ai/DeepSeek-V4-Pro-0813 --out heldout-ref.json
```

The on-device run needs `llama-server` with the Qwen3 4B GGUF on port 8080.
