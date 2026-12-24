#!/bin/sh
# Offline counterpart of the two pinned downloads. Never include local configuration.
set -eu
dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
runtime=${QV_SENSE_DIR:?Set QV_SENSE_DIR}
archive=sherpa-onnx-v2.0.4-osx-arm64-shared-no-tts-lib.tar.bz2
digest=2862e2cbd00c5a94e1a939b48f56b9d15f3a7361535e63deb92937d1928539b5
if [ "${QV_SIGNED_RUNTIME:-0}" = 1 ]; then
    archive=QuickVoice-runtime-2.0.4-arm64.tar.bz2
    digest=88a46f07e2cb0faa182828232e556e7d997553468f6470a35d656b17b52d4b02
fi
cd "$dir/../.."
mkdir -p build
out=$(mktemp -d "$PWD/build/pack.XXXXXX")
target="$out/SenseVoice-20240717-arm64.qvsense"
mkdir "$out/incoming"
cp "$runtime/$archive" "$out/incoming/runtime.tar.bz2"
cp "$runtime/model.int8.onnx" "$out/incoming/"
(
    cd "$out/incoming"
    echo "$digest  runtime.tar.bz2" | shasum -a 256 -c - >&2
    grep '  model.int8.onnx$' "$dir/checksums" | shasum -a 256 -c - >&2
)
mv "$out/incoming" "$target"
printf '%s\n' "$target"
