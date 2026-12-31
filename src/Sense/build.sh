#!/bin/sh
set -eu
app=$1
dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
runtime=${QV_SENSE_DIR:?Run src/build.sh with QV_SENSE_DIR set}
sh "$dir/check.sh"
models=$app/Contents/Resources/SenseVoice
libs=$app/Contents/Frameworks
helper=$app/Contents/Helpers/QuickVoiceSense
notices=$app/Contents/Resources/ThirdParty
mkdir -p "$models" "$libs" "$(dirname "$helper")" "$notices"
# Copy only reviewed material, never a directory of unrelated local files.
for f in README.md SHA256SUMS sherpa-onnx-LICENSE.txt onnxruntime-LICENSE.txt \
    onnxruntime-ThirdPartyNotices.txt silero-vad-LICENSE.txt SenseVoice-MODEL_LICENSE.txt \
    SenseVoice-upstream-LICENSE.txt; do
    cp "$dir/../../ThirdParty/$f" "$notices/$f"
done
(cd "$notices" && shasum -a 256 -c SHA256SUMS)
cmp "$runtime/model-LICENSE" "$notices/SenseVoice-upstream-LICENSE.txt"
test ! -e "$models/model.int8.onnx" || { echo "Build in a fresh directory without a bundled model."; exit 1; }
for f in silero_vad.int8.onnx tokens.txt model-LICENSE; do
    cp "$runtime/$f" "$models/$f"
done
if [ "${2:-sense}" = lite ]; then
    libs="$runtime/native/lib"
else
    for f in libonnxruntime.dylib libsherpa-onnx-c-api.dylib; do
        cp "$runtime/native/lib/$f" "$libs/$f"
        codesign --force --sign - "$libs/$f"
    done
fi
# Keep the runtime-only build compatible with existing offline packs.
set -- "$dir"/*.swift
if [ "${QV_SENSE_REUSE:-0}" = 1 ]; then
    set -- -D QV_SENSE_REUSE "$dir/../SenseFrames.swift" "$@"
fi
swiftc -target arm64-apple-macosx26.0 -swift-version 6 -warnings-as-errors -O -whole-module-optimization -parse-as-library \
    -import-objc-header "$runtime/c-api.h" -L "$libs" -lsherpa-onnx-c-api \
    -Xlinker -rpath -Xlinker @executable_path/../Frameworks "$@" -o "$helper"
strip -S -x "$helper"
codesign --force --sign - "$helper"
