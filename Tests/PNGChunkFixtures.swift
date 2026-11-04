import Foundation

/// テスト用にPNGへテキストチャンクを差し込む。
enum PNGChunkFixtures {
    enum Chunk {
        case tEXt(keyword: String, text: String)
        case iTXt(keyword: String, text: String, compressed: Bool)
        case zTXt(keyword: String, text: String)
        case raw(type: String, payload: Data)
    }

    enum FixtureError: Error {
        case iendNotFound
        case compressionFailed
    }

    static func writePNG(at url: URL, chunks: [Chunk]) throws {
        try TestImageFactory.writePNG(at: url)
        try insert(chunks: chunks, at: url)
    }

    static func insert(chunks: [Chunk], at url: URL) throws {
        var data = try Data(contentsOf: url)
        let iend = Data([
            0x00, 0x00, 0x00, 0x00,
            0x49, 0x45, 0x4E, 0x44,
            0xAE, 0x42, 0x60, 0x82,
        ])
        guard let range = data.range(of: iend, options: .backwards) else {
            throw FixtureError.iendNotFound
        }

        var inserted = Data()
        for chunk in chunks {
            inserted.append(try chunkData(for: chunk))
        }
        data.insert(contentsOf: inserted, at: range.lowerBound)
        try data.write(to: url, options: .atomic)
    }

    private static func chunkData(for chunk: Chunk) throws -> Data {
        switch chunk {
        case .tEXt(let keyword, let text):
            var payload = Data(keyword.utf8)
            payload.append(0)
            payload.append(contentsOf: text.utf8)
            return makeChunk(type: "tEXt", payload: payload)

        case .zTXt(let keyword, let text):
            guard let compressed = try? (Data(text.utf8) as NSData)
                .compressed(using: .zlib) as Data else {
                throw FixtureError.compressionFailed
            }
            var payload = Data(keyword.utf8)
            payload.append(0)
            payload.append(0)
            payload.append(compressed)
            return makeChunk(type: "zTXt", payload: payload)

        case .iTXt(let keyword, let text, let compressed):
            let body: Data
            if compressed {
                guard let compressedData = try? (Data(text.utf8) as NSData)
                    .compressed(using: .zlib) as Data else {
                    throw FixtureError.compressionFailed
                }
                body = compressedData
            } else {
                body = Data(text.utf8)
            }

            var payload = Data(keyword.utf8)
            payload.append(0)
            payload.append(compressed ? 1 : 0)
            payload.append(0)
            payload.append(0) // language tag terminator
            payload.append(0) // translated keyword terminator
            payload.append(body)
            return makeChunk(type: "iTXt", payload: payload)

        case .raw(let type, let payload):
            return makeChunk(type: type, payload: payload)
        }
    }

    private static func makeChunk(type: String, payload: Data) -> Data {
        let typeData = Data(type.utf8)
        var result = Data()
        result.append(uint32(UInt32(payload.count)))
        result.append(typeData)
        result.append(payload)
        result.append(uint32(crc32(typeData + payload)))
        return result
    }

    private static func uint32(_ value: UInt32) -> Data {
        Data([
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF),
        ])
    }

    private static let crcTable: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = (value & 1) == 1
                ? 0xEDB88320 ^ (value >> 1)
                : value >> 1
        }
        return value
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }
}
