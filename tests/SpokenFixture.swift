import Foundation
import Synchronization

private struct SpokenProbe: WAVRecognizer {
    let text: String
    func recognize(wav: Data, hints: [String]) async throws -> String { text }
}

func checkSpoken() async throws {
    let suite = try String(contentsOfFile: "spoken.txt", encoding: .utf8)
    var counts: [String: Int] = [:]
    SpeechEdits.warmUp()
    for line in suite.split(separator: "\n") {
        let row = line.components(separatedBy: "|")
        check(row.count == (row.first == "保护" ? 2 : 3))
        counts[row[0], default: 0] += 1
        let raw = row[1]
        for mode in InputMode.allCases {
            let expected = mode == .verbatim || row[0] == "保护" ? raw : row[2]
            let result = LocalCleanup.apply(raw, mode: mode)
            check(result == expected && LocalCleanup.apply(result, mode: mode) == result)
        }
    }
    check(counts == ["保护": 206, "改口": 64, "重复": 42, "停顿": 25])
    let long = String(repeating: "语音输入", count: 400) + "我想，我想先看一下。"
    check(LocalCleanup.apply(long, mode: .adaptive) == long)
    print("PASS 337 spoken cases × all four modes, protected text, idempotence and bounded input")

    let pairs = [
        ("我、我、我想看一下", "我想看一下"),
        ("我想，我想先看一下", "我想先看一下"),
        ("我觉得，呃，这个方案可以", "我觉得这个方案可以"),
        ("明天下午三点，不对，四点发给小王", "明天下午四点发给小王"),
        ("明天下午三点。不对，四点发给小王。", "明天下午四点发给小王。"),
        ("明天下午三点，不对。四点发给小王。", "明天下午四点发给小王。"),
        ("我想，我想先看一下甲词。", "我想先看一下乙词。"),
    ]
    for text in [
        "你说的下午三点，不对，四点开会。", "你说的下午三点。不对，四点开会。",
        "他写的下午三点，不对，四点开会。", "你写的周三不对，周四开会的是另一个小组。",
        "他说的周三不对，周四开会的是李老师。", "我以为下午三点，不对，四点开会。",
        "据说下午三点，不对，四点开会。", "明天下午三点，不对，四点开会的是另一组。",
        "你先打开这个文件，这个文件是上次的。", "我们在讨论这个方案，这个方案是小李写的。",
        "你帮我看看这个文件，这个文件是昨天写的。", "那个，我想留着。", "这个送人。那个，我想留着。",
        "那个，我想退掉，这个我要。", "那个，我想换。", "那个，我想卖给他。",
        "请检查一下，检查一下这个文件的结果就知道了。", "我说我想，我想做什么就做什么。",
    ] {
        for mode in InputMode.allCases { check(LocalCleanup.apply(text, mode: mode) == text) }
    }
    let qualifiers = [
        ("呃，那个，我想退掉，这个我要。", "那个，我想退掉，这个我要。"),
        ("嗯，那个，我想留着。", "嗯，那个，我想留着。"),
        ("明天下午三点，不对，四点开会，十分钟后出发。", "明天下午四点开会，十分钟后出发。"),
        ("大后天，不对，后天开会。", "后天开会。"),
        ("大前天，不对，昨天开会。", "昨天开会。"),
        ("下个星期三，不对，下周四开会。", "下周四开会。"),
        ("上个礼拜五，不对，这个星期一开会。", "这个星期一开会。"),
        ("下下个星期三，不对，下周五开会。", "下周五开会。"),
        ("下个星期三，不对，星期四开会。", "下个星期四开会。"),
        ("大大后天，不对，后天开会。", "大大后天，不对，后天开会。"),
        ("下下下个星期三，不对，下周四开会。", "下下下个星期三，不对，下周四开会。"),
        ("我们约下周三，不对，周四开会。", "我们约下周四开会。"),
        ("别约大后天，不对，后天开会。", "别约大后天，不对，后天开会。"),
        ("下下周三，不对，这周五开会。", "这周五开会。"),
        ("上上周三，不对，周五开会。", "上上周五开会。"),
        ("下周三，不对，下下周五开会。", "下下周五开会。"),
        ("周三，不对，下下周五开会。", "下下周五开会。"),
        ("明天上午九点，不对，14:30开会。", "明天14:30开会。"),
        ("明天上午九点。不对，14:30开会。", "明天14:30开会。"),
        ("早上九点，不对。十四点见面。", "十四点见面。"),
        ("定在九点，不对。14:30开会。", "定在14:30开会。"),
        ("给我一把，把那把给他。", "给我一把，把那把给他。"),
        ("给我两把，把这个也给他。", "给我两把，把这个也给他。"),
        ("拿 3 把，把这些都交给他。", "拿 3 把，把这些都交给他。"),
    ]
    for (raw, final) in qualifiers {
        for mode in InputMode.allCases {
            check(LocalCleanup.apply(raw, mode: mode) == (mode == .verbatim ? raw : final))
        }
    }
    print("PASS relative weeks, explicit 24-hour corrections, sentence boundaries and classifiers")
    let pcm = [Int16](repeating: 800, count: 16000)
    var config = AppConfig()
    config.openaiApiKey = "offline-fixture"
    config.geminiApiKey = "offline-fixture"
    config.apiProvider = "openai"
    config.mode = .adaptive
    for (raw, wantsChat) in [
        ("我、我、我想先看一下。", false),
        ("我觉得，呃，这个方案可以。", false),
        ("我想，我想先看一下。", false),
        ("临时方案是明天。", false),
        ("我想，我想先看一下。请先确认细节。", true),
        ("我想，我想把文件发给小王。", true),
        ("先等一下，我想，我想看 12 个文件。", true),
        ("你先，呃，别动我的文件。", true),
        ("呃，周一通知小王。", true),
        ("呃，带一份合同。", true),
        ("呃，联系同事。", true),
        ("那个，我想退掉，这个我要。", true),
        ("呃，那个，我想退掉，这个我要。", true),
        ("嗯，那个，我想留着。", true),
        ("呃，抄送小王，改发小李。", true),
        ("呃，邮件先发小王，改发小张。", true),
        ("呃，保存文档，再打开。", true),
        ("我想，我想用甲词。", true),
        ("明天下午三点，不对，四点发给小王。", true),
        ("请保留原话，我想，我想先看一下。", false),
        ("嗯，就这么办。", true),
        ("我想，我想" + String(repeating: "将完整的内容准确说清楚", count: 5), true),
    ] {
        reset {
            $0.asr = raw
            $0.polish = raw
        }
        let start = DispatchTime.now().uptimeNanoseconds
        let callbacks = Mutex<[Bool]>([])
        let statuses = Mutex<[PolishOutcome]>([])
        let hooks = RecognitionEvents(
            onPolish: { event in statuses.withLock { $0.append(event) } },
            onOriginal: { value, polishing, recognizedAt in
                check(recognizedAt >= start && recognizedAt <= DispatchTime.now().uptimeNanoseconds)
                check(value == raw)
                callbacks.withLock { $0.append(polishing) }
                return true
            })
        let output = try await Transcriber.transcribe(input: .remote(pcm), config: config, events: hooks)
        check(callbacks.withLock { $0 } == [wantsChat])
        check(snapshot().paths == (wantsChat ? ["asr", "chat"] : ["asr"]))
        check(statuses.withLock { $0.count } == (wantsChat ? 1 : 0))
        check(output == VocabStore.load().applyDirectReplacements(LocalCleanup.apply(raw, mode: .adaptive)))
    }
    print("PASS short local edits, no phantom chat/outcomes, protected routes and raw callback")
    for (raw, final) in pairs {
        for input in [VoiceInput.keyboard(pcm), .remote(pcm)] {
            for mode in InputMode.allCases {
                config.mode = mode
                let expected = mode == .verbatim ? raw.replacingOccurrences(of: "甲词", with: "乙词") : final
                for provider in ["openai", "gemini", "extension"] {
                    reset {
                        $0.asr = raw
                        $0.polish = "不应出现的额外内容"
                    }
                    let originals = Mutex<[String]>([])
                    var events = RecognitionEvents(onOriginal: { value, _, _ in
                        originals.withLock { $0.append(value) }
                        return true
                    })
                    config.apiProvider = provider
                    if provider == "extension" {
                        events.custom = ExtensionService(name: "Offline") { SpokenProbe(text: raw) }
                    }
                    let result = try await Transcriber.transcribe(input: input, config: config, events: events)
                    check(result == expected && originals.withLock { $0 } == [raw])
                    let simple = ["我、我、我想看一下", "我想，我想先看一下", "我觉得，呃，这个方案可以"].contains(raw)
                    let chat = mode == .polish || (mode == .adaptive && !simple)
                    let paths =
                        provider == "extension"
                        ? [] : provider == "gemini" ? ["gemini"] : chat ? ["asr", "chat"] : ["asr"]
                    check(snapshot().paths == paths)
                }
            }
        }
    }
    config.apiProvider = "openai"
    config.mode = .polish
    let outcomes = Mutex<[PolishOutcome]>([])
    let events = RecognitionEvents(onPolish: { value in outcomes.withLock { $0.append(value) } })
    reset {
        $0.asr = "我想，我想先看一下甲词"
        $0.polish = $0.asr + "。"
    }
    let accepted = try await Transcriber.transcribe(input: .remote(pcm), config: config, events: events)
    check(accepted == "我想先看一下乙词。" && outcomes.withLock { $0 } == [.accepted])
    reset {
        $0.asr = "明天下午三点，不对，四点发给小王"
        $0.polish = "明天下午四点"
    }
    let rejected = try await Transcriber.transcribe(input: .remote(pcm), config: config, events: events)
    check(rejected == "明天下午四点发给小王" && outcomes.withLock { $0 } == [.accepted, .rejected])
    check(snapshot().paths == ["asr", "chat"])
    reset {
        $0.asr = "他说：“我们，我们先试试。”"
        $0.polish = "他说：我们，我们先试试。"
    }
    let quoted = try await Transcriber.transcribe(input: .keyboard(pcm), config: config, events: events)
    check(quoted == "他说：“我们，我们先试试。”" && snapshot().paths == ["asr"])
    for (raw, bad) in [
        ("这句要保留，我我我真的很喜欢你。", "这句要保留，我真的很喜欢你。"),
        ("请逐字记录：明天下午三点，不对，四点开会。", "请逐字记录：明天下午四点开会。"),
        ("请保留原话：“周三，不对，周四开会。”", "请保留原话：“周四开会。”"),
        ("请保留原话，我想，我想先看一下。", "请保留原话，我想先看一下。"),
        ("请逐字记录，不要发给甲，不对，发给乙。", "请逐字记录，发给乙。"),
        ("把这句话原样写下来，我不同意，不对，我同意。", "把这句话原样写下来，我同意。"),
        ("请保留原话，今天发给甲，不对，明天发给乙。", "请保留原话，明天发给乙。"),
        ("她说'我想，我想先看一下'。", "她说我想先看一下。"),
    ] {
        check(!PolishGuard.accepts(bad, original: raw))
        for mode in InputMode.allCases {
            config.mode = mode
            for input in [VoiceInput.keyboard(pcm), .remote(pcm)] {
                reset {
                    $0.asr = raw
                    $0.polish = bad
                }
                let kept = try await Transcriber.transcribe(input: input, config: config, events: events)
                check(kept == raw && snapshot().paths == ["asr"])
            }
        }
    }
    check(outcomes.withLock { $0 } == [.accepted, .rejected])
    print("PASS verbatim instructions, quoted speech, reported statements, no extra chat or outcome")
    print("PASS spoken finalization, both inputs, original once, vocabulary once, cloud request counts and recipient")
    reset()
}
