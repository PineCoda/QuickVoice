extension ADPCMDecoder {
    static func encodeFixture(_ samples: [Int16]) -> [UInt8] {
        var p = 0
        var i = 0
        func nibble(_ x: Int) -> UInt8 {
            let step = stepTable[i]
            let sign = x < p ? 8 : 0
            var residual = abs(x - p)
            var n = sign
            var diff = step >> 3
            for k in 0...2 {
                let v = step >> k
                if residual >= v {
                    n |= 4 >> k
                    residual -= v
                    diff += v
                }
            }
            p = max(-32768, min(32767, p + (sign == 0 ? diff : -diff)))
            i = min(88, max(0, i + indexTable[n]))
            return UInt8(n)
        }
        var out = [UInt8]()
        for n in stride(from: 0, to: samples.count, by: 2) {
            let a = nibble(Int(samples[n]))
            let b = nibble(Int(samples[min(n + 1, samples.count - 1)]))
            out.append((a << 4) | b)
        }
        return out
    }
}
@MainActor final class Trial {
    var started = 0
    var originals = 0
    var engines: [Engine] = []
    var allowed = true
    var events: RecognitionEvents {
        RecognitionEvents(
            allowRequest: {
                self.started += 1
                return self.started == 1
            },
            onOriginal: { _, _, _ in
                self.originals += 1
                return self.allowed
            })
    }

    func route(
        _ engine: Engine = .cloud, offline: Bool = false,
        decode: @escaping RecognitionRoute.Decode = { _, _ in "本机结果" }
    ) -> RecognitionRoute {
        RecognitionRoute(
            engine: engine, offline: offline, decode: decode, senseAvailable: { true },
            beginLocal: { target, _ in
                guard self.allowed else { return false }
                self.engines.append(target)
                return true
            })
    }

    func verify(_ models: [Engine], _ requests: [String], _ results: Int = 1, line: Int = #line) {
        check(engines == models && started == 1 && originals == results && snapshot().paths == requests, line)
    }
}

