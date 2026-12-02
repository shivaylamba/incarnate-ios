# Feasibility report

| Requirement | Tested result | Next experiment |
| --- | --- | --- |
| TXT/canonical JSON | Viable: TXT in Files UI, canonical JSON in portable tests, session JSON exported | Test messy customer-format transcripts with consent |
| Apple native reasoning | Not viable on tested runtime: missing system assets | Run on a compatible Apple Intelligence iPhone |
| Long transcripts | Promising: portable chunking/coverage and dedupe pass; real model stress not run | Measure partial failures and recall on long real runs |
| Local batch ASR | Promising: successful synthetic WAV, 0/50 word errors | Test real multi-speaker audio, noisy and overlapping clips |
| Anonymous diarization and alignment | Promising as a functional path, not reliable in this test: two voices collapsed into one label | Validate on human-labeled speech and test clustering alternatives |
| Observable behavior | Promising: deterministic metric tests and measured export; accuracy depends on stage coverage | Score event precision/recall and pacing error with human gold |
| Benchmarks and export | Viable in the workbench: JSON/CSV exported and scored; single simulator timing | Physically benchmark memory, latency, energy and thermal behavior |
| Wearer identity | Not tested or implemented | Held-out enrollment and abstention with consented speech |
| Pitch and disfluencies | Candidate fillers/repetitions only; attributed pitch, restarts and stutters not tested or implemented | Assess acoustic coverage and annotation agreement |
| Personalized fillers | Not tested or implemented | Validate per-person frequency across held-out sessions |
| BYOM | Viable for one pinned Qwen GGUF; low recall on the demo | Test more supported inputs and quantify precision/recall |
| Live capture/replay | Not tested or implemented | Add user-started paced replay and measure event backlog |
| Habitics and adaptive scheduling | Not tested or implemented | Validate a consented device-local haptic sink and compare scheduling |
| Physical-device offline execution | Not tested: no signed phone | Repeat in airplane mode and instrument traffic after setup |

No external ASR comparison, production-readiness claim, or wearable hardware result is supported. See [evaluation](EVALUATION.md) for measured values and methods.
