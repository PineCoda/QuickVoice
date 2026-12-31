"""Exercise the shipped diff, settling, contextual lookup and private storage in one temporary home."""
from pathlib import Path
import subprocess
import tempfile

from fixtures import TESTS, module

with tempfile.TemporaryDirectory() as tmp:
    files = []
    for name in ("LearningEdits", "CommunityDirectory", "Vocabulary", "Correction", "Product"):
        file = Path(tmp) / (name + ".swift")
        file.write_text(module(name))
        files.append(file)
    subprocess.run(["swiftc", "-swift-version", "6", "-O", "-warnings-as-errors",
                    *files, TESTS / "LearningCases.swift", "-o", "check"], cwd=tmp, check=True)
    subprocess.run(["./check"], cwd=tmp, check=True, timeout=12)
