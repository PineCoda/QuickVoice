"""Compile the production session with a deterministic stand-in for Apple's analyzer."""
from pathlib import Path
import subprocess
import tempfile

tests = Path(__file__).resolve().parent
with tempfile.TemporaryDirectory() as tmp:
    subprocess.run(["swiftc", "-O", "-swift-version", "6", "-warnings-as-errors", "-parse-as-library",
                    tests.parent / "src/LiveSpeech.swift", tests.parent / "src/LiveMicrophone.swift", tests / "LiveSafety.swift", "-o", "check"],
                   cwd=tmp, check=True)
    subprocess.run(["./check"], cwd=tmp, check=True, timeout=8)
