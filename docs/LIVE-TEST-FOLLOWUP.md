# Follow-up to the live tests (December 2026)

Branch `full-app`. This covers the 11 requests from the team's live testing.

**What was verified where**
- **Core library** (`Sources/ConversationCore`): the logic is here, and it is compiled and unit-tested on Linux (86 tests). This includes the pipeline rules, readability, frequencies, fillers, quiet-speaker recovery, speaker coverage and reference scoring.
- **iOS app code** (`App/`): could not be compiled on Linux.
  - An independent line-by-line review found no compile errors. It checked every FluidAudio and core call against source, and compiled the language patterns in Swift 6 mode.
  - Three low-risk spots are listed under "Build notes" below.
- **Extraction quality:** measured on the host harness with the same weights and decoding as the phone.
- **Audio quality and speed, memory, and the cloud comparison:** these need the phone and real recordings. The tools to measure them are in place; no numbers are claimed here.

Inference stays on the device. The only code that talks to a cloud service is `scripts/cloud-reference.py`. It runs on a Mac, is opt-in (it requires `--consent` and your API key), and only creates scoring references.

---

## 1. Unified audio-to-intelligence pipeline

**Before.** The Audio tab showed a transcript only. To get action items you had to tap "Open aligned transcript in workbench" and then "Analyze transcript".

**Now.**
- Importing audio, or stopping a microphone recording, runs one pipeline: decode, Parakeet, diarization, then evidence-linked extraction with the selected provider.
- The Audio tab shows the action items, commitments, decisions, objectives and open questions. Each one shows its quote, speaker and timestamp.
- The Transcript tab is filled with the same transcript and findings, so nothing is re-imported.
- Standalone text import is unchanged.
- The toggle "Find action items after transcription" (default on) skips extraction when you only want the transcript.
- If the selected provider is unavailable, the Audio tab says so. It never silently switches provider.

Files: `App/IncarnateEdgeApp.swift` (`processAudio`, `extractFindings`, `audioFindingsSection`).

## 2. Long audio (50–60 minutes)

- **Limit:** decoded input is now accepted up to **60 minutes**, with separate messages for empty and too-long files.
- **Microphone:** stops by itself at 60 minutes.
- **Rolling pace:** the measure now covers 60 minutes.
- **Chunking:** Parakeet transcribes long input in overlapping chunks with global timestamps (FluidAudio `ChunkProcessor`, 2 s overlap). The Community-1 diarizer works on 10 s windows. Extraction chunks the transcript by token budget.
- **Timestamps:** kept end to end. Word times are global, and rows and findings keep their segment IDs and times.
- **Memory:**
  - The 16 kHz samples (about 230 MB for 60 minutes) are held once and shared by ASR and diarization. Parakeet and the diarizer are not loaded at the same time.
  - The language model loads only after both have been released.
  - Each report records the memory still available to the app after decode, after ASR and after diarization (`stageAvailableMemoryMB`).
  - **Not measured on a device yet.** Use the self-test on a 60-minute recording.

## 3. Speaker diarization

**Audit.**
- Community-1 (pyannote VBx) prunes a speaker whose mixture weight falls below 1e-7. It also trains clustering only on clean single-speaker embeddings.
- So a person who speaks rarely contributes few embeddings, gets pruned, and their turns go to the nearest large cluster. That is the "three people heard as two" failure.

**Changes.**
1. **Quiet-speaker check** (`RareSpeakerRecovery`, on by default; skipped when an exact count is given).
   - Every turn of 1.5 s or more is embedded with the same embedding model, then scored against each speaker's centroid with the turn itself left out. Leaving it out matters because a rare speaker's turns would otherwise pull the centroid toward themselves.
   - Turns below 0.45 cosine to every speaker, which agree with each other at 0.55 or more, and add up to at least 2 turns and 2.5 s, get a new label.
   - Unit tests cover the three-person case, two well-separated speakers (untouched) and a single odd turn (ignored).
   - **The thresholds are starting points, not calibrated values.**
