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
# Nemotron 3 Diarization, preset fast32-split-w8a8 (streaming replay speakers). The repo stores the
# bundle under split/; the app loads a flat directory, so files are renamed on download.
fetch_as() {
  local repo="$1" revision="$2" remote="$3" local_path="$4" path="$root/$4"
  if [[ ! -s "$path" ]]; then
    mkdir -p "$(dirname "$path")"
    curl -fsSL --retry 2 "https://huggingface.co/FluidInference/$repo/resolve/$revision/$remote?download=true" -o "$path.partial"
    mv "$path.partial" "$path"
  fi
}
n3=25a90f97f254428d4b30374b76af9c74fdee8327
b=Nemotron3Diarizer_s32_split_w8a8.mlmodelc
fetch_as nemotron-3-diarization-coreml $n3 learnable_sil_emb.bin Nemotron3/learnable_sil_emb.bin
fetch_as nemotron-3-diarization-coreml $n3 pre_encode_proj_t.bin Nemotron3/pre_encode_proj_t.bin
for item in analytics/coremldata.bin coremldata.bin model.mil weights/weight.bin; do
  fetch_as nemotron-3-diarization-coreml $n3 "split/$b/$item" "Nemotron3/$b/$item"
done
(cd "$root" && shasum -a 256 --quiet --check ../../Fixtures/AudioModels.sha256)
du -sh "$root/Parakeet" "$root/Diarizer" "$root/Nemotron3"
