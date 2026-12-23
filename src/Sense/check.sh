#!/bin/sh
set -eu
dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
: "${QV_SENSE_DIR:?Set QV_SENSE_DIR to the absolute path of the SenseVoice build dependencies (构建依赖).}"
case "$QV_SENSE_DIR" in
    /*) ;;
    *) echo "QV_SENSE_DIR must be an absolute path" >&2; exit 1 ;;
esac
(cd "$dir/../../ThirdParty" && shasum -a 256 -c SHA256SUMS)
cd "$QV_SENSE_DIR"
grep -v "  model.int8.onnx$" "$dir/checksums" | shasum -a 256 -c -