2. **"At least N speakers"** sets only the lower bound (`minSpeakers`). "Exactly N" is unchanged.
3. **Speaker engine option:** Nemotron 3 (a streaming Sortformer, up to 8 speakers, arrival-ordered) can now run over a whole file, not only for paced replay. Use it to compare on similar voices.
4. **Speaker coverage metric** (`SpeakerCoverage`): reports which reference speakers were missed and which predicted speakers are extra splits.
5. **On-device before/after sweep:** `-SelfTestDiarizationSweep` diarizes each clip with gold under 7 settings and records DER and missed or extra speakers:
   - before: Community-1 at 0.60 with no check;
   - Community-1 at 0.60 with the check;
   - 0.50 with the check;
   - 0.70 with the check;
   - "at least" the gold count;
   - exactly the gold count;
   - Nemotron.
6. **New fixture `three-rare`** in `scripts/make-audio-fixtures.py`: three voices, with the third saying two short sentences.

**Benchmark.** Run on the phone; no numbers are claimed here:
```
python3 scripts/make-audio-fixtures.py
BUNDLE_ID=<id> DEVICE=<udid> scripts/device-selftest.sh -- -SelfTestOnly audio -SelfTestDiarizationSweep
python3 scripts/benchmark-report.py .local/SelfTest/<timestamp>/results.json
```
TTS voices make poor speaker tests: they sound alike to speaker models. Repeat the sweep on the team's real recordings, using a reference from step 11 as the gold.

## 4. Transcript readability

**Audit.**
- **Apple Speech path:** it built one transcript row per run, often per word, bypassing the word grouping, trimming and sentence splitting that the Parakeet path uses. That produced broken one-word rows and quotes that crossed rows.
- **Parakeet path:** FluidAudio's batch transcriber turns the SentencePiece `▁` into a leading space, so its word boundaries were correct. Other code paths may pass `▁` through unchanged.

**Changes.**
- Apple Speech output now goes through the same `ASRWordGrouping` as Parakeet.
- A word starts at either a space or `▁`.
- Words glued at sentence punctuation ("Friday.We") are split, with the time shared by characters. Decimals and "e.g." are kept intact.
- The Audio tab has a **Readable turns / Raw rows** switch.
  - Readable turns merge consecutive rows of a speaker (gaps of 3 s or less), fix spacing before punctuation, capitalise sentence starts and "I", and add a closing full stop.
  - This is display only: `rawText` is untouched and stays the input for disfluency metrics, fillers and extraction.
- The raw ASR output is still available.

If the team still sees run-together words, send the raw ASR text from that recording ("Raw ASR output" in the Audio tab) so the case can be added to the tests.

## 5. Apple Foundation Models ("not ready" on iPhone 17 Pro Max)

**What it means.** `modelNotReady` is iOS reporting that the iPhone is eligible and Apple Intelligence is on, but the on-device model hasn't finished downloading or preparing. The app passed this through as one line, and only re-read it when the screen redrew.

**Changes.**
- Settings has **Apple Foundation Models diagnostics**, read fresh each time:
  - the raw availability value and `isAvailable`;
  - device, iOS version and app language;
  - whether the model supports that language;
  - free storage and Low Power Mode;
  - the fix for the reported state.
- **Check again** button; the status is also re-checked automatically when the app returns to the foreground.
- **Explicit fallback:** "Use Qwen3 4B Instruct (on-device) instead" appears when Apple is selected but unavailable. Nothing switches automatically.

**To fix "not ready":**
- In Settings › Apple Intelligence & Siri, wait for the download to finish, on Wi-Fi and power, with at least 7 GB free.
- Make the iPhone language and the Siri language the same supported language.
- Then reopen the app. The diagnostics show which condition fails.

## 6. Semantic extraction quality

**Audit of false positives** (main and held-out gold sets, Qwen3-4B, v2.2 rules). Every one broke a definition already written in our prompts:
- a question reported as a commitment ("Who is going to review the checklist?" became "Leo will review…");
- commitments with no first-person wording;
- statements reported as open questions ("Someone needs to update the deck");
- answered questions reported as open questions (marked "resolved");
- unowned "someone should…" lines reported as action items;
- decisions that restate a promise on the same rows ("analysis moved to Tuesday").

