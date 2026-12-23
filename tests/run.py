"""Offline tests for both cloud routes. All requests are served by URLProtocol."""
from pathlib import Path
import subprocess
import tempfile

from fixtures import TESTS, closed_client, module

with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    (root / "main.swift").write_text(closed_client() + "\n" + (TESTS / "PolishFixture.swift").read_text() + "\n" + (TESTS / "cases.swift").read_text())
    files = ["main.swift", "Correction.swift", "Product.swift"]
    for name in ["Correction", "Product"]:
        (root / (name + ".swift")).write_text(module(name))
    subprocess.run(["swiftc", "-swift-version", "6", "-O", "-whole-module-optimization",
                    "-warnings-as-errors", *files, "-o", "check"], cwd=root, check=True)
    subprocess.run(["./check"], cwd=root, check=True, timeout=35)
