import AVFoundation
import Foundation

enum InputSource: Sendable { case keyboard, remote }

enum VoiceInput: Sendable {
    case keyboard([Int16])
    case remote([Int16])

    var source: InputSource {
        switch self {
        case .keyboard: .keyboard
        case .remote: .remote
        }
    }

    func prepare() throws -> Data {
        let samples: [Int16]
        switch self {
        case .remote(let pcm): samples = RemoteAudio.protected(pcm)
        case .keyboard(let pcm): samples = ADPCMDecoder.trimSilence(pcm, thresholdCeiling: 12)
        }
        return ADPCMDecoder.makeWAV(samples: samples)
    }
}