**Changes** (`SemanticRules.standard`, the "v2.3 rules"). The validator now enforces those definitions against the cited transcript rows. Commitments are also checked against their own quotes, refusals are still rejected (v2.2), and owners must be speakers in the conversation (v2.1).

**Measured** (host harness, `extract-eval 4b-v2 --compare-rules`). Both rule sets are scored from the same model responses, so the difference is only the rules:

| Gold set | v2.2 rules (P / R / F1) | v2.3 rules (P / R / F1) |
| --- | --- | --- |
| Main, 12 items | 0.75 / 1.00 / 0.86 (4 FP) | **0.80 / 1.00 / 0.89** (3 FP) |
| Held-out, 22 items | 0.64 / 0.95 / 0.76 (12 FP) | **0.72 / 0.95 / 0.82** (8 FP) |
| Device regression, 8 items | 1.00 / 1.00 / 1.00 | 1.00 / 1.00 / 1.00 |

How the final rule set was chosen:
- The first candidate set had two more rules. It reached P 0.86 on main, but held-out recall fell to 0.86, because it removed two held-out gold items:
  - an unowned "someone needs to update the deck" action item;
  - an answered open question marked "resolved".
- Those two rules were dropped. The final numbers above were recomputed exactly from the same model responses: the dropped rules only removed those specific open-question and unowned-action-item findings, which no other rule touches.

Caveat: the rules were derived from false positives in **both** the main and held-out sets. The held-out set therefore no longer gives an untouched estimate for them. A fresh set of real transcripts is needed for that.

**Chunking and sub-one-minute analysis.** Run with `--budget 400` and `--budget 250` (about one minute of speech), compared with the app's 1,700:

Held-out gold set, scored with the first v2.3 candidate rules in both rows, so the comparison is like for like:

| Chunk budget | TP | FP | FN | Model calls | Prompt tokens | Generated tokens |
| --- | --- | --- | --- | --- | --- | --- |
| 1,700 (app default) | 19 | 8 | 3 | 60 | 6,877 | 5,318 |
| 400 (~1.5–2 min of speech) | 19 | 7 | 3 | 140 | 14,246 | 5,257 |

What this shows:
- **Quality held** with 400-token chunks.
- **Cost:** model calls more than doubled, and prompt tokens doubled, because every chunk re-sends the instructions. Generated tokens were unchanged.
- On the phone, prompt processing is the cheaper part of the work, so roughly 1–2-minute chunks look viable for showing results while a meeting is still going. That still needs a phone timing to confirm.

Not measured: the 400-token run on the main set (including the long-input case) was stopped at the two-hour job limit, and the 250-token (about 1 minute) runs did not start. To repeat:
```
.build/release/extract-eval 4b-v2 --budget 250 --gold Fixtures/HeldOutGold.json
.build/release/extract-eval 4b-v2 --budget 250 --include-long
```

## 7. Word and phrase frequency

- `WordFrequency` counts 1-, 2- and 3-word phrases within rows, never across speakers.
- Punctuation is removed and apostrophes kept.
- Phrases are counted per speaker, with an option to hide phrases made only of function words. Discourse markers such as "you know" stay.
- The Audio tab has a bar chart (Swift Charts) with length, speaker and hide-common controls, and exact counts.

## 8. Personalized filler detection

**Before.** Every 1–3-word phrase said 3+ times across 2 sessions was a candidate, including "the" and "to the". There was no distinction between filler use ("like, five people") and ordinary use ("I like it").

**Now.**
- **Usage classification** (`FillerUsage`): each occurrence is labelled filler or legitimate from its context:
  - punctuation and pauses of 300 ms or more on both sides (from word timings);
  - sentence-initial with a comma, or a sentence-final tag ("…, right?");
  - phrase-specific patterns: "I like", "looks like", "you know that", "I mean it", "so much", "the right", "what kind of".
  - Unclear cases are not counted either way.
