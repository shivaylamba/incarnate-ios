#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD/.local/AudioModels"
mkdir -p "$root"
fetch() {
  local repo="$1" revision="$2" target="$3" item
  shift 3
  for item in "$@"; do
    (
      path="$root/$target/$item"
      if [[ ! -s "$path" ]]; then
        mkdir -p "$(dirname "$path")"
        curl -fsSL --retry 2 "https://huggingface.co/FluidInference/$repo/resolve/$revision/$item?download=true" -o "$path.partial"
        mv "$path.partial" "$path"
      fi
    ) &
  done
  local failure=0 pid
  for pid in $(jobs -p); do wait "$pid" || failure=1; done
  return "$failure"
}
model_files() {
  local model
  for model in "$@"; do
    printf '%s\n' "${model}.mlmodelc/"{analytics/coremldata.bin,coremldata.bin,metadata.json,model.mil,weights/weight.bin}
  done
}
fetch parakeet-tdt-0.6b-v3-coreml 7dd20fe6b1797d35f5e3307e8b1732d9a178edfe Parakeet \
  parakeet_v3_vocab.json $(model_files Preprocessor Encoder Decoder JointDecision)
fetch speaker-diarization-coreml 7eab74f3463c736418d0eb10296261ae581146c9 Diarizer \
  plda-parameters.json LICENSE NOTICE.md PROVENANCE.md $(model_files Segmentation FBank Embedding PldaRho)
(cd "$root" && shasum -a 256 --quiet --check ../../Fixtures/AudioModels.sha256)
du -sh "$root/Parakeet" "$root/Diarizer"
