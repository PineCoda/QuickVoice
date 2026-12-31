"""No network, models or recorded audio. The miniature helper only handles two test samples."""
import os
from pathlib import Path
import subprocess
import tempfile

from fixtures import TESTS, module

with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    helper = root / "Helpers" / "QuickVoiceSense"
    helper.parent.mkdir()
    (root / "Frameworks").mkdir()
    code = module("LiveSpeech").split("struct NativeResult")[0]
    for name in ("SenseModel", "ModelTransfer", "SenseRuntime", "SenseWorker", "SenseFrames", "SenseReuse"):
        code += "\n" + module(name)
    (root / "Isolated.swift").write_text(code)
    subprocess.run(["swiftc", "-swift-version", "6", "-D", "QV_SENSE_REUSE", "-warnings-as-errors",
                    "-parse-as-library", "Isolated.swift", TESTS / "ResidentFixture.swift", "-o", helper],
                   cwd=root, check=True)
    for item in ("Frameworks/libonnxruntime.dylib", "Frameworks/libsherpa-onnx-c-api.dylib",
                 "tokens.txt", "silero_vad.int8.onnx", "normal", "old", "wrong", "truncated", "oversize",
                 "badUTF8", "empty", "exit", "stall"):
        (root / item).write_bytes(b"fixture")
    subprocess.run([helper], cwd=root, check=True, timeout=30,
                   env={**os.environ, "QV_TEST_PRIVATE": "must-not-be-inherited"})
