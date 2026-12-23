import Foundation

// MARK: - Xiaomi Remote BLE ATVV Microphone (16kHz IMA-ADPCM -> Trimmed WAV)

enum ADPCMDecoder {
    private static let indexTable: [Int] = [
        -1, -1, -1, -1, 2, 4, 6, 8,
        -1, -1, -1, -1, 2, 4, 6, 8,
    ]
    private static let stepTable: [Int] = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31,
        34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143,
        157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658,
        724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024,
        3327, 3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899,
        15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767,
    ]

    struct StreamDecoder {
        var predictor: Int = 0
        var stepIndex: Int = 0

        mutating func reset() {
            predictor = 0
            stepIndex = 0
        }

        mutating func decode(_ data: Data) -> [Int16] {
            var out: [Int16] = []
            out.reserveCapacity(data.count * 2)
            for b in data {
                for shift in [4, 0] {
                    let nibble = Int((b >> shift) & 0x0F)
                    let step = ADPCMDecoder.stepTable[stepIndex]
                    var diff = step >> 3
                    if (nibble & 4) != 0 { diff += step }
                    if (nibble & 2) != 0 { diff += step >> 1 }
                    if (nibble & 1) != 0 { diff += step >> 2 }
                    if (nibble & 8) != 0 { predictor -= diff } else { predictor += diff }
                    predictor = max(-32768, min(32767, predictor))
                    stepIndex = max(0, min(88, stepIndex + ADPCMDecoder.indexTable[nibble]))
                    out.append(Int16(predictor))
                }
            }
            return out
        }
    }

    /// Trim dead silence from head/tail with dynamic low threshold and generous padding (300ms head / 250ms tail)
    /// so soft breathy starts are never clipped.
    static func trimSilence(_ samples: [Int16], sampleRate: Int = 16000, thresholdCeiling: Int = 100) -> [Int16] {
        guard samples.count > sampleRate / 2 else { return samples }
        // A fixed ceiling at or below the noise floor makes a full peak scan redundant.
        let threshold: Int
        if thresholdCeiling <= 35 {
            threshold = thresholdCeiling
        } else {
            let peak = samples.reduce(0) { max($0, abs(Int($1))) }
            threshold = min(thresholdCeiling, max(35, peak / 100))
        }
        let leadPad = sampleRate * 30 / 100  // 300ms
        let trailPad = sampleRate * 25 / 100  // 250ms
        var first = 0
        while first < samples.count && abs(Int(samples[first])) < threshold { first += 1 }
        if first >= samples.count { return samples }
        var last = samples.count - 1
        while last > first && abs(Int(samples[last])) < threshold { last -= 1 }
        let lo = max(0, first - leadPad)
        let hi = min(samples.count, last + 1 + trailPad)
        if lo == 0 && hi == samples.count { return samples }
        return Array(samples[lo..<hi])
    }

    static func makeWAV(samples: [Int16], sampleRate: UInt32 = 16000) -> Data {
        let dataSize = UInt32(samples.count * MemoryLayout<Int16>.size)
        var wav = Data(capacity: 44 + Int(dataSize))
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) }
        }
        wav.append(contentsOf: "RIFF".utf8)
        append(36 + dataSize)
        wav.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))  // Linear PCM
        append(UInt16(1))  // Mono
        append(sampleRate)
        append(sampleRate * 2)
        append(UInt16(2))
        append(UInt16(16))
        wav.append(contentsOf: "data".utf8)
        append(dataSize)
        #if _endian(little)
            samples.withUnsafeBytes { wav.append(contentsOf: $0) }
        #else
            for sample in samples { append(sample) }
        #endif
        return wav
    }
}
