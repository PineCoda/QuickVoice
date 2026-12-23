#!/bin/sh
set -eu
unset PYTHONOPTIMIZE
cd "$(dirname "$0")/.."
set -- config_storage storage_overlap run personalization remote_tail remote_transport recovery focus learning_flow vocabulary live-safety menu routes model pack evaluation
for suite do
    test -f "tests/$suite.py" || { echo "Missing required test: tests/$suite.py" >&2; exit 1; }
done
xcrun swift-format lint --configuration .swift-format --strict --recursive src tests tools
for suite do
    printf '\nRunning %s\n' "$suite"
    python3 -B "tests/$suite.py"
done
printf '\nPASS all %s required suites\n' "$#"
