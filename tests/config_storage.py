"""Check private storage with a synthetic home. Never touch the user's settings."""
import fcntl
import os
from pathlib import Path
from stat import S_IMODE
import subprocess as sp
import tempfile
from fixtures import module

swift = module("CommunityDirectory") + "\n" + module("AppConfig") + """
enum Transcriber { static func isSiliconFlowHost(_ url: URL) -> Bool { false } }
enum QVLogger { static func log(_ message:String) {} }
let action = CommandLine.arguments[1]
var cfg = AppConfig()
cfg.triggerKeyCode = 56
if action == "ok" {
    precondition(cfg.save())
    let read = AppConfig.load()
    precondition(read.error == nil && read.config.triggerKeyCode == 56)
    let other = AppConfig()
    _ = try cfg.updating { $0.triggerKeyCode = 58 }
    let merged = try other.updating { $0.mode = .fast }
    precondition(merged.triggerKeyCode == 58 && merged.mode == .fast)
    _ = try other.updating { $0.triggerKeyCode = 56 }
} else if action == "locked" {
    do {
        _ = try cfg.updating { _ in preconditionFailure("entered conflicting transaction") }
        preconditionFailure("unexpected success")
    } catch AppConfig.SaveError.busy {}
} else {
    if action == "reject" { precondition(AppConfig.load().error != nil) }
    precondition(!cfg.save())
}
"""
assert "homeDirectoryForCurrentUser" not in swift
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    (root/"main.swift").write_text(swift)
    sp.run(["swiftc", "-warnings-as-errors", "-swift-version", "6", "main.swift", "-o", "check"], cwd=root, check=True)
    def run(home, action):
        sp.run([root/"check", action], cwd=home, check=True, timeout=5)
    home=root/"good"
    home.mkdir()
    run(home, "ok")
    folder=home/".config/quickvoice-community"
    target=folder/"config.json"
    assert S_IMODE(folder.stat().st_mode)==0o700 and S_IMODE(target.stat().st_mode)==0o600
    lock=folder/".config.lock"
    assert lock.stat().st_size==0 and S_IMODE(lock.stat().st_mode)==0o600
    lock_inode=lock.stat().st_ino
    prior=os.open(target, os.O_RDONLY)
    folder.chmod(0o755)
    target.chmod(0o644)
    run(home, "ok")
    assert os.fstat(prior).st_ino != target.stat().st_ino and S_IMODE(target.stat().st_mode)==0o600
    os.close(prior)
    assert S_IMODE(folder.stat().st_mode)==0o700 and set(folder.iterdir())=={target,lock}
    assert lock.stat().st_ino==lock_inode
    fd=os.open(lock, os.O_RDWR)
    try:
        fcntl.flock(fd,fcntl.LOCK_EX)
        before=target.stat().st_ino
        run(home, "locked")
        assert target.stat().st_ino==before and set(folder.iterdir())=={target,lock}
    finally:
        os.close(fd)
    run(home, "ok")
    assert lock.stat().st_ino==lock_inode
    before=target.stat().st_ino
    baseline=target.read_bytes()
    for kind in ["symlink","hardlink","pipe","directory","public","nonempty"]:
        bad=root/("lock-"+kind)
        bad_dir=bad/".config/quickvoice-community"
        bad_dir.mkdir(parents=True)
        test_lock=bad_dir/".config.lock"
        if kind=="symlink": test_lock.symlink_to(lock)
        elif kind=="hardlink": os.link(lock,test_lock)
        elif kind=="pipe": os.mkfifo(test_lock,0o600)
        elif kind=="directory": test_lock.mkdir()
        elif kind=="public":
            test_lock.touch()
            test_lock.chmod(0o644)
        elif kind=="nonempty":
            test_lock.write_text("keep")
            test_lock.chmod(0o600)
        run(bad,"bad-lock")
        assert not (bad_dir/"config.json").exists()
        if kind=="hardlink": test_lock.unlink()
        if kind=="nonempty": assert test_lock.read_text()=="keep"
        if kind=="public": assert S_IMODE(test_lock.stat().st_mode)==0o644
    print("PASS persistent owner-only config lock, busy error, clean retry, symlink/hardlink/FIFO/unsafe lock rejection")
    for kind in ["parent","folder","link","hardlink","pipe","directory","unsafe"]:
        home=root/kind
        home.mkdir()
        directory=home/".config/quickvoice-community"
        path=directory/"config.json"
        if kind=="parent":
            (home/".config").symlink_to(folder.parent)
        elif kind=="folder":
            directory.parent.mkdir()
            directory.symlink_to(folder)
        else:
            directory.mkdir(parents=True)
            if kind=="link": path.symlink_to(target)
            elif kind=="hardlink": os.link(target,path)
            elif kind=="pipe": os.mkfifo(path)
            elif kind=="directory": path.mkdir()
            elif kind=="unsafe": directory.chmod(0o777)
        run(home,"reject")
        assert target.read_bytes()==baseline and target.stat().st_ino==before
        if kind=="hardlink": path.unlink()
    print("PASS config 0700/0600, atomic replacement, lock conflict, directory and file symlinks, hard link, FIFO and unsafe directory")
