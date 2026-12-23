"""Offline speech scoring. By default print aggregates only, never transcripts."""
import argparse
import hashlib
import json
import math
import os
import re
import statistics
import subprocess
import sys
import tempfile
import time
import unicodedata
import wave
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MODEL_SHA = "c71f0ce00bec95b07744e116345e33d8cbbe08cef896382cf907bf4b51a2cd51"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def external(path):
    path = Path(path).resolve(strict=True)
    require(ROOT not in path.parents and path.is_file(), "Keep all input files outside the project.")
    return path


def rows(path):
    with external(path).open(encoding="utf-8-sig") as stream:
        for number, line in enumerate(stream, 1):
            if not line.strip():
                continue
            row = json.loads(line)
            require(isinstance(row, dict), f"Invalid object at line {number}")
            yield row


def normalize(text):
    text = unicodedata.normalize("NFKC", text).casefold()
    return "".join(c for c in text if not c.isspace() and not unicodedata.category(c).startswith("P"))


def distance(a, b):
    """Levenshtein distance with one row of memory."""
    if len(a) < len(b):
        a, b = b, a
    previous = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        row = [i]
        for j, y in enumerate(b, 1):
            row.append(min(previous[j] + 1, row[-1] + 1, previous[j - 1] + (x != y)))
        previous = row
    return previous[-1]


def occurrences(term, text):
    left = r"(?<![A-Za-z0-9_])" if term[0].isascii() and term[0].isalnum() else ""
    right = r"(?![A-Za-z0-9_])" if term[-1].isascii() and term[-1].isalnum() else ""
    return len(re.findall(left + re.escape(term) + right, text))


def read_pcm(path):
    with wave.open(str(path), "rb") as f:
        n = f.getnframes()
        require((f.getframerate(), f.getnchannels(), f.getsampwidth()) == (16000, 1, 2)
                and 0 < n <= 300 * 16000, "Expected mono PCM16 WAV, 16 kHz, up to 300 s.")
        pcm = f.readframes(n)
        require(len(pcm) == 2 * n, "Incomplete WAV.")
        return pcm


def corpus(path):
    folder = external(path).parent
    samples = {}
    for item in rows(path):
        key, ref, terms = item["id"], item["reference"], item.get("terms", [])
        require(isinstance(key, str) and re.fullmatch(r"[a-zA-Z0-9_-]{1,64}", key)
                and key not in samples, "Invalid or duplicate sample ID.")
        require(isinstance(ref, str) and normalize(ref), "Missing reference.")
        require(isinstance(terms, list) and all(isinstance(t, str) and t.strip()
                and occurrences(t, ref) for t in terms) and len(set(terms)) == len(terms),
                "Terms must be distinct and present in the reference.")
        wav = external(folder / item["audio"])
        require(folder in wav.parents, "Audio outside the corpus directory.")
        digest = hashlib.sha256(read_pcm(wav)).hexdigest()
        samples[key] = (wav, ref, terms, digest)
    require(samples, "Empty corpus.")
    return samples


def compare(samples, results):
    groups = defaultdict(dict)
    for item in results:
        key, name, run = item["id"], item["engine"], item.get("run", 1)
        require(isinstance(name, str) and re.fullmatch(r"[\w.+-]{1,64}", name)
                and type(run) is int and run > 0, "Invalid engine or run.")
        table = groups[name]
        require(key in samples and (key, run) not in table, "Unknown or duplicate result.")
        require(item["pcm_sha256"] == samples[key][3], "Audio fingerprint mismatch.")
        require(isinstance(item["text"], str) and isinstance(item.get("before", ""), str),
                "Invalid output text.")
        ms = item["ms"]
        require(type(ms) in (int, float) and math.isfinite(ms) and ms >= 0, "Invalid latency.")
        table[key, run] = item
    require(groups, "No results.")
    expected = set(next(iter(groups.values())))
    require(all(set(group) == expected for group in groups.values()), "Unpaired engines or runs.")
    summary = {}
    for name, table in groups.items():
        repeats = {run for key, run in table}
        require(repeats == set(range(1, len(repeats) + 1))
                and len(table) == len(repeats) * len(samples), "Missing results or incomplete runs.")
        errors = chars = hits = terms = changed = harmed = count_before = empty = 0
        times = []
        for (key, run), item in table.items():
            _, reference, names, _ = samples[key]
            actual = item["text"]
            ref = normalize(reference)
            err = distance(ref, normalize(actual))
            errors += err
            chars += len(ref)
            empty += int(not normalize(actual))
            for term in names:
                n = occurrences(term, reference)
                terms += n
                hits += min(n, occurrences(term, actual))
            if "before" in item:
                count_before += 1
                before = item["before"]
                if before != actual:
                    changed += 1
                    worse = err > distance(ref, normalize(before))
                    lost = any(min(occurrences(t, reference), occurrences(t, before))
                               > occurrences(t, actual) for t in names)
                    harmed += int(worse or lost)
            times.append(item["ms"])
        require(count_before in (0, len(table)), "Partial before/after pairs.")
        times.sort()
        summary[name] = dict(sentences=len(samples), repeats=len(repeats), empty=empty,
                             cer=errors / chars, term_hits=hits, term_count=terms,
                             term_accuracy=hits / terms if terms else None,
                             median_ms=statistics.median(times), p95_ms=times[math.ceil(len(times)*.95)-1],
                             paired=count_before, changed=changed, harmed=harmed,
                             miscorrection_rate=harmed / changed if changed else None)
    return summary


