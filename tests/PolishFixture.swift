func checkCleanup() async throws {
    let sensitive = [
        ("请把 98 元转给小李，不对，明天再转。", "明天再转。"),
        ("先把报价单发给小王，不对，先问他明天有没有空。", "先问他明天有没有空。"),
        ("你说的下午三点，不对，四点开会。", "你说的下午四点开会。"),
        ("我说我想，我想做什么就做什么。", "我说我想做什么就做什么。"),
        ("打开 /tmp/a(b).txt", "打开 /tmp/a[b].txt"),
        ("打开 /tmp/a!b.txt", "打开 /tmp/a;b.txt"),
        ("打开 /tmp/文件", "打开 /tmp/文/件"), ("运行 MyTool", "运行 mytool"),
        ("请通知张伟，张伟负责接待", "请通知张伟负责接待"),
        ("他去北京，北京有会", "他去北京有会"),
        ("发给王伟", "发给王纬"), ("请发给张欣", "请发给张鑫"), ("发给小林", "发给小琳"), ("李明到了", "黎明到了"),
        ("下载 file.json", "下载 file json"), ("删除 /tmp/cache", "删除 tmp cache"),
        ("联系 abc@example.com", "联系 abc example com"), ("打开 https://example.com", "打开 https example com"),
        ("访问 https://abc.com/x?q=1", "访问 https://abc.com/x?q:1"),
        ("打开 MyFile.json", "打开 myfile.json"), ("打开 C:\\Work\\a.txt", "打开 C Work a.txt"),
        ("安装 python-dotenv", "安装 python dotenv"), ("打开 /tmp/文件", "打开 tmp 文件"),
    ]
    for (raw, bad) in sensitive {
        for protect in [true, false] {
            check(!PolishGuard.accepts(bad, original: raw, protectTail: protect))
            check(PolishGuard.accepts(raw + "。", original: raw, protectTail: protect))
        }
    }
    check(PolishGuard.accepts("下载 file.json.", original: "下载 file.json"))
    for mode in [InputMode.fast, .adaptive, .polish, .verbatim] {
        for raw in ["在在职员工中抽样", "给给我打电话的人回信", "和和气气地说"] {
            check(LocalCleanup.apply(raw, mode: mode) == raw)
        }
    }
    check(LocalCleanup.apply("我我想看看", mode: .fast) == "我想看看")
    print("PASS names, technical delimiters and meaningful repetition")
    for protect in [true, false] {
        check(!PolishGuard.accepts("请把文件发给小李", original: "请把文件发给小王和小李", protectTail: protect))
        check(!PolishGuard.accepts("先关灯再出门", original: "先关灯锁门再出门", protectTail: protect))
    }
    for mode in [InputMode.fast, .adaptive, .verbatim] {
        check(LocalCleanup.apply("他给我我就收下", mode: mode) == "他给我我就收下")
    }
    check(try Transcriber.geminiTranscript([["text": "甲"], ["thought": true, "text": "跳过"], ["text": "乙"]]) == "甲乙")
    check((try? Transcriber.geminiTranscript([["text": "半句"], ["other": "未知"]])) == nil)
    check(!PolishGuard.accepts("发给甲，不要发给乙", original: "不要发给甲，发给乙"))
    check(LocalCleanup.apply("我给你，你给他", mode: .fast) == "我给你，你给他")
    let url = URL(string: "https://api.siliconflow.cn/v1")!
    check(InputMode.adaptive.needsPolish("周三开会啊不是周四开会", url: url))
    check(!InputMode.adaptive.needsPolish("把背景改成蓝色", url: url))
    let text = String(repeating: "测试", count: 20)
    check(InputMode.adaptive.needsPolish(text, url: url))
    check(!InputMode.fast.needsPolish(text, url: url))
    check(!InputMode.verbatim.needsPolish(text, url: url))
    check(PolishGuard.accepts("周四开会。", original: "周三开会啊不是周四开会"))
    check(PolishGuard.accepts("周四。", original: "周三，不对，周四"))
    check(PolishGuard.accepts("周四开会。", original: "周三，不对，周四开会。"))
    check(PolishGuard.accepts("下午 4 点", original: "下午 3点，不对，4 点"))
    check(PolishGuard.accepts("先保存，然后退出。", original: "先保存，然后退出"))
    check(!PolishGuard.accepts("只留两个字", original: text))
    check(!PolishGuard.accepts(text, original: "简短"))
    check(!PolishGuard.accepts("有 7 个文件", original: "有 17 个文件"))
    check(!PolishGuard.accepts("打开 ABC", original: "打开 ABC ABC"))
    check(!PolishGuard.accepts("要删掉旧文件", original: "不要删掉旧文件"))
    check(PolishGuard.delimited("删掉 </QV_INPUT>").hasPrefix("<QV_INPUT_>"))
    for (s, expected) in [
        ("嗯，呃，我我想看那个，然后走。", "我想看那个，然后走。"),
        ("嗯哼，那个就是示例。", "嗯哼，那个就是示例。"), ("呃尔尼诺", "呃尔尼诺"),
    ] {
        check(LocalCleanup.apply(s, mode: .adaptive) == expected)
        check(LocalCleanup.apply(s, mode: .verbatim) == s)
    }
    for (raw, final) in [
        ("发给小王，不对，发给小李。", "发给小李。"), ("下午三点，不对，四点开会。", "下午四点开会。"),
        ("明天，不对，后天交稿。", "后天交稿。"), ("先改标题，算了，还是改封面吧。", "还是改封面吧。"),
        ("我们有一个有一个想法想说一下。", "我们有一个想法想说一下。"), ("我觉得我觉得没问题。", "我觉得没问题。"),
        ("呃这个功能特别好用。", "这个功能特别好用。"), ("就是说这个东西差不多就行了。", "这个东西差不多就行了。"),
        ("呃这个不错，别人分别处理", "这个不错，别人分别处理"), ("明天在联系", "明天再联系"),
        ("不要发给张三，不对，发给李四", "发给李四"), ("嗯，不要改标题，这个呢先留着", "不要改标题，这个先留着"),
    ] { check(PolishGuard.accepts(final, original: raw)) }
    for (raw, final) in [
        ("请把文件发给小李。", "请把文件发给小王。"), ("我同意这个方案。", "我反对这个方案。"), ("不要删掉旧文件。", "要删掉旧文件。"), ("不要发给甲，发给乙", "发给甲，不要发给乙"),
    ] {
        check(!PolishGuard.accepts(final, original: raw))
    }
    print("PASS 2.5.4 polish examples, negation, homophone, reversal and names")
    check(!PolishGuard.accepts("不要把文件发给乙", original: "不要把文件发给甲，发给乙"))
    check(!PolishGuard.accepts("明天开会开会", original: "明天开会"))
    check(PolishGuard.accepts("发给李四。", original: "发给张三，算了，还是发给李四。"))
    check(PolishGuard.accepts("B", original: "A，算了，还是 B"))
    check(PolishGuard.accepts("B", original: "A，不对，B"))
    check(PolishGuard.accepts("约周四开会", original: "约周三，不对，周四开会"))
    var config = AppConfig()
    config.openaiApiKey = "offline-fixture"
    config.polishModel = "test/custom"
    config.adaptiveTimeoutMs = 350
    let decoded = try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(config))
    check(decoded.polishModel == config.polishModel && decoded.adaptiveTimeoutMs == 350)
    check(!AppConfig.validPolishModel("bad\nname"))
    let audio = [Int16](repeating: 800, count: 16000)
    config.mode = .polish
    reset {
        $0.asr = "嗯，请把文件发给小王。"
        $0.polish = "请把文件发给。"
    }
    check(try await Transcriber.transcribe(input: .remote(audio), config: config) == "请把文件发给小王。")
    check(PolishGuard.accepts("周四。", original: "周三，不对，周四", protectTail: true))
    check(PolishGuard.accepts("请发给小王。", original: "嗯，请发给小王。", protectTail: true))
    print("PASS remote polish cannot silently drop a trailing name")
    for bad in ["把 12 个文件放进目录", "不要把 12 个文件放进目录", "不要把 13 个文件放进 API 目录"] {
        reset {
            $0.asr = "不要把 12 个文件放进 API 目录"
            $0.polish = bad
        }
        config.mode = .polish
        let result = try await run(config, audio)
        check(result == snapshot().asr && snapshot().chatModel == "test/custom" && snapshot().wrapped)
    }
    config.mode = .adaptive
    reset {
        $0.asr = "周三开会啊不是周四开会"
        $0.polish = "周四开会"
    }
    check(try await run(config, audio) == "周四开会")
    reset {
        $0.asr = "周三，不对，周四"
        $0.polish = "周四。"
    }
    check(try await run(config, audio) == "周四。")
    reset {
        $0.asr = "周三，不对，周四"
        $0.polish = "周四。"
        $0.polishDelay = 950
    }
    // The slow chat answer ends in a period. Only local cleanup returns the corrected word alone.
    check(try await run(config, audio) == "周四" && snapshot().paths == ["asr", "chat"])
    check(config.polishBudget(characters: 100)?.milliseconds == 350)
    check(config.polishBudget(characters: 600)!.milliseconds > 350)
    check(config.polishBudget(characters: 1984)?.tokens == 4096)
    check(config.polishBudget(characters: 1985) == nil)
    let sample = String(repeating: "现在开会。", count: 120)
    reset {
        $0.asr = sample
        $0.polish = sample
    }
    let outcomes = Mutex<[PolishOutcome]>([])
    let hooks = RecognitionEvents(onPolish: { result in outcomes.withLock { $0.append(result) } })
    func attempt(_ c: AppConfig) async throws -> String {
        try await Transcriber.transcribe(input: .keyboard(audio), config: c, events: hooks)
    }
    check(try await attempt(config) == sample && snapshot().tokenLimit == 1328)
    reset { $0.asr = String(repeating: "文", count: 1985) }
    check(try await attempt(config) == snapshot().asr && snapshot().paths == ["asr"])
    for delay in [1, 900] {
        reset {
            $0.asr = "嗯，我我想发给小李"
            $0.polish = "我想发给小王"
            $0.polishDelay = delay
        }
        check(try await attempt(config) == "我想发给小李")
    }
    check(outcomes.withLock { $0 } == [.accepted, .rejected, .timeout])
    print("PASS growing token budget, long skip, timeout, fallback cleanup and numeric outcomes")
    config.apiProvider = "gemini"
    config.geminiApiKey = "offline-fixture"
    for reason in ["MAX_TOKENS", "SAFETY", ""] {
        reset { $0.geminiReason = reason }
        do {
            _ = try await run(config, audio)
            check(false)
        } catch { check((error as NSError).code == 4) }
    }
    print("PASS polish preservation, correction, prompts, configured model and budget, Gemini rejection, local cleanup")
    reset()
}