- **Discovery:** beyond the predefined fillers and markers, a phrase becomes a candidate when all of these hold:
  - the user says it 3+ times across 2+ sessions;
  - at least twice as often as the other speakers in the same conversations (so topic words drop out);
  - mostly in filler positions.
- **The Fillers tab** shows the filler/legitimate counts, the rate relative to other speakers, a "discovered" tag, and examples of both uses.
- **Compatibility:** profiles saved before this still load; the new fields fill in from the next session added.
- **Status:** these are explainable heuristics. Validate them against hand-labelled real recordings before relying on the numbers.

## 9. Live microphone

**Bugs found.**
1. **Screen lock killed the recording.** Going to the background, which includes locking the screen, cancelled any stream, microphone included. The recording was lost even with the audio background mode.
2. **Stop dropped the end.** Stop cancelled the task, so the last buffered audio (up to 3 s) was never transcribed.
3. **Nothing was saved.** Audio went only to the live transcriber, which keeps 0.8 s of buffer and drops frames when behind, so it couldn't feed the full pipeline.
4. **The whole live transcript re-rendered** about 10 times a second, which stalls on long sessions.

**Fixes.**
- **Screen lock:** a microphone recording continues in the background; paced replay still stops.
- **Stop and analyze:** ends capture gracefully, so the tail is transcribed. The recording then goes through the unified pipeline (item 1). **Discard** cancels.
- **Saved recording:** the audio is written from the input tap to a 16 kHz WAV, independent of the live ASR, in Application Support (not backed up).
- **Status display:** red dot, elapsed recording time, input level bar, then "Stopped · analyzing".
- **Live text:** only the latest 600 characters are shown live.

## 10. Memory and model lifecycle

The models load strictly one after another:
1. Parakeet is loaded and released (`withASR` cleans up before returning).
2. The diarizer is loaded and released when its stage returns.
3. Only then is the language model loaded, and it is unloaded after extraction (`extractFindings`).

The live microphone's ASR is released before the recording is analysed. Per-stage available memory is in each audio report and in the self-test results.

## 11. Benchmark against AssemblyAI and Deepgram

1. **Make references** on a Mac, for authorized recordings only:
   `ASSEMBLYAI_API_KEY=… DEEPGRAM_API_KEY=… python3 scripts/cloud-reference.py --consent .local/AudioFixtures/<name>.wav`
   This writes `<name>.assemblyai.json` and `<name>.deepgram.json`. The requests use English, speaker labels and filler words. The script has not been exercised here (no keys); check each service's current API docs if a request is rejected.
2. **Run** `scripts/device-selftest.sh -- -SelfTestReferenceSemantics`. The references are pushed with the clips. For each clip and reference, the self-test records:
   - WER, with and without fillers;
   - DER;
   - missed and extra speakers;
   - median and 90th-percentile word-start error;
   - fillers recovered;
   - ASR, diarization and end-to-end time;
   - memory available after each stage.

   With `-SelfTestReferenceSemantics`, it also extracts findings from the reference transcript with the same model and reports how many match ours (same kind, overlapping time).
3. **Report:** `python3 scripts/benchmark-report.py .local/SelfTest/<timestamp>/results.json`. It prints Markdown tables of exactly what was measured.

No comparison numbers exist yet: they need the team's authorized multi-speaker recordings and an iPhone run.

---

## Build notes

The independent review flagged three spots as low risk; none is a confirmed error:
1. **`RecordingWriter.append`** captures and changes a local `supplied` flag in the `AVAudioConverter` input block. The existing `resample` does the same, so both compile or both fail. Under Swift 6 with a `@Sendable` input block, mark the flag `nonisolated(unsafe) var`.
2. **`AppleReasoning.diagnostics()`** uses `SystemLanguageModel.default.supportedLanguages`. If the SDK lacks it, remove those two lines.
3. **The chart axis** now uses the explicit `AxisMarks(values: .automatic)` form.

## Not done

- No device numbers for latency, memory, diarization or the cloud comparison (they need the phone and recordings).
- The quiet-speaker thresholds are not calibrated.
- Wearer matching is not available with the Nemotron engine.
- The filler heuristics are not validated against hand labels.
