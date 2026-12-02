# Architecture

- **App**: SwiftUI workbench for importing from Files, selecting providers, inspecting source evidence and speaker timelines, managing local assets, and exporting JSON or timing CSV.
- **ConversationCore**: SwiftPM canonical data model, bounded turn-aware semantic orchestration and evidence validator, interval math and behavior analysis, WER and DER. Untimed or unattributed inputs do not gain timing or speaker information by inference in the deterministic core.
- **Reasoning**: Apple Foundation Models and pinned llama.cpp share `ConversationReasoningProvider`. They return candidate findings; the core validates evidence IDs, quotes and speaker attribution and reconciles chunk output.
- **Batch audio**: AVFoundation decodes WAV/M4A; local Core ML stages run Parakeet and offline Community-1/VBx separately. Alignment preserves the independent raw ASR and speaker intervals. Unknown and overlapping attribution can remain unresolved.
- **Evaluation**: unit tests do not depend on model assets. The `edge-score` CLI scores exported audio against generated synthetic gold.

## Integration proposal

Adapt existing engine sources to canonical segments, words and independent speaker intervals, preserving provenance and explicit unavailable capabilities. Bring over evidence IDs rather than reconstructing them from text. Route reasoning to an installed local provider based on a real runtime readiness check, with explicit provider errors. Any cloud route would be a separate, explicit user opt-in and isn't implemented. Keep future wearable or phone haptic delivery downstream from validated events with consent and cooldown; it is not part of this build.