@MainActor func routes() async throws {
    var config = AppConfig()
    config.openaiApiKey = "fixture"
    config.mode = .fast
    let pcm = (0..<32000).map { Int16($0 % 2 == 0 ? 320 : -320) } + [1, -1]
    try await checkExtensions(pcm)
    for input in [VoiceInput.keyboard(pcm), .remote(pcm)] {
        for target in [Engine.apple, .sense] {
            reset()
            let t = Trial()
            _ = try await t.route(target).transcribe(input, config: AppConfig(), events: t.events)
            t.verify([target], [])
        }
        reset()
        for engine in [Engine.apple, .sense, .cloud] {
            for mode in InputMode.allCases {
                reset()
                let trial = Trial()
                var cfg = config
                cfg.mode = mode
                let raw = "明天下午三点。不对，四点发给小王。"
                let route = trial.route(engine, offline: engine == .cloud) { _, _ in raw }
                let result = try await route.transcribe(input, config: cfg, events: trial.events)
                check(result == (mode == .verbatim ? raw : "明天下午四点发给小王。"))
                trial.verify([engine == .cloud ? .apple : engine], [])
            }
        }
        print("PASS spoken edit in Apple, Sense and offline fallback, unchanged verbatim, zero uploads")
        let damaged = Trial()
        var fallback = damaged.route(.sense) { engine, _ in
            if engine == .sense { throw LocalFailure.missing }
            return "本机恢复"
        }
        fallback.localFallback = .apple
        fallback.senseAvailable = { damaged.engines.isEmpty }
        _ = try await fallback.transcribe(input, config: AppConfig(), events: damaged.events)
        damaged.verify([.sense, .apple], [])
        print("PASS invalidated enhanced pack falls back to Apple without upload")
        for engine in [Engine.sense, .cloud] {
            let missing = Trial()
            let route = RecognitionRoute(
                engine: engine, offline: true,
                decode: { candidate, _ in
                    check(candidate == .apple)
                    throw LocalFailure.missing
                }, senseAvailable: { false },
                beginLocal: { candidate, _ in
                    missing.engines.append(candidate)
                    return true
                })
            do {
                _ = try await route.transcribe(input, config: config, events: missing.events)
                check(false)
            } catch SenseModel.Failure.missing {
                check(engine == .sense)
            } catch let missing as RecognitionRoute.MissingLocalResources {
                check(engine == .cloud && missing.reason == "断网")
                check(missing.guidance(enhanced: false).hasPrefix("断网，缺少中文听写资源"))
                check(missing.guidance(enhanced: true).hasSuffix("或导入增强包"))
            }
            missing.verify(engine == .cloud ? [.apple] : [], [], 0)
        }
        let quiet = Trial()
        var offline = quiet.route(.cloud, offline: true) { _, _ in throw LocalFailure.empty }
        offline.senseAvailable = { false }
        do {
            _ = try await offline.transcribe(input, config: config, events: quiet.events)
            check(false)
        } catch LocalFailure.empty {}
        quiet.verify([.apple], [], 0)
        print("PASS offline missing resources, distinct silence error, no download, submission or upload")
        let local = Trial()
        let full = local.route(offline: true) { engine, buffer in
            check(buffer == pcm)
            if engine == .apple { throw LocalFailure.missing }
            return "quick voice"
        }
        let result = try await full.transcribe(input, config: AppConfig(), events: local.events)
        check(result == "QuickVoice")
        local.verify([.apple, .sense], [])
        for code in [-1, 408, 429, 503] {
            reset { $0.status = code }
            let t = Trial()
            _ = try await t.route().transcribe(input, config: config, events: t.events)
            t.verify([.apple], ["asr"])
        }
        reset { $0.status = 401 }
        let auth = Trial()
        do {
            _ = try await auth.route().transcribe(input, config: config, events: auth.events)
            check(false)
        } catch { check((error as NSError).code == 401) }
        auth.verify([], ["asr"], 0)
        reset()
        let recovered = Trial()
        _ = try await recovered.route().transcribe(input, config: config, events: recovered.events)
        recovered.verify([], ["asr"])
    }
    print(
        "PASS both sources, no upload on manual/offline, full PCM, Apple missing → Sense, network error/408/429/503, auth, recovery"
    )
    for (seconds, expected) in [(0, 4500), (5, 4500), (6, 4600), (159, 19900), (160, 20000), (300, 20000)] {
        check(RecognitionRoute.budget(samples: seconds * 16000) == .milliseconds(expected))
    }
    reset { $0.asrDelay = 5300 }
    let slow = Trial()
    let started = DispatchTime.now().uptimeNanoseconds
    _ = try await slow.route().transcribe(.keyboard(pcm), config: config, events: slow.events)
    let elapsed = ms(started)
    check(elapsed >= 4450 && elapsed < 5300)
    try await Task.sleep(for: .milliseconds(950))
    slow.verify([.apple], ["asr"])
    reset { $0.polishStatus = 503 }
    config.mode = .polish
    let polish = Trial()
    _ = try await polish.route().transcribe(.remote(pcm), config: config, events: polish.events)
    polish.verify([], ["asr", "chat"])
    reset { $0.status = 503 }
    let stale = Trial()
    stale.allowed = false
    do {
        _ = try await stale.route().transcribe(.keyboard(pcm), config: config, events: stale.events)
        check(false)
    } catch is CancellationError {}
    stale.verify([], ["asr"], 0)
    reset { $0.asrDelay = 800 }
    let cancel = Trial()
    let task = Task { [config] in
        try await cancel.route().transcribe(.remote(pcm), config: config, events: cancel.events)
    }
    try await Task.sleep(for: .milliseconds(100))
    task.cancel()
    do {
        _ = try await task.value
        check(false)
    } catch {}
    cancel.verify([], ["asr"], 0)
    reset { $0.status = 503 }
    config.apiProvider = "gemini"
    config.geminiApiKey = "fixture"
    let gemini = Trial()
    _ = try await gemini.route().transcribe(.keyboard(pcm), config: config, events: gemini.events)
    gemini.verify([.apple], ["gemini"])
    print(
        "PASS deadline", elapsed,
        "ms, single result after late response, polish failure, stale turn, cancellation, Gemini")
}

@MainActor func native() async throws {
    try await SenseModel.shared.install(from: URL(fileURLWithPath: CommandLine.arguments[3]))
    let wav = FileHandle.standardInput.readDataToEndOfFile()
    var pcm = [Int16](repeating: 0, count: wav.count / 2)
    _ = pcm.withUnsafeMutableBytes { wav.copyBytes(to: $0) }
    let fixture = ADPCMDecoder.encodeFixture(pcm)
    var decoder = ADPCMDecoder.StreamDecoder()
    let remote = decoder.decode(Data(fixture))
    for input in [VoiceInput.keyboard(pcm), .remote(remote)] {
        for target in [Engine.apple, .sense] {
            reset()
            let t = Trial()
            let route = t.route(
                target == .apple ? .cloud : .sense, offline: target == .apple,
                decode: RecognitionRoute.decodeLocal)
            let start = DispatchTime.now().uptimeNanoseconds
            let result = try await route.transcribe(input, config: AppConfig(), events: t.events)
            t.verify([target], [])
            print("native", target, ms(start), "ms")
            check(result.contains("明天") && result.contains("开会"))
        }
    }
    do {
        _ = try await SenseWorker().recognize([Int16](repeating: 0, count: 16000))
        check(false)
    } catch LocalFailure.empty {}
    let sparse = [Int16](repeating: 0, count: 16_000 * 21) + pcm
    let tail = try await SenseWorker().recognize(sparse)
    check(tail.contains("开会"))
    let task = Task { try await SenseWorker().recognize(pcm) }
    try await Task.sleep(for: .milliseconds(25))
    task.cancel()
    do {
        _ = try await task.value
        check(false)
    } catch { check(task.isCancelled) }
    print("PASS native Apple and packaged SenseVoice on keyboard and ADPCM, silence and subprocess cancellation")
}
try await routes()
if CommandLine.arguments.contains("--native") { try await native() }
