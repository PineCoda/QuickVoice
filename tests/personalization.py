from pathlib import Path
import tempfile,subprocess
root=Path(__file__).resolve().parent.parent
from fixtures import module
vocab=module("CommunityDirectory") + "\n" + module("Vocabulary")
study=(root/'src/Study.swift').read_text()
anchor=study[study.index("struct InsertionAnchor"):study.index("// All AX")]
cases=r'''
func expect(_ v: Bool, _ name: String, _ line: Int = #line) {
    if !v { print("FAIL",name,line); exit(1) }
}
func edit(_ a:String,_ b:String,_ whole:Bool=false) -> TermEdit? {
    let changes = LearningEdit.extract(a,b,selected:whole ? [0..<a.utf16.count] : [])
    return changes.count == 1 ? changes[0].pair : nil
}
let ai=VocabStore.fromText("chat gpt => 我的GPT\n甲词 => 乙词\n乙词 => 丙词\ncodex => Codex Pro\n")
expect(ai.applyDirectReplacements("请用chat gpt问codex和claude code。") == "请用我的GPT问Codex Pro和Claude Code。","manual overrides")
expect(ai.applyDirectReplacements("甲词") == "乙词","nonchaining")
let v=VocabStore.fromText("")
for path in ["docs/项目api说明.md","https://example.org/?q=api","json+tag@example.org","package.json","docs/api/index","https://github.com/openai/codex","python-dotenv",
             "json@example.org","a@python","json.md","api.2","a-python","C:\\python\\api","python\\foo"] {
    expect(v.applyDirectReplacements(path)==path,"protected "+path)
}
expect(v.applyDirectReplacements("返回 json. 然后用 python。")=="返回 JSON. 然后用 Python。","sentence")
expect(VocabStore.fromText("json => 格式").applyDirectReplacements("package.json")=="package.格式","manual path")

let g = VocabStore.fromText("示列一 => 示例一\n示列二 => 示例二\n")
expect(g.applyDirectReplacements("示列一和示列二") == "示例一和示例二", "manual phonetic mapping")
expect(v.applyDirectReplacements("示列一") == "示列一", "no personal aliases")
let l = TermEdit(source:"测试甲",target:"测试乙")
expect(v.localHints(learned:[l]).contains(l.target),"local-only personalization")

let pairs=[
("chat gpt、code x、claude code","ChatGPT、Codex、Claude Code"),
("gemini open ai","Gemini OpenAI"),
("请打开quick voice和sense voice small。","请打开QuickVoice和SenseVoiceSmall。"),
("notcodex codexx codex_api standaloneAI cloud code","notcodex codexx codex_api standaloneAI cloud code"),
("qwen 3 asr和deep seek","Qwen3-ASR和DeepSeek"),
("M C P 和 A P I","MCP 和 API"),
("git hub、claudecode、x code","GitHub、Claude Code、Xcode")]
for (a,b) in pairs { expect(v.applyDirectReplacements(a)==b,a) }
let pair=TermEdit(source:"蓝皮",target:"蓝瓶")
expect(edit("请换成蓝皮","请换成蓝瓶")==pair,"single Han expanded")
expect(edit("请打开Clade","请打开Claude")==TermEdit(source:"Clade",target:"Claude"),"latin insertion")
expect(edit("我用🐈云猫写字","我用🐈云喵写字") != nil,"emoji prefix")
expect(!TermEdit(source:"公式",target:"公示").canPromote,"homophone term")
let homophone = TermEdit(source:"我在做",target:"我再做")
expect(edit("我在做","我再做")==nil && !homophone.canPromote,"contextual homophone")
expect(VocabStore.fromText("",learned:[homophone]).applyDirectReplacements("我在做饭")=="我在做饭","legacy protection")
expect(VocabStore.fromText("我在做 => 我再做").applyDirectReplacements("我在做")=="我再做","manual opt-in")
expect(edit("请用Claude处理","请用Claude处理吧")==nil,"append")
expect(edit("这一条","")==nil,"clear")
expect(edit("请把密码蓝皮改掉","请把密码蓝瓶改掉")==nil,"sensitive")
expect(edit("把文件发给ab@example.org","把文件发给cd@example.org")==nil,"email")
expect(edit("二号地址A234","二号地址B987")==nil,"number")
expect(edit("原先的名字","完全不同")==nil,"wholesale")
expect(edit("打开工具","打开工具")==nil,"undo")
expect(edit("我们明天去，上次已经说过了","我们后天去，上次已经看过了")==nil,"multi edit")
expect(edit("你好！","你好。")==nil,"punctuation")
let a=InsertionAnchor(selection:CFRange(location:4,length:2),total:12,inserted:6)!
expect(a.region(total:16,caret:CFRange(location:10,length:0),verified:false)?.length==6,"anchor")
expect(a.region(total:17,caret:CFRange(location:10,length:0),verified:false)==nil,"unconfirmed")
expect(a.region(total:16,caret:CFRange(location:3,length:1),verified:true)==nil,"outside")
expect(a.region(total:52,caret:CFRange(location:10,length:0),verified:true)==nil,"oversize")
let folder=URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
let storage=PersonalLexicon(folder:folder)
let file=folder.appendingPathComponent("personal-corrections-v2.json")
let first=UUID()
expect(storage.record(pair,session:first) == .counted,"first record")
expect(storage.record(pair,session:first) == .ignored,"double")
expect(storage.record(pair,session:UUID()) == .counted,"second")
let pending=try String(contentsOf:file,encoding:.utf8)
expect(!pending.contains(pair.source) && !pending.contains(pair.target) && storage.active.isEmpty,"no pending content")
let other=PersonalLexicon(folder:folder)
expect(other.record(pair,session:UUID()) == .promoted && other.active==[pair],"third")
let mode=(try FileManager.default.attributesOfItem(atPath:file.path)[.posixPermissions] as! NSNumber).intValue
expect(mode==0o600,"private file")
let active=VocabStore.fromText("",learned:other.active)
expect(active.applyDirectReplacements("蓝皮")==pair.target,"learned offline only")
expect(VocabStore.fromText("蓝皮 => 手动",learned:other.active).applyDirectReplacements("蓝皮")=="手动","manual wins")
expect(other.remove(pair) && other.active.isEmpty,"remove")
expect(other.record(pair,session:UUID()) == .counted && other.active.isEmpty,"must relearn")
var conflict=LearningData()
let opposite=TermEdit(source:"蓝皮",target:"蓝屏")
for (value,count) in zip([pair,pair,opposite,pair,pair],[1,2,1,1,2]) { expect(conflict.record(value,at:Date()) == count,"no oscillation") }
expect(conflict.active.isEmpty,"no conflict")
try "bad".write(to:file,atomically:true,encoding:.utf8)
expect(other.record(pair,session:UUID()) == .failed,"bad file")
expect(try String(contentsOf:file,encoding:.utf8)=="bad","bad file preserved")
let sym=folder.appendingPathComponent("sym")
try FileManager.default.createDirectory(at:sym,withIntermediateDirectories:false)
try FileManager.default.createSymbolicLink(at:sym.appendingPathComponent(file.lastPathComponent),withDestinationURL:file)
expect(PersonalLexicon(folder:sym).record(pair,session:UUID()) == .failed,"symlink")
print("PASS builtins",AITerms.hints.count,"spellings",AITerms.groups.flatMap{$0}.count,"manual preference, privacy, edits, repeated sessions, disk readback, removal, conflicts and failures")
'''
with tempfile.TemporaryDirectory() as tmp:
    path=Path(tmp)
    text='import Foundation\nimport Cocoa\nimport Synchronization\n'+vocab+'\n'+anchor+'\n'+cases
    (path/'main.swift').write_text(text.replace('FileManager.default.homeDirectoryForCurrentUser','URL(fileURLWithPath:FileManager.default.currentDirectoryPath)'))
    for name in ['Correction.swift','LearningEdits.swift','Product.swift']:
        (path/name).write_text((root/'src'/name).read_text().replace('FileManager.default.homeDirectoryForCurrentUser','URL(fileURLWithPath:FileManager.default.currentDirectoryPath)'))
    subprocess.run(['swiftc','-O','-swift-version','6','-warnings-as-errors','main.swift','Correction.swift','LearningEdits.swift','Product.swift','-o','check'],cwd=tmp,check=True)
    subprocess.run(['./check'],cwd=tmp,check=True)
