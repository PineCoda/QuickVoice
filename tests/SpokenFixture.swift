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
    let qualifiers = [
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
                    var events = RecognitionEvents(onOriginal: { value, _ in
                        originals.withLock { $0.append(value) }
                        return true
                    })
                    config.apiProvider = provider
                    if provider == "extension" {
                        events.custom = ExtensionService(name: "Offline") { SpokenProbe(text: raw) }
                    }
                    let result = try await Transcriber.transcribe(input: input, config: config, events: events)
                    check(result == expected && originals.withLock { $0 } == [raw])
                    let chat = mode.needsPolish(raw, url: URL(string: config.openaiBaseURL)!)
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
    check(quoted == snapshot().polish && outcomes.withLock { $0 } == [.accepted, .rejected, .accepted])
    print("PASS spoken finalization, both inputs, original once, vocabulary once, cloud request counts and recipient")
    reset()
}
