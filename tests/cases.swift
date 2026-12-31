func run(_ cfg: AppConfig, _ samples: [Int16]) async throws -> String {
    return try await Transcriber.transcribe(input: .keyboard(samples), config: cfg)
}
func exercise() async throws {
    var cfg = AppConfig()
    cfg.openaiApiKey = "offline-fixture"
    check(VocabStore.ensureDefaultFile())
    try
        "LOCAL_ONLY_CANARY\nLOCAL_ONLY_CANARY_ERROR => LOCAL_ONLY_CANARY_FIX\n甲词 => 乙词\n乙词 => 丙词\nthe => THE\nv1.2 => V12\n"
        .write(
            to: VocabStore.vocabURL, atomically: true, encoding: .utf8)
    try await checkCleanup()
    try await checkSpoken()
    let silence = [Int16](repeating: 0, count: 16000)
    let speech = (0..<32000).map { Int16($0 % 2 == 0 ? 6400 : -6400) }
    let short = silence + speech + silence
    let long = silence + Array(repeating: speech, count: 8).flatMap { $0 } + silence
    let tag = CommandLine.arguments[1] + "-cloud"
    let term = TermEdit(source: "益菌", target: "义军")
    let store = PersonalLexicon.shared
    check(store.recordBatch([term, term, term]).event == .promoted)
    for sample in [VoiceInput.remote(short), .keyboard(short)] {
        var local = cfg
        local.mode = .fast
        reset { $0.asr = "北宋的益菌出征。益菌感染。" }
        let result = try await Transcriber.transcribe(
            input: sample, config: local, events: RecognitionEvents(toolHints: true))
        check(result == "北宋的义军出征。益菌感染。")
        check(snapshot().paths == ["asr"] && !snapshot().privateHint)
    }
    check(store.remove(term))
    print("PASS remote and keyboard use the local context rule, one mock ASR each and no personal hints")
    let expected = ["asr"]
    for (i, audio) in [short, short, short, long, long, long].enumerated() {
        reset {
            $0.asrDelay = 347
            $0.polishDelay = 1015
        }
        let start = DispatchTime.now().uptimeNanoseconds
        let got = try await run(cfg, audio)
        let duration = ms(start)
        let v = snapshot()
        print(
            tag, "sample", i, "seconds", audio.count / 16000, "ms", duration, "multipartBytes", v.bytes, "requests",
            v.paths)
        check(got == v.asr && v.paths == expected && v.prompt)
        check(v.bytes == audio.count * 2 + 661 - 46400)
    }

    let url = URL(string: "https://api.siliconflow.cn/v1")!
    let dec = JSONDecoder()
    check(try dec.decode(AppConfig.self, from: Data("{}".utf8)).mode == .adaptive)
    check(try dec.decode(AppConfig.self, from: Data(#"{"removeFillers":false}"#.utf8)).mode == .verbatim)
    for mode in InputMode.allCases {
        var config = AppConfig()
        config.mode = mode
        let copy = try dec.decode(AppConfig.self, from: JSONEncoder().encode(config))
        check(copy.mode == mode && copy.removeFillers == (mode != .verbatim))
    }
    for s in ["明天下午三点开会。", "这个项目明天交付。", "请打开 QuickVoice。", "第一个版本叫 v1.2.0。", "不要删除这句话。"] {
        check(!InputMode.adaptive.needsPolish(s, url: url))
    }
    for s in ["呃，明天下午三点。", "没有没有，我明天去。", "我觉得，我觉得可以。", "周三，不对，周四。", "在在你那里吗？"] {
        check(InputMode.adaptive.needsPolish(s, url: url))
    }
    check(!InputMode.polish.needsPolish("很短", url: url))
    check(!InputMode.adaptive.needsPolish("呃，明天下午三点。", url: URL(string: "https://other.invalid/siliconflow.cn")!))
    check(VocabStore.load().applyDirectReplacements("甲词 theme the v1.2 v1.2.0") == "乙词 theme THE V12 v1.2.0")
    let faint = [Int16](repeating: 15, count: 6400)
    let voiced = faint + speech + silence + speech + faint
    let padded = silence + voiced + silence
    let trimmed = ADPCMDecoder.trimSilence(padded, thresholdCeiling: 12)
    check(trimmed == Array(silence.prefix(4800)) + voiced + Array(silence.prefix(4000)))
    check(try VoiceInput.keyboard(padded).prepare() == ADPCMDecoder.makeWAV(samples: trimmed))
    check(try VoiceInput.keyboard(speech).prepare() == ADPCMDecoder.makeWAV(samples: speech))
    let bleSoft = [Int16](repeating: 80, count: 6400)
    let bleInput = silence + bleSoft + speech + silence
    let bleExpected = Array(silence.prefix(4800)) + bleSoft + speech + Array(silence.prefix(4000))
    check(try VoiceInput.remote(bleInput).prepare() == ADPCMDecoder.makeWAV(samples: bleExpected))
    check(ADPCMDecoder.trimSilence(silence) == silence)
    check(ADPCMDecoder.trimSilence([Int16.min]) == [Int16.min])
    reset {
        $0.asr = "嗯，甲词发给我"
        $0.polish = "<think>隐藏</think>甲词发给我"
    }
    let clean = try await run(cfg, short)
    check(clean == "乙词发给我" && snapshot().paths == ["asr", "chat"])
    reset {
        $0.asr = "呃，甲词发给我"
        $0.polish = "甲词发给我。"
    }
    check(try await run(cfg, short) == "乙词发给我。")
    reset {
        $0.asr = "没有没有，甲词"
        $0.polish = "<think>隐藏"
    }
    check(try await run(cfg, short) == "没有没有，乙词")
    reset {
        $0.asr = "呃，甲词发给我"
        $0.polishStatus = 503
    }
    check(try await run(cfg, short) == "乙词发给我")
    reset {
        $0.asr = "呃，甲词发给我"
        $0.reason = "length"
    }
    check(try await run(cfg, short) == "乙词发给我")
    reset {
        $0.asr = "呃，甲词发给我"
        $0.polishDelay = 2500
    }
    let t = DispatchTime.now().uptimeNanoseconds
    check(try await run(cfg, short) == "乙词发给我")
    print("adaptive timeout ms", ms(t))
    check(ms(t) >= 1150 && ms(t) < 1900)
    cfg.mode = .fast
    reset { $0.asr = "呃，甲词发给我" }
    check(try await run(cfg, short) == "乙词发给我" && snapshot().paths == ["asr"] && snapshot().prompt)
    cfg.mode = .verbatim
    reset { $0.asr = "呃，甲词发给我" }
    check(try await run(cfg, short) == "呃，乙词发给我" && snapshot().paths == ["asr"] && !snapshot().prompt)
    cfg.mode = .polish
    reset {
        $0.asr = "今天中午开会"
        $0.polish = "<think>隐藏</think>今天中午开会。"
    }
    check(try await run(cfg, short) == "今天中午开会。" && snapshot().paths == ["asr", "chat"])
    let variants = [
        (#"<think id="1">隐藏</think>正文"#, "正文"),
        ("<THINK  >隐藏\n第二行</think >正文", "正文"),
        ("前文<think a='>'>隐藏<think>隐藏</think>隐藏</think>正文", "前文正文"),
        ("<think/>正文<think />", "正文"),
        ("< think id='1'>隐藏< / think >正文", "正文"),
        ("<think id='x'>隐藏", "请把明天的会议安排发给我。"),
        ("<thinking>正文</thinking>、<think-aloud>", "<thinking>正文</thinking>、<think-aloud>"),
        ("语音🎙️<think>隐藏</think><think x='y'>隐藏</think>正文", "语音🎙️正文"),
    ]
    for (input, expected) in variants {
        let stripped = Transcriber.stripThinkTags(input)
        check(stripped.isEmpty ? expected == CaseState().asr : stripped == expected)
        reset {
            $0.asr = expected.count < 4 ? expected + "。。" : expected
            $0.polish = input
        }
        check(try await run(cfg, short) == expected && snapshot().paths == ["asr", "chat"])
    }
    print("PASS think variants, whitespace, nesting, literal names, emoji and unclosed fallback")
    reset { $0.status = 429 }
    do {
        _ = try await run(cfg, short)
        check(false)
    } catch { check((error as NSError).code == 429 && snapshot().paths == ["asr"]) }
    reset { $0.asrDelay = 2000 }
    let stale = Task { [cfg] in try await run(cfg, short) }
    try await Task.sleep(for: .milliseconds(80))
    stale.cancel()
    do {
        _ = try await stale.value
        check(false)
    } catch { check(snapshot().paths == ["asr"]) }
    reset { $0.polishDelay = 2500 }
    let staleChat = Task { [cfg] in try await run(cfg, short) }
    try await Task.sleep(for: .milliseconds(100))
    staleChat.cancel()
    do {
        _ = try await staleChat.value
        check(false)
    } catch { check(snapshot().paths == ["asr", "chat"]) }
    reset()
    cfg.openaiBaseURL = "https://other.invalid/v1"
    check(
        try await Transcriber.transcribe(input: .remote(short), config: cfg) == snapshot().asr
            && snapshot().paths == ["asr"])
    reset()
    cfg.apiProvider = "unknown"
    check(cfg.activeApiKey().isEmpty)
    let unknown = try JSONEncoder().encode(cfg)
    check((try? JSONDecoder().decode(AppConfig.self, from: unknown)) == nil)
    do {
        _ = try await run(cfg, short)
        check(false)
    } catch { check(snapshot().paths.isEmpty) }
    print("PASS unknown provider rejected before network")
    cfg.apiProvider = "gemini"
    cfg.geminiApiKey = "offline-fixture"
    for mode in [InputMode.fast, .adaptive, .polish, .verbatim] {
        reset()
        cfg.mode = mode
        _ = try await run(cfg, short)
        check(snapshot().paths == ["gemini"] && snapshot().geminiPolish == (mode == .adaptive || mode == .polish))
    }
    reset()
    check(try await run(cfg, short) == snapshot().asr && snapshot().paths == ["gemini"])
    reset()
    do {
        _ = try await run(cfg, [0, 1])
        check(false)
    } catch { check((error as NSError).code == 2 && snapshot().paths.isEmpty) }
    print(
        "PASS modes, migration, vocabulary, boundaries, soft speech, WAV, timeout, fallbacks, HTTP, cancellation, BLE input and Gemini"
    )

}
struct DemoAdapter: WAVRecognizer {
    func recognize(wav: Data, hints: [String]) async throws -> String {
        check(wav.starts(with: Data("RIFF".utf8)))
        check(hints == PublicSpelling.tools && !hints.contains("甲词"))
        return "  甲词  "
    }
}

@MainActor
func extensions() async throws {
    let input = VoiceInput.remote([Int16](repeating: 2400, count: 16000))
    var config = AppConfig()
    let ledger = RecentTranscripts()
    ledger.begin(1)
    let hooks = RecognitionEvents(
        allowRequest: { ledger.startRequest(1) },
        onOriginal: { text, polish, _ in
            check(text == "甲词" && !polish)
            return ledger.capture(text, for: 1)
        },
        toolHints: true, custom: ExtensionService(name: "Demo") { DemoAdapter() })
    reset()
    check(try await Transcriber.transcribe(input: input, config: config, events: hooks) == "乙词")
    check(snapshot().paths.isEmpty)
    check(ledger.finish(1) && !ledger.finish(1))

    config.openaiApiKey = "offline-fixture"
    config.mode = .polish
    reset { $0.asr = "嗯，甲词发给我" }
    let stale = RecognitionEvents(
        onOriginal: { text, polish, _ in
            check(polish && text == "嗯，甲词发给我" && snapshot().paths == ["asr"])
            return false
        }, toolHints: true)
    do {
        _ = try await Transcriber.transcribe(input: input, config: config, events: stale)
        check(false)
    } catch is CancellationError {}
    check(snapshot().paths == ["asr"] && snapshot().publicHint && !snapshot().privateHint)
    reset()
    let revoked = RecognitionEvents(allowRequest: { false })
    do {
        _ = try await Transcriber.transcribe(input: input, config: config, events: revoked)
        check(false)
    } catch is CancellationError {}
    check(snapshot().paths.isEmpty)
    config.mode = .fast
    reset()
    _ = try await Transcriber.transcribe(input: input, config: config)
    check(!snapshot().publicHint && !snapshot().privateHint)
    config.mode = .verbatim
    reset()
    _ = try await Transcriber.transcribe(input: input, config: config, events: RecognitionEvents(toolHints: true))
    check(!snapshot().prompt)
    print("PASS extension, fixed hints, raw before postprocessing, stop after revoke and no private ASR hints")
}

try await exercise()
try await extensions()
