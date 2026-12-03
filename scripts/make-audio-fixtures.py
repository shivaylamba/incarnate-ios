#!/usr/bin/env python3
"""Generate local synthetic, non-human speech fixtures and scheduled-activity gold."""
import array
import json
from pathlib import Path
import random
import subprocess
import tempfile
import wave


RATE = 16000
VOICES = {"A": "Samantha", "B": "Fred", "C": "Daniel"}
CASES = {
    "single": [(0.2, "A", "I will send the pilot report on Friday.")],
    "alternating": [
        (0.2, "A", "I will send the pilot report on Friday."),
        (4.6, "B", "We decided to use the blue prototype."),
        (9.1, "A", "Our objective is to launch the pilot this month."),
        (13.5, "B", "Who owns the budget for the next round?"),
        (18.0, "A", "I can review the budget if the numbers arrive today."),
        (22.4, "B", "Please bring the new prototype to the review."),
    ],
    "overlap": [
        (0.2, "A", "We need the report to explain the budget clearly."),
        (2.0, "B", "The budget was approved on Monday morning."),
        (6.0, "A", "I will review all the figures tomorrow."),
        (9.9, "B", "Please include the new estimates in the report."),
    ],
    "backchannel": [(0.2, "A", "The plan is to review the numbers and send them to finance."),
                    (2.3, "B", "Uh huh."), (5.0, "A", "Then we can ask for approval.")],
    "noise": [],
    "wearer-absent": [(0.2, "B", "We have a new proposal on the table."),
                      (4.7, "C", "I can take a look in the morning."), (9.0, "B", "That works for me.")],
    "wearer-enrollment": [(0.2, "A", "On the way to the library this morning, I stopped to look at the trees. "
                           "Several branches were moving in the wind, although the sky was clear and bright. "
                           "After returning my books, I walked home along the river and made a sandwich for lunch. "
                           "I sat by the window and read a few pages before putting the kettle on for tea.")],
}
# R-7: enough clean speech per speaker for the wearer decision (>= 8 s each; about 10-20 s here).
# "wearer-long": A (the enrolled wearer) and B speak about equally. "wearer-mixed": A speaks about 40%.
_LONG_A = ["I went through the quarterly numbers last night and most of them look reasonable to me.",
           "The part that worries me is the marketing spend, which grew faster than we planned in spring.",
           "I would like us to agree on a smaller budget before the next planning meeting starts.",
           "If we can do that this week, I will update the forecast and share it with the whole team."]
_LONG_B = ["That sounds fair, although the spring campaign did bring in a lot of new customers for us.",
           "Before we cut anything, I want to see which channels actually paid for themselves this year.",
           "Can you send me the breakdown by channel, so I can compare it with last year's results?",
           "Once I have that, we can decide together which parts of the budget to keep and which to drop."]
_MIXED_B = ["We should also invite finance to the meeting, because they will ask about the hiring plan.",
            "The hiring plan depends on the budget, so it makes sense to settle the budget first.",
            "I will talk to them tomorrow morning and ask which numbers they need from us."]


def _sequential(lines):
    """Turns placed back to back with a 0.6 s pause, using each utterance's real length (start None)."""
    return [(None, speaker, text) for speaker, text in lines]


CASES["wearer-long"] = _sequential([x for pair in zip(_LONG_A, _LONG_B) for x in (("A", pair[0]), ("B", pair[1]))])
CASES["wearer-mixed"] = _sequential([("A", _LONG_A[0]), ("B", _LONG_B[0]), ("C", _MIXED_B[0]), ("A", _LONG_A[1]),
                                   ("B", _LONG_B[1]), ("C", _MIXED_B[1]), ("A", _LONG_A[3]), ("C", _MIXED_B[2])])
# Item 3: a third person who speaks rarely (two short turns), the case that came back as two speakers.
CASES["three-rare"] = _sequential([
    ("A", "Let's go through the launch plan for the pilot before the end of the week."),
    ("B", "Sure. The prototype is ready, and the test devices arrive on Monday."),
    ("A", "Good. I will send the schedule to the partners tomorrow morning."),
    ("C", "Quick question, is the budget approved?"),
    ("B", "Not yet. Finance wants the revised numbers before they sign anything."),
    ("A", "Then I can update the numbers tonight if the vendor replies in time."),
    ("B", "That works. I will book the room for the review on Thursday afternoon."),
    ("C", "I can join on Thursday."),
    ("A", "Great, let's keep the review short and focus on the open risks."),
])
CASES["alternating-contrast"] = [
    (start, "C" if speaker == "B" else speaker, text)
    for start, speaker, text in CASES["alternating"]
]


def utterance(voice, text, directory):
    aiff = directory / "speech.aiff"
    subprocess.run(["say", "-v", voice, "-r", "164", "-o", aiff, text], check=True)
    pcm = subprocess.check_output([
        "ffmpeg", "-nostdin", "-loglevel", "error", "-i", aiff, "-ac", "1", "-ar", str(RATE), "-f", "s16le", "-"
    ])
    samples = array.array("h", pcm)
    active = [i for i, value in enumerate(samples) if abs(value) > 300]
    if not active:
        raise RuntimeError(f"Voice {voice} did not generate audible speech")
    return samples[max(0, active[0] - 240): active[-1] + 241]


def main():
    output = Path(__file__).resolve().parents[1] / ".local" / "AudioFixtures"
    output.mkdir(parents=True, exist_ok=True)
    rng = random.Random(992)
    with tempfile.TemporaryDirectory(dir=output) as scratch:
        for name, lines in CASES.items():
            rendered, cursor = [], round(0.2 * RATE)
            for start, speaker, text in lines:
                pcm = utterance(VOICES[speaker], text, Path(scratch))
                begin = cursor if start is None else round(start * RATE)
                rendered.append((begin, speaker, text, pcm))
                cursor = begin + len(pcm) + round(0.6 * RATE)
            duration = max((start + len(pcm) for start, _, _, pcm in rendered), default=RATE * 4) + RATE // 2
            mix = [0] * duration
            intervals = []
            for start, speaker, _, pcm in rendered:
                for offset, value in enumerate(pcm):
                    mix[start + offset] += round(value * 0.65)
                intervals.append({"speakerId": speaker, "startMs": round(start * 1000 / RATE),
                                  "endMs": round((start + len(pcm)) * 1000 / RATE)})
            if name == "noise":
                mix = [rng.randint(-180, 180) for _ in mix]
            with wave.open(str(output / f"{name}.wav"), "wb") as wav:
                wav.setparams((1, 2, RATE, 0, "NONE", "not compressed"))
                wav.writeframes(array.array("h", (max(-32768, min(32767, value)) for value in mix)).tobytes())
            result = {"fixture": name, "durationMs": round(duration * 1000 / RATE),
                      "referenceText": " ".join(line[2] for line in lines), "speakerIntervals": intervals,
                      "voices": {speaker: VOICES[speaker] for _, speaker, _ in lines},
                      "provenance": "Synthetic macOS TTS; scheduled activity spans, not human labels."}
            (output / f"{name}.gold.json").write_text(json.dumps(result, indent=2) + "\n")
            print(f"{name}: {result['durationMs']} ms, {len(intervals)} scheduled speech spans")


if __name__ == "__main__":
    main()
