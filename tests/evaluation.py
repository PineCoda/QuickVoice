"""No real audio, apps, credentials, or internet. Generate every input in a temporary directory."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import wave

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / "tools"))
import evaluate as ev


def rejected(call):
    try:
        call()
    except ValueError:
        return
    raise AssertionError("Expected rejection")


assert ev.distance("abc", "abc") == 0
assert ev.distance("abc", "ad") == 2
assert ev.normalize("ＡＰＩ，在。") == "api在"
assert ev.occurrences("API", "API api APIs myAPI API") == 2
assert ev.occurrences("上海", "上海上海") == 2
with tempfile.TemporaryDirectory() as path:
    parent = Path(path)
    wav = parent / "test.wav"
    pcm = bytes(320)
    with wave.open(str(wav), "wb") as out:
        out.setparams((1, 2, 16000, 0, "NONE", "not compressed"))
        out.writeframes(pcm)
    digest = hashlib.sha256(pcm).hexdigest()
    manifest = parent / "input.jsonl"
    data = [dict(id="a", reference="API测试", terms=["API"], audio=wav.name),
            dict(id="b", reference="在做饭", audio=wav.name)]
    manifest.write_text("".join(json.dumps(row) + "\n" for row in data))
    samples = ev.corpus(manifest)
    result = [dict(id="a", engine="demo", text="api测试", before="API测试", ms=20, pcm_sha256=digest),
              dict(id="b", engine="demo", text="再做饭", before="在做饭", ms=30, pcm_sha256=digest)]
    metrics = ev.compare(samples, result)["demo"]
    assert metrics["cer"] == 1 / 8
    assert metrics["term_accuracy"] == 0 and metrics["miscorrection_rate"] == 1
    assert metrics["median_ms"] == 25 and metrics["p95_ms"] == 30
    corrected = [dict(item, text=item["before"], before=item["text"]) for item in result]
    assert ev.compare(samples, corrected)["demo"]["miscorrection_rate"] == 0
    rejected(lambda: ev.compare(samples, result[:1]))
    rejected(lambda: ev.compare(samples, result + result))
    rejected(lambda: ev.compare(samples, [result[0], dict(result[1], pcm_sha256="x")]))
    rejected(lambda: ev.compare(samples, [result[0], dict(result[1], ms=float("nan"))]))
    rejected(lambda: ev.compare(samples, [result[0], dict(result[1], run=2)]))
    plan = list(ev.plan(samples, 3))
    assert len(plan) == 24
    assert {r["engine"] for r in plan} == {"base", "language", "prompt", "both"}
    assert all(not ({"reference", "text", "audio", "terms"} & r.keys()) for r in plan)
    ev.check_prompt_study(samples, plan, 3)
    rejected(lambda: ev.check_prompt_study(samples, plan[2:], 3))
    rejected(lambda: ev.check_prompt_study(samples, [dict(r, use_prompt=True) for r in plan], 3))
    rejected(lambda: ev.compare(samples, result + corrected[:1] + [dict(r, engine="second") for r in corrected]))
    rejected(lambda: ev.compare(samples, result + [dict(r, engine="second", run=i)
                                                 for i in (1, 2) for r in corrected]))
    private = parent / "export.jsonl"
    ev.export_local(private, result)
    assert private.stat().st_mode & 0o077 == 0 and list(ev.rows(private)) == result
    try:
        ev.export_local(private, corrected)
    except FileExistsError:
        pass
    else:
        raise AssertionError("Overwrote an existing file.")
    rejected(lambda: ev.export_local(root / "test.jsonl", []))
    results = parent / "result.jsonl"
    results.write_text("".join(json.dumps(row) + "\n" for row in result))
    proc = subprocess.run([sys.executable, "-B", root / "tools/evaluate.py", manifest, "--results", results],
                          check=True, text=True, capture_output=True)
    assert json.loads(proc.stdout)["demo"] == metrics and "测试" not in proc.stdout
    rejected(lambda: ev.external(root / "README.md"))
    manifest.write_text(json.dumps(data[0]) + "\n" + json.dumps(data[0]))
    rejected(lambda: ev.corpus(manifest))
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-warnings-as-errors",
                    "src/LiveSpeech.swift", "src/SpeechPass.swift", "tools/benchmark.swift",
                    "-o", parent / "apple"], cwd=root, check=True)
print("PASS offline scoring, term boundaries, edit harm, fingerprints, complete pairs, prompt plan, Apple runner compile")
