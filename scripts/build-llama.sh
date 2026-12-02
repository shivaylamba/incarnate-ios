#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .local
if [[ ! -d .local/llama.cpp/.git ]]; then
  git clone --depth 1 --branch b8500 https://github.com/ggml-org/llama.cpp.git .local/llama.cpp
fi
[[ "$(git -C .local/llama.cpp rev-parse HEAD)" == 342d6125bcda31f8bbda5df4a74afcf4b2d8c681 ]]
# Rebuild when the device slice predates Metal support (marker written below).
[[ -d .local/LlamaRuntime.xcframework && -f .local/LlamaRuntime.metal ]] && exit 0
rm -rf .local/LlamaRuntime.xcframework
work="$PWD/.local/llama-build"
mkdir -p "$work/headers"
cp .local/llama.cpp/include/llama.h .local/llama.cpp/ggml/include/*.h "$work/headers/"
printf 'module LlamaRuntime { header "llama.h" export * }\n' > "$work/headers/module.modulemap"
for sdk in iphonesimulator iphoneos; do
  build="$work/$sdk"
  # Metal on device only. The simulator stays CPU-only to keep earlier simulator results comparable.
  metal=OFF; [[ "$sdk" == iphoneos ]] && metal=ON
  cmake -S .local/llama.cpp -B "$build" -G "Unix Makefiles" \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$sdk" -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_SHARED_LIBS=OFF -DLLAMA_BUILD_COMMON=OFF -DLLAMA_BUILD_TOOLS=OFF \
    -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_SERVER=OFF -DLLAMA_BUILD_EXAMPLES=OFF \
    -DLLAMA_OPENSSL=OFF -DGGML_NATIVE=OFF -DGGML_METAL=$metal -DGGML_METAL_EMBED_LIBRARY=$metal -DGGML_BLAS=OFF -DGGML_OPENMP=OFF
  cmake --build "$build" --target llama --parallel 6
  libs=("$build/src/libllama.a" "$build/ggml/src/libggml.a" "$build/ggml/src/libggml-base.a" "$build/ggml/src/libggml-cpu.a")
  [[ "$metal" == ON ]] && libs+=("$build/ggml/src/ggml-metal/libggml-metal.a")
  xcrun libtool -static -o "$build/libLlamaRuntime.a" "${libs[@]}"
done
xcodebuild -create-xcframework \
  -library "$work/iphonesimulator/libLlamaRuntime.a" -headers "$work/headers" \
  -library "$work/iphoneos/libLlamaRuntime.a" -headers "$work/headers" \
  -output "$PWD/.local/LlamaRuntime.xcframework"
touch "$PWD/.local/LlamaRuntime.metal"
