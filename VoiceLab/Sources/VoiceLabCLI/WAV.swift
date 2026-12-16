import Foundation

struct WAVFile {
    let sampleRate: Int
    let channels: Int
    var samples: [Int16]
}

enum WAVError: Error, CustomStringConvertible {
    case notWAVE
    case missingChunk(String)
    case unsupportedFormat(String)

    var description: String {
        switch self {
        case .notWAVE:
            return "Input is not a RIFF/WAVE file."
        case .missingChunk(let name):
            return "WAV file has no \(name) chunk."
        case .unsupportedFormat(let detail):
            return "Unsupported WAV format: \(detail)"
        }
    }
}

private func readU16(_ data: Data, _ offset: Int) -> UInt16 {
    UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
}

private func readU32(_ data: Data, _ offset: Int) -> UInt32 {
    UInt32(data[offset])
        | (UInt32(data[offset + 1]) << 8)
        | (UInt32(data[offset + 2]) << 16)
        | (UInt32(data[offset + 3]) << 24)
}

private func ascii(_ data: Data, _ offset: Int, _ count: Int) -> String {
    String(data: data[offset..<(offset + count)], encoding: .ascii) ?? ""
}

func readWAV(_ path: String) throws -> WAVFile {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    guard data.count >= 12,
          ascii(data, 0, 4) == "RIFF",
          ascii(data, 8, 4) == "WAVE" else {
        throw WAVError.notWAVE
    }

    var formatTag: UInt16?
    var channels: Int?
    var sampleRate: Int?
    var bitsPerSample: UInt16?
    var dataRange: Range<Int>?

    var offset = 12
    while offset + 8 <= data.count {
        let chunkID = ascii(data, offset, 4)
        let chunkSize = Int(readU32(data, offset + 4))
        let bodyStart = offset + 8
        guard chunkSize >= 0, bodyStart + chunkSize <= data.count else {
            break
        }

        if chunkID == "fmt " {
            guard chunkSize >= 16 else {
                throw WAVError.unsupportedFormat("fmt chunk is shorter than 16 bytes")
            }
            formatTag = readU16(data, bodyStart)
            channels = Int(readU16(data, bodyStart + 2))
            sampleRate = Int(readU32(data, bodyStart + 4))
            bitsPerSample = readU16(data, bodyStart + 14)
        } else if chunkID == "data" {
            dataRange = bodyStart..<(bodyStart + chunkSize)
        }

        if formatTag != nil, dataRange != nil {
            break
        }
        offset = bodyStart + chunkSize + (chunkSize & 1)
    }

    guard let formatTag else { throw WAVError.missingChunk("fmt ") }
    guard let channels, let sampleRate, let bitsPerSample else {
        throw WAVError.missingChunk("fmt ")
    }
    guard let dataRange else { throw WAVError.missingChunk("data") }
    guard formatTag == 1, bitsPerSample == 16 else {
        throw WAVError.unsupportedFormat(
            "formatTag=\(formatTag), bits=\(bitsPerSample); need PCM16"
        )
    }
    guard channels > 0, sampleRate > 0 else {
        throw WAVError.unsupportedFormat(
            "channels=\(channels), sampleRate=\(sampleRate)"
        )
    }

    let bytes = data[dataRange]
    let sampleCount = bytes.count / 2
    var samples = [Int16](repeating: 0, count: sampleCount)
    bytes.withUnsafeBytes { rawBuffer in
        let bytes = rawBuffer.bindMemory(to: UInt8.self)
        for index in 0..<sampleCount {
            let value = UInt16(bytes[2 * index])
                | (UInt16(bytes[2 * index + 1]) << 8)
            samples[index] = Int16(bitPattern: value)
        }
    }

    return WAVFile(
        sampleRate: sampleRate,
        channels: channels,
        samples: samples
    )
}

func writeWAV(_ file: WAVFile, to path: String) throws {
    guard file.channels > 0, file.sampleRate > 0 else {
        throw WAVError.unsupportedFormat(
            "channels=\(file.channels), sampleRate=\(file.sampleRate)"
        )
    }

    let dataSize = file.samples.count * 2
    let byteRate = file.sampleRate * file.channels * 2
    let blockAlign = file.channels * 2
    var output = Data(capacity: 44 + dataSize)

    func appendASCII(_ value: String) {
        output.append(Data(value.utf8))
    }

    func appendU16(_ value: UInt16) {
        output.append(UInt8(value & 0xff))
        output.append(UInt8(value >> 8))
    }

    func appendU32(_ value: UInt32) {
        output.append(UInt8(value & 0xff))
        output.append(UInt8((value >> 8) & 0xff))
        output.append(UInt8((value >> 16) & 0xff))
        output.append(UInt8((value >> 24) & 0xff))
    }

    appendASCII("RIFF")
    appendU32(UInt32(36 + dataSize))
    appendASCII("WAVE")
    appendASCII("fmt ")
    appendU32(16)
    appendU16(1)
    appendU16(UInt16(file.channels))
    appendU32(UInt32(file.sampleRate))
    appendU32(UInt32(byteRate))
    appendU16(UInt16(blockAlign))
    appendU16(16)
    appendASCII("data")
    appendU32(UInt32(dataSize))

    for sample in file.samples {
        let value = UInt16(bitPattern: sample)
        appendU16(value)
    }

    try output.write(to: URL(fileURLWithPath: path))
}
