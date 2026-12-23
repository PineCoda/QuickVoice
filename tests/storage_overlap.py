"""Deterministically overlap config and learning in a temporary synthetic home."""
import fcntl
import os
import select
import json
from pathlib import Path
import subprocess as sp
import tempfile
from fixtures import module

source = module("CommunityDirectory") + "\n" + module("AppConfig") + "\n" + module("Correction") + """
enum Transcriber { static func isSiliconFlowHost(_ url: URL) -> Bool { false } }
enum QVLogger { static func log(_ message: String) {} }
let cfg = AppConfig()
let pair = TermEdit(source: "蓝皮", target: "蓝瓶")
let mode = CommandLine.arguments[1]
switch mode {
case "setup":
    precondition(cfg.save())
case "config":
    let value = try? cfg.updating { $0.mode = .fast }
    print(value == nil ? "blocked" : "saved")
case "hold", "interrupt":
    _ = try cfg.updating { next in
        next.triggerKeyCode = 59
        print("holding")
        fflush(stdout)
        precondition(readLine() == "continue")
        if mode == "interrupt" { _exit(42) }
    }
case "contend":
    do {
        _ = try cfg.updating { $0.mode = .verbatim }
        preconditionFailure("second writer unexpectedly entered")
    } catch AppConfig.SaveError.busy { print("busy") }
case "merge":
    let updated = try cfg.updating { $0.mode = .verbatim }
    precondition(updated.triggerKeyCode == 59 && updated.mode == .verbatim)
case "both":
    let lexicon = PersonalLexicon.shared
    for _ in 0..<3 {
        _ = try cfg.updating { next in
            let result = lexicon.record(pair, session: UUID())
            print(result == .failed ? "blocked" : "learned")
            next.triggerKeyCode = 58
        }
    }
    precondition(AppConfig.load().config.triggerKeyCode == 58)
    print(lexicon.reload() && lexicon.active == [pair] ? "promoted" : "missing")
default: fatalError()
}
"""
assert "homeDirectoryForCurrentUser" not in source
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    (root/"main.swift").write_text(source)
    sp.run(["swiftc", "-swift-version", "6", "-warnings-as-errors", "main.swift", "-o", "check"],
           cwd=root, check=True)
    def run(action):
        return sp.check_output([root/"check", action],cwd=root,text=True,timeout=5).splitlines()
    run("setup")
    directory = root/".config/quickvoice-community"
    fd = os.open(directory, os.O_RDONLY)
    try:
        fcntl.flock(fd,fcntl.LOCK_EX)
        config = run("config")
    finally:
        os.close(fd)
    learning = run("both")
    print("config while directory locked:",config,"learning during config update:",learning)
    assert config == ["saved"] and learning == ["learned"]*3 + ["promoted"]
    target = directory/"config.json"
    lock = directory/".config.lock"
    lock_id = lock.stat().st_ino
    for scenario in ["interrupt","hold"]:
        before = target.read_bytes()
        with sp.Popen([root/"check",scenario], cwd=root, stdin=sp.PIPE, stdout=sp.PIPE, text=True) as writer:
            try:
                assert select.select([writer.stdout],[],[],5)[0]
                assert writer.stdout.readline().strip()=="holding"
                assert run("contend")==["busy"]
                assert target.read_bytes()==before
            finally:
                writer.communicate("continue\n",timeout=5)
            assert writer.returncode == (42 if scenario=="interrupt" else 0)
        assert lock.stat().st_ino==lock_id
        if scenario=="interrupt":
            assert target.read_bytes()==before
        else:
            run("merge")
            assert json.loads(target.read_bytes())["triggerKeyCode"]==59
    print("PASS independent writes, competing process busy, abrupt exit, retry and merge with no lost fields")
