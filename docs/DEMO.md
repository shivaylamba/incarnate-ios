# Incarnate demo app

A simple app for trying Incarnate end to end on an iPhone: record a conversation, and a minute or two
later see who spoke, what was decided, who promised what, the open questions, and how the conversation
went. Everything runs on the phone; nothing is uploaded.

It uses the same on-device pipeline as the engineering workbench:
- speech to text: Parakeet TDT v3 (Core ML, Neural Engine);
- who spoke: Community-1 diarization;
- decisions, follow-ups, promises, open questions and goals: Qwen3-4B-Instruct-2507 (or Qwen3-1.7B on
  low-memory phones) through llama.cpp with Metal;
- pace, pauses, interruptions and filler words: the app's delivery metrics.

## Install (Mac, once per phone)

```sh
TEAM_ID=ABCDE12345 BUNDLE_ID=com.yourname.incarnate scripts/build-iphone.sh
```

See the README for device prerequisites (Developer Mode, trusting the developer profile with internet on,
Auto-Lock off while installing). The script copies the models into the app's Files folder; on first launch
the app verifies and installs them itself. No manual import is needed.

For the CEO and other testers without a Mac, distribute the build through TestFlight; the models then
have to be added once from Files (Settings shows what is missing).

## Using it

| Screen | What it shows |
| --- | --- |
| **Today** | The latest conversation with a suggested next step, your open follow-ups (tick them off), earlier conversations |
| **Record** (red button) | Live level meter and timer, up to 60 minutes; recording continues with the screen locked. Optionally say how many people are talking; it helps tell similar voices apart. With "Not sure", a quiet-speaker check looks for a person who spoke only briefly |
| **Conversation** | Who spoke and how much (tap a person to name them), decisions, follow-ups, open questions and goals. Tap the quote icon to see the exact words and the play button to hear them. "How it went" shows pace, long pauses, interruptions and filler words. Full transcript at the bottom. Share sends a plain-text summary |
| **Moments** | Every analysed conversation by day; swipe to delete |
| **Settings** (top-left) | Model choice, what is installed, delete everything, Developer tools (the original workbench and self-test) |

"Try a sample" (sparkles menu, or on the empty Today screen) analyses a bundled transcript, which is useful
when you can't record.

## What to expect

- Processing time: about one to two minutes for a short conversation on an iPhone 15 with Qwen3-4B. The
  extraction step dominates and grows with length: it reads the transcript in chunks of about 1,700 tokens
  (roughly 10 minutes of speech each), five passes per chunk, so a 60-minute meeting can take tens of
  minutes. Keep the app open while it works; the progress screen shows which kind of finding it is on.
- Quality, measured on text transcripts (host harness, `docs/LIVE-TEST-FOLLOWUP.md` §6): 21 of 22 items found
  on the held-out set with precision 0.72, and 12/12 on the main set with precision 0.80. Some extra items are
  expected. On recorded audio, quality also depends on transcription and speaker separation: similar voices
  can be merged into one person (measured 44.6% diarization error on two similar synthetic voices). Choosing
  the number of people on the record screen helps; with "Not sure", a quiet-speaker check looks for a person
  who spoke only briefly (thresholds not yet calibrated on real recordings).
- Filler words are under-counted because the speech model tends to drop "um" and "uh".
- Recordings and results stay in the app's private storage until deleted in the app.
