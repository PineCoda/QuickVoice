#!/bin/sh
set -eu
unset PYTHONOPTIMIZE
cd "$(dirname "$0")/.."
set -- config_storage storage_overlap run personalization remote_tail remote_transport recovery focus learning_flow learning_ranges learning_edits vocabulary live-safety menu routes model pack resident evaluation
for suite do
    test -f "tests/$suite.py" || { echo "Missing required test: tests/$suite.py" >&2; exit 1; }
done
xcrun swift-format lint --configuration .swift-format --strict --recursive src tests tools
for suite do
    printf '\nRunning %s\n' "$suite"
    QV_SIGNED_RUNTIME=0 python3 -B "tests/$suite.py"
done
QV_SIGNED_RUNTIME=1 python3 -B tests/pack.py
printf '\nPASS all %s required suites\n' "$#"
