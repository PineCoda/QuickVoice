"""Compile the model manager against an in-memory URLProtocol. No hardware or live requests."""
from fixtures import TESTS, module
from pathlib import Path
import tempfile, subprocess

with tempfile.TemporaryDirectory() as tmp:
    d=Path(tmp)
    for part in ("SenseModel", "ModelTransfer"):
        (d/(part+".swift")).write_text(module(part))
    subprocess.run(["swiftc","-swift-version","6","-warnings-as-errors","SenseModel.swift",
                    "ModelTransfer.swift",str(TESTS/"ModelFixture.swift"),"-o","model-check"],cwd=d,check=True)
    subprocess.run(["./model-check"],cwd=d,check=True,timeout=20)
