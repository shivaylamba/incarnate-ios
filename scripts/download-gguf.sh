#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .local
case "${1:-qwen3-1.7b}" in
  1.5b)
    model=Qwen2.5-1.5B-Instruct-GGUF
    revision=91cad51170dc346986eccefdc2dd33a9da36ead9
    name=qwen2.5-1.5b-instruct-q4_k_m.gguf
    hash=6a1a2eb6d15622bf3c96857206351ba97e1af16c30d7a74ee38970e434e9407e
    ;;
  3b)
    model=Qwen2.5-3B-Instruct-GGUF
    revision=7dabda4d13d513e3e842b20f0d435c732f172cbe
    name=qwen2.5-3b-instruct-q4_k_m.gguf
    hash=626b4a6678b86442240e33df819e00132d3ba7dddfe1cdc4fbb18e0a9615c62d
    ;;
  qwen3-1.7b)
    model=Qwen_Qwen3-1.7B-GGUF
    owner=bartowski
    revision=dcb19155b962dbb6389f4691a982043a8e651022
    upstream_name=Qwen_Qwen3-1.7B-Q4_K_M.gguf
    name=qwen3-1.7b-q4_k_m.gguf
    hash=72c5c3cb38fa32d5256e2fe30d03e7a64c6c79e668ad84057e3bd66e250b24fb
    ;;
  qwen3-4b)
    # Qwen3-4B-Instruct-2507 (Apache-2.0 upstream weights), bartowski Q4_K_M quantization.
    model=Qwen_Qwen3-4B-Instruct-2507-GGUF
    owner=bartowski
    revision=ae44f08e1392f39c0e474af10c3ff8355c8b6688
    upstream_name=Qwen_Qwen3-4B-Instruct-2507-Q4_K_M.gguf
    name=qwen3-4b-instruct-2507-q4_k_m.gguf
    hash=2fde00ce69dd4899c70d020845e2638353015bba0fdf161b3eb965f2bca4464e
    ;;
  *) echo "Usage: $0 [1.5b|qwen3-1.7b|3b|qwen3-4b]" >&2; exit 2 ;;
esac
file=".local/$name"
if [[ ! -f "$file" ]]; then
  curl --fail --location --retry 2 \
    "https://huggingface.co/${owner:-Qwen}/$model/resolve/$revision/${upstream_name:-$name}?download=true" \
    -o "$file.partial"
  printf '%s  %s\n' "$hash" "$file.partial" | shasum -a 256 --check
  mv "$file.partial" "$file"
fi
printf '%s  %s\n' "$hash" "$file" | shasum -a 256 --check
