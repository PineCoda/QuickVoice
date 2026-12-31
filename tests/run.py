"""Offline tests for both cloud routes. All requests are served by URLProtocol."""
from pathlib import Path
import subprocess
import tempfile

from fixtures import TESTS, build_tag, closed_client, module

with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    (root / "spoken.txt").write_bytes((TESTS / "spoken.txt").read_bytes())
    fixtures = ["PolishFixture.swift", "SpokenFixture.swift", "cases.swift"]
    (root / "main.swift").write_text(closed_client() + "\n" + "\n".join((TESTS / name).read_text() for name in fixtures))
    files = ["main.swift", "Correction.swift", "Product.swift"]
    for name in ["Correction", "Product"]:
        (root / (name + ".swift")).write_text(module(name))
    subprocess.run(["swiftc", "-swift-version", "6", "-O", "-whole-module-optimization",
                    "-warnings-as-errors", *files, "-o", "check"], cwd=root, check=True)
    subprocess.run(["./check", build_tag()], cwd=root, check=True, timeout=35)