def local(samples, engine, args, tmp):
    if engine == "apple":
        program = Path(tmp) / "apple"
        subprocess.run(["xcrun", "swiftc", "-O", "-swift-version", "6", "-parse-as-library",
                        "src/LiveSpeech.swift", "src/SpeechPass.swift", "tools/benchmark.swift",
                        "-o", program], cwd=ROOT, check=True, timeout=120)
        command, cwd = [program], tmp
    else:
        require(args.app and args.model, "Supply --app and --model for SenseVoice.")
        app, model = Path(args.app).resolve(strict=True), external(args.model)
        require(model.stat().st_size == 239233841, "Model size mismatch.")
        h = hashlib.sha256()
        with model.open("rb") as stream:
            for chunk in iter(lambda: stream.read(1048576), b""):
                h.update(chunk)
        require(h.hexdigest() == MODEL_SHA, "Model hash mismatch.")
        subprocess.run(["/usr/bin/codesign", "--verify", "--strict", "--deep", app], check=True)
        command = [app / "Contents/Helpers/QuickVoiceSense", model]
        cwd = app / "Contents/Resources/SenseVoice"
    for run in range(1, args.repeat + 1):
        for key, (wav, _, _, digest) in samples.items():
            pcm = read_pcm(wav)
            require(hashlib.sha256(pcm).hexdigest() == digest, "Audio changed during run.")
            start = time.perf_counter_ns()
            proc = subprocess.run(command, cwd=cwd, input=pcm, stdout=subprocess.PIPE,
                                  stderr=subprocess.DEVNULL, timeout=75, env={} if engine == "sense" else None)
            elapsed = (time.perf_counter_ns() - start) / 1e6
            require(proc.returncode in (0, 3), f"{engine} unavailable or failed (code {proc.returncode}).")
            yield dict(id=key, engine=engine, run=run, pcm_sha256=digest,
                       text=proc.stdout.decode() if proc.returncode == 0 else "", ms=elapsed)


def plan(samples, repeats):
    variants = ["base", "language", "prompt", "both"]
    for run in range(1, repeats + 1):
        for i, (key, (_, _, _, digest)) in enumerate(samples.items()):
            for j in range(4):
                name = variants[(i + j + run - 1) % 4]
                yield dict(id=key, pcm_sha256=digest, run=run, engine=name,
                           use_language=name in ("language", "both"), use_prompt=name in ("prompt", "both"))


def check_prompt_study(samples, results, repeats):
    expected = {(r["engine"], r["id"], r["run"]): (r["use_language"], r["use_prompt"])
                for r in plan(samples, repeats)}
    require(len(results) == len(expected), "Expected all four variants and every run.")
    for item in results:
        key = (item["engine"], item["id"], item["run"])
        flags = expected.pop(key, None)
        require(flags and item.get("use_language") is flags[0] and item.get("use_prompt") is flags[1],
                "Missing, duplicate, or mismatched prompt variant.")
    require(not expected, "Incomplete prompt study.")


def export_local(path, results):
    destination = Path(path)
    folder = destination.parent.resolve(strict=True)
    require(folder != ROOT and ROOT not in folder.parents, "Choose a private folder outside the project.")
    fd = os.open(folder / destination.name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as stream:
        for row in results:
            stream.write(json.dumps(row, ensure_ascii=False) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest")
    parser.add_argument("--engine", choices=["apple", "sense"], action="append", default=[])
    parser.add_argument("--app")
    parser.add_argument("--model")
    parser.add_argument("--results", action="append", default=[])
    parser.add_argument("--repeat", type=int, default=1)
    parser.add_argument("--plan", action="store_true")
    parser.add_argument("--prompt-study", action="store_true",
                        help="Require all four variants with matching flags and --repeat rounds.")
    parser.add_argument("--export-local", help="Opt in to saving local hypotheses outside the checkout.")
    args = parser.parse_args()
    require(not args.export_local or (args.engine and not args.results and not args.plan),
            "Export only local engine results.")
    require(not args.prompt_study or (args.results and not args.engine and not args.plan),
            "Supply only external result files for a prompt study.")
    require(1 <= args.repeat <= 20, "Repeat count must be 1–20.")
    samples = corpus(args.manifest)
    if args.plan:
        require(not (args.engine or args.results), "--plan cannot run engines.")
        for item in plan(samples, args.repeat):
            print(json.dumps(item))
        return
    results = [item for f in args.results for item in rows(f)]
    with tempfile.TemporaryDirectory() as tmp:
        for engine in args.engine:
            results.extend(local(samples, engine, args, tmp))
    if args.prompt_study:
        check_prompt_study(samples, results, args.repeat)
    summary = compare(samples, results)
    if args.export_local:
        export_local(args.export_local, results)
    print(json.dumps(summary, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, KeyError, TypeError, wave.Error, EOFError, subprocess.SubprocessError) as error:
        message = str(error) if type(error) is ValueError else type(error).__name__
        print("Evaluation stopped:", message, file=sys.stderr)
        sys.exit(1)
