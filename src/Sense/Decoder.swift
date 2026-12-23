import Foundation

// One process per utterance. The parent supplies only raw mono PCM, never a cloud configuration.
final class SenseVoice {
    private let recognizer: OpaquePointer
    init() {
        var c = SherpaOnnxOfflineRecognizerConfig()
        c.feat_config.sample_rate = 16000
        c.feat_config.feature_dim = 80
        c.model_config.num_threads = 4
        c.model_config.sense_voice.use_itn = 1
        let strings = [CommandLine.arguments[1], "auto", "tokens.txt", "cpu", "greedy_search"].map { (s: String) in
            s.withCString { strdup($0)! }
        }
        defer { for x in strings { free(x) } }
        c.model_config.sense_voice.model = UnsafePointer(strings[0])
        c.model_config.sense_voice.language = UnsafePointer(strings[1])
        c.model_config.tokens = UnsafePointer(strings[2])
        c.model_config.provider = UnsafePointer(strings[3])
        c.decoding_method = UnsafePointer(strings[4])
        guard let r = SherpaOnnxCreateOfflineRecognizer(&c) else { exit(4) }
        recognizer = r
    }
    deinit { SherpaOnnxDestroyOfflineRecognizer(recognizer) }
    func decode(_ samples: [Int16]) -> String {
        let floats = samples.map { Float($0) / 32768 }
        guard let stream = SherpaOnnxCreateOfflineStream(recognizer) else { exit(4) }
        defer { SherpaOnnxDestroyOfflineStream(stream) }
        floats.withUnsafeBufferPointer { b in
            SherpaOnnxAcceptWaveformOffline(stream, 16000, b.baseAddress, Int32(b.count))
        }
        SherpaOnnxDecodeOfflineStream(recognizer, stream)
        guard let res = SherpaOnnxGetOfflineStreamResult(stream) else { exit(4) }
        defer { SherpaOnnxDestroyOfflineRecognizerResult(res) }
        return String(cString: res.pointee.text).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

final class Gate {
    let vad: OpaquePointer

    init(_ floor: Float, _ duration: Float) {

        var c = SherpaOnnxVadModelConfig()
        c.silero_vad.threshold = floor
        c.silero_vad.min_silence_duration = 0.15
        c.silero_vad.min_speech_duration = duration
        c.silero_vad.max_speech_duration = 45
        c.silero_vad.window_size = 512
        c.sample_rate = 16000
        c.num_threads = 1
        let handle = "silero_vad.int8.onnx".withCString { filename in
            "cpu".withCString { cpu in
                c.silero_vad.model = filename
                c.provider = cpu
                return SherpaOnnxCreateVoiceActivityDetector(&c, 48)
            }
        }
        guard let handle else { exit(4) }
        vad = handle
    }
    deinit { SherpaOnnxDestroyVoiceActivityDetector(vad) }
    func containsSpeech(_ samples: [Int16]) -> Bool {
        SherpaOnnxVoiceActivityDetectorReset(vad)
        SherpaOnnxVoiceActivityDetectorClear(vad)
        precondition(SherpaOnnxVoiceActivityDetectorEmpty(vad) != 0)
        // A stationary tone may look like a vowel to the detector. Check
        // for at least 6 dB of level variation in 16 ms windows.
        let block = 256
        var power = [Double]()
        for pos in stride(from: 0, through: samples.count - block, by: block) {
            var sum = 0.0
            for k in pos..<(pos + block) {
                let v = Double(samples[k])
                sum += v * v
            }
            power.append(sum / Double(block))
        }
        guard power.count >= 5 else { return false }
        // Evaluate overlapping half-second windows so a brief phrase after
        // a long pause is not rejected by the recording-wide noise floor.
        let varied = stride(from: 0, to: power.count - 4, by: 16).contains { start in
            let window = power[start..<min(start + 32, power.count)].sorted()
            let low = window[window.count / 10]
            return window[(window.count - 1) * 9 / 10] > max(4.0, 4.0 * low)
        }
        guard varied else { return false }
        let peak = samples.reduce(0.0 as Float) { max($0, abs(Float($1))) }
        let gain = min(32.0, 0.60 * 32768.0 / max(1, peak))
        var data = [Float](repeating: 0, count: 6 * 512)
        data.append(contentsOf: samples.map { Float($0) * gain / 32768 })
        data += [Float](repeating: 0, count: ((512 - (data.count % 512)) % 512) + 6 * 512)
        // Read a separate detection copy. Never crop or split the original PCM buffer.
        return data.withUnsafeBufferPointer { buf in
            for off in stride(from: 0, to: buf.count, by: 512) {
                SherpaOnnxVoiceActivityDetectorAcceptWaveform(vad, buf.baseAddress!.advanced(by: off), 512)
                if SherpaOnnxVoiceActivityDetectorDetected(vad) != 0 || SherpaOnnxVoiceActivityDetectorEmpty(vad) == 0 {
                    return true
                }
            }
            SherpaOnnxVoiceActivityDetectorFlush(vad)
            return SherpaOnnxVoiceActivityDetectorEmpty(vad) == 0
        }
    }
}
