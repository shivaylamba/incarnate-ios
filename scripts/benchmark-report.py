#!/usr/bin/env python3
"""Summarise an on-device self-test results.json (scripts/device-selftest.sh) as Markdown tables.

  python3 scripts/benchmark-report.py .local/SelfTest/<timestamp>/results.json > benchmark.md

Reports only what the file contains; missing measurements are shown as "-".
"""
import json
import sys


def pct(value):
    return "-" if value is None else f"{100 * value:.1f}%"


def num(value, fmt="{:.1f}"):
    return "-" if value is None else fmt.format(value)


def main(path):
    data = json.load(open(path))
    device = data.get("device", {})
    print(f"# Incarnate on-device benchmark\n\nDevice `{device.get('model', '?')}`, {device.get('system', '?')}, "
          f"{device.get('physicalMemoryMB', '?')} MB RAM, build `{device.get('appBuild', '?')}`. Started {data.get('startedAt', '?')}.\n")

    audio = data.get("audio", [])
    if audio:
        print("## Audio: local pipeline vs gold schedule\n")
        print("| Clip | Length | WER | DER | Speakers (found/gold) | Missed speakers | ASR s | Diarization s | End-to-end s | Memory available after decode/ASR/diarization (MB) |")
        print("|---|---|---|---|---|---|---|---|---|---|")
        for run in audio:
            coverage = run.get("speakerCoverage") or {}
            memory = run.get("stageAvailableMemoryMB") or {}
            print(f"| {run['fixture']} | {num((run.get('durationMs') or 0) / 1000, '{:.0f} s')} | "
                  f"{pct((run.get('wordError') or {}).get('rate'))} | {pct((run.get('diarizationError') or {}).get('rate'))} | "
                  f"{run.get('predictedSpeakers', '-')}/{run.get('goldSpeakers', '-')} | "
                  f"{', '.join(coverage.get('missedSpeakers', [])) or ('none' if coverage else '-')} | "
                  f"{num(run.get('asrSeconds'))} | {num(run.get('diarizationSeconds'))} | {num(run.get('seconds'))} | "
                  f"{' / '.join(str(memory.get(k, '-')) for k in ('after_decode', 'after_asr', 'after_diarization'))} |")

        refs = [(run['fixture'], service, score) for run in audio for service, score in (run.get("references") or {}).items()]
        if refs:
            print("\n## Audio: local pipeline vs cloud reference transcripts\n")
            print("| Clip | Reference | WER | WER without fillers | DER | Missed speakers | Extra speakers | Median word-start error | Fillers recovered |")
            print("|---|---|---|---|---|---|---|---|---|")
            for clip, service, score in refs:
                coverage = score.get("speakerCoverage") or {}
                print(f"| {clip} | {service} | {pct(score['wordError'].get('rate'))} | {pct(score['wordErrorWithoutFillers'].get('rate'))} | "
                      f"{pct((score.get('diarizationError') or {}).get('rate'))} | {', '.join(coverage.get('missedSpeakers', [])) or 'none'} | "
                      f"{', '.join(coverage.get('extraSpeakers', [])) or 'none'} | {num(score.get('medianStartErrorMs'), '{:.0f} ms')} | "
                      f"{score.get('recoveredFillers', 0)}/{score.get('referenceFillers', 0)} |")
        comparisons = [(run['fixture'], run['asrComparison']) for run in audio if run.get("asrComparison")]
        if comparisons:
            print("\n## Speech recognition: same recording, every system vs the best available reference\n")
            print("Reference order: human-verified (`<clip>.reference.txt`), synthetic gold, AssemblyAI, Deepgram. "
                  "Both sides normalised the same way (case, punctuation, numbers up to twenty, common contractions).\n")
            print("| Clip | System | Reference | WER | WER without fillers | Substitutions / deletions / insertions | ASR s |")
            print("|---|---|---|---|---|---|---|")
            for clip, comparison in comparisons:
                primary = comparison.get("primaryReference")
                rows = [r for r in comparison.get("rows", []) if r["reference"] == primary]
                rows.sort(key=lambda r: r["wordErrorWithoutFillers"].get("rate") if r["wordErrorWithoutFillers"].get("rate") is not None else 9)
                for r in rows:
                    w = r["wordError"]
                    print(f"| {clip} | {r['system']} | {r['reference']} | {pct(w.get('rate'))} | {pct(r['wordErrorWithoutFillers'].get('rate'))} | "
                          f"{w['substitutions']} / {w['deletions']} / {w['insertions']} | {num(r.get('seconds'))} |")
        agreements = [(run['fixture'], s, a) for run in audio for s, a in (run.get("referenceAgreement") or {}).items()]
        if agreements:
            print("\n## Findings from our transcript vs findings from the reference transcript (same model)\n")
            print("| Clip | Reference | Ours | Reference | Matched |")
            print("|---|---|---|---|---|")
            for clip, service, a in agreements:
                print(f"| {clip} | {service} | {a['ours']} | {a['reference']} | {a['matched']} |")
        sweeps = [(run['fixture'], row) for run in audio for row in run.get("sweep", [])]
        if sweeps:
            print("\n## Diarization sweep (before/after)\n")
            print("| Clip | Setting | DER | Speakers found | Missed | Extra | Quiet speakers added | Seconds |")
            print("|---|---|---|---|---|---|---|---|")
            for clip, row in sweeps:
                coverage = row.get("coverage") or {}
                print(f"| {clip} | {row['setting']} | {pct((row.get('diarizationError') or {}).get('rate'))} | "
                      f"{coverage.get('predictedSpeakers', '-')}/{coverage.get('referenceSpeakers', '-')} | "
                      f"{', '.join(coverage.get('missedSpeakers', [])) or 'none'} | {', '.join(coverage.get('extraSpeakers', [])) or 'none'} | "
                      f"{', '.join(row.get('recovered', [])) or '-'} | {num(row.get('seconds'))} |" + (f" {row['error']}" if row.get('error') else ""))

    extraction = data.get("extraction", [])
    if extraction:
        print("\n## Transcript extraction (gold sets)\n")
        print("| Model | Gold set | TP | FP | FN | Precision | Recall | F1 | Prefill s | Decode s | Generated tokens |")
        print("|---|---|---|---|---|---|---|---|---|---|---|")
        for run in extraction:
            timings = [t for case in run.get("cases", []) for t in case.get("passTimings", [])]
            print(f"| {run['model']} | {run['goldFile']} | {run['tp']} | {run['fp']} | {run['fn']} | {pct(run.get('precision'))} | "
                  f"{pct(run.get('recall'))} | {pct(run.get('f1'))} | {num(sum(t['prefillSeconds'] for t in timings) if timings else None)} | "
                  f"{num(sum(t['decodeSeconds'] for t in timings) if timings else None)} | "
                  f"{sum(t['generatedTokens'] for t in timings) if timings else '-'} |")


if __name__ == "__main__":
    main(sys.argv[1])
