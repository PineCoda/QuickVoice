#if QV_SENSE_REUSE
    import Foundation

    // All data stays on two anonymous pipes. A single request may be outstanding.
    enum SenseFrames {
        static let hello = Data("QVS1".utf8)
        static let maxAudio = 305 * 16_000 * 2
        static let maxText = 1_048_576
        enum Failure: Error { case invalid }

        static func read(_ file: FileHandle, count: Int) throws -> Data {
            var data = Data(capacity: count)
            while data.count < count {
                guard let chunk = try file.read(upToCount: min(count - data.count, 65_536)), !chunk.isEmpty else {
                    throw Failure.invalid
                }
                data.append(chunk)
            }
            return data
        }

        static func send(_ data: Data, to file: FileHandle, id: UInt32) throws {
            let header = [id.littleEndian, UInt32(data.count).littleEndian]
            try header.withUnsafeBytes { try file.write(contentsOf: Data($0)) }
            try file.write(contentsOf: data)
        }

        static func receive(_ file: FileHandle, id: UInt32, limit: Int) throws -> Data {
            let header = try read(file, count: 8)
            let (ticket, size) = header.withUnsafeBytes {
                (
                    UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)),
                    Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)))
                )
            }
            guard ticket == id && size <= limit else { throw Failure.invalid }
            return try read(file, count: size)
        }
    }
#endif
