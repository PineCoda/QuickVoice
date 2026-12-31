"""Offline hot-path measurement and correctness tests for the per-file vocabulary cache."""
import subprocess, tempfile
from pathlib import Path
from fixtures import build_tag
tests = Path(__file__).resolve().parent
def run(file, name):
    code = (file.parent / "Vocabulary.swift").read_text()
    code=code.replace('FileManager.default.homeDirectoryForCurrentUser','URL(fileURLWithPath:FileManager.default.currentDirectoryPath)')
    code+=r'''
func ticks() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
precondition(VocabStore.ensureDefaultFile())
for count in [15, 150, 600] {
    let text = (0..<count).map { "测试词\($0)条 => 校正\($0)项" }.joined(separator:"\n") + "\ntest => OK\nOK => next\nv1.2 => 版本\nC++ => CPP\n"
    try text.write(to:VocabStore.vocabURL,atomically:true,encoding:.utf8)
    let input="测试词7条 test OK v1.2.0 v1.2 C++Builder C++ not_test testing"
    let expected="校正7项 OK next v1.2.0 版本 C++Builder CPP not_test testing"
    let t0=ticks()
    precondition(VocabStore.load().applyDirectReplacements(input) == expected)
    let first=Double(ticks()-t0)/1e6
    var times=[Double]()
    for _ in 0..<81 {
        let start=ticks()
        let result=VocabStore.load().applyDirectReplacements(input)
        times.append(Double(ticks()-start)/1e6)
        precondition(result == expected)
    }
    let sorted=times.sorted()
    print(CommandLine.arguments[1],"rules",count+4,"runs",times.count,"coldMs",first,"p50Ms",sorted[40],"p95Ms",sorted[76])
    try text.replacingOccurrences(of:"校正",with:"更新").write(to:VocabStore.vocabURL,atomically:true,encoding:.utf8)
    precondition(VocabStore.load().applyDirectReplacements(input) == expected.replacingOccurrences(of:"校正",with:"更新"))
}
let fm = FileManager.default
let dir = CommunityDirectory.url.deletingLastPathComponent()
let moved = dir.deletingLastPathComponent().appendingPathComponent("moved")
try fm.moveItem(at: dir, to: moved)
try fm.createSymbolicLink(at: dir, withDestinationURL: moved)
precondition(!VocabStore.ensureDefaultFile())
precondition(!PersonalLexicon.shared.reload())
precondition(PersonalLexicon.shared.record(TermEdit(source:"蓝皮",target:"蓝瓶"),session:UUID()) == .failed)
precondition(VocabStore.load().applyDirectReplacements("测试词7条") == "测试词7条")
print("PASS redirected vocabulary and learning directory rejected")
'''
    with tempfile.TemporaryDirectory() as tmp:
        (Path(tmp)/"main.swift").write_text(code)
        extras=[]
        for part in ["Product.swift","Correction.swift","CommunityDirectory.swift"]:
            text=(file.parent/part).read_text().replace("FileManager.default.homeDirectoryForCurrentUser","URL(fileURLWithPath: FileManager.default.currentDirectoryPath)")
            (Path(tmp)/part).write_text(text)
            extras.append(part)
        subprocess.run(["swiftc","-O","-swift-version","6","-warnings-as-errors","main.swift",*extras,"-o","check"],check=True,cwd=tmp)
        subprocess.run(["./check",name],check=True,cwd=tmp)
run(tests.parent/'src/main.swift',build_tag())
