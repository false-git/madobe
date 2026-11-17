import Foundation

/// PNGの tEXt / iTXt / zTXt チャンクから生成メタデータのテキストを読む。
/// ImageIOは任意キーのテキストチャンクを汎用には公開しないため、チャンクを直接走査する。
struct PNGTextChunks: Equatable, Sendable {
    var parameters: String?
    var prompt: String?

    var isEmpty: Bool {
        parameters == nil && prompt == nil
    }
}

enum PNGTextChunkReader {
    enum ReadError: Error, Equatable, Sendable {
        case truncated
        case chunkTooLarge
        case malformedTextChunk
        case decompressionFailed
    }

    /// テキストチャンクだけに設けるメモリ上限。IDAT等は読み飛ばす。
    static let maxTextChunkLength = 16 * 1024 * 1024

    private static let signature = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    ])

    private static let textChunkTypes: Set<String> = ["tEXt", "iTXt", "zTXt"]

    /// `parameters` と `prompt` を両方集める。PNGでなければ空。
    /// 同じキーが複数ある場合は最初の値を使う。
    static func read(at url: URL) throws -> PNGTextChunks {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        guard let fileSignature = try readExactly(handle, count: signature.count),
              fileSignature == signature else {
            return PNGTextChunks()
        }

        var chunks = PNGTextChunks()

        while true {
            guard let lengthData = try readExactly(handle, count: 4) else {
                throw ReadError.truncated
            }
            let length = readUInt32(lengthData)

            guard let typeData = try readExactly(handle, count: 4) else {
                throw ReadError.truncated
            }
            let type = String(data: typeData, encoding: .ascii) ?? ""

            if type == "IEND" {
                return chunks
            }

            if textChunkTypes.contains(type) {
                guard Int(length) <= maxTextChunkLength else {
                    throw ReadError.chunkTooLarge
                }

                guard let payload = try readExactly(handle, count: Int(length)) else {
                    throw ReadError.truncated
                }
                guard try readExactly(handle, count: 4) != nil else {
                    throw ReadError.truncated
                }

                let parts = keywordAndBody(payload)
                switch parts.keyword?.lowercased() {
                case "parameters" where chunks.parameters == nil:
                    chunks.parameters = try textFromChunk(type: type, payload: payload)
                case "prompt" where chunks.prompt == nil:
                    chunks.prompt = try textFromChunk(type: type, payload: payload)
                default:
                    break
                }

                if chunks.parameters != nil && chunks.prompt != nil {
                    return chunks
                }
            } else {
                let offset = try handle.offset()
                let skip = UInt64(length) + 4
                guard offset <= UInt64.max - skip else {
                    throw ReadError.truncated
                }
                try handle.seek(toOffset: offset + skip)
            }
        }
    }

    private static func textFromChunk(type: String, payload: Data) throws -> String? {
        let parts = keywordAndBody(payload)
        guard parts.keyword != nil else { return nil }

        switch type {
        case "tEXt":
            return decodeText(parts.body)

        case "zTXt":
            guard let method = parts.body.first, method == 0 else {
                throw ReadError.malformedTextChunk
            }
            let compressed = Data(parts.body.dropFirst())
            return decodeText(try decompress(compressed))

        case "iTXt":
            return try textFromInternationalChunk(parts.body)

        default:
            return nil
        }
    }

    private static func textFromInternationalChunk(_ body: Data) throws -> String? {
        guard body.count >= 2 else {
            throw ReadError.malformedTextChunk
        }

        let compressionFlag = body[body.startIndex]
        let compressionMethod = body[body.index(after: body.startIndex)]
        var index = body.index(body.startIndex, offsetBy: 2)

        guard let languageEnd = body[index...].firstIndex(of: 0) else {
            throw ReadError.malformedTextChunk
        }
        index = body.index(after: languageEnd)

        guard let translatedEnd = body[index...].firstIndex(of: 0) else {
            throw ReadError.malformedTextChunk
        }
        index = body.index(after: translatedEnd)

        let textData = Data(body[index...])

        switch compressionFlag {
        case 0:
            return decodeText(textData)
        case 1:
            guard compressionMethod == 0 else {
                throw ReadError.malformedTextChunk
            }
            return decodeText(try decompress(textData))
        default:
            throw ReadError.malformedTextChunk
        }
    }

    /// 先頭のキーワードと、その後ろの本文に分ける。
    private static func keywordAndBody(_ payload: Data) -> (keyword: String?, body: Data) {
        guard let end = payload.firstIndex(of: 0) else {
            return (nil, Data())
        }
        let keyword = String(data: payload[payload.startIndex..<end], encoding: .isoLatin1)
        let body = Data(payload[payload.index(after: end)...])
        return (keyword, body)
    }

    private static func decompress(_ data: Data) throws -> Data {
        do {
            return try (data as NSData).decompressed(using: .zlib) as Data
        } catch {
            throw ReadError.decompressionFailed
        }
    }

    private static func decodeText(_ data: Data) -> String? {
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        return String(data: data, encoding: .isoLatin1)
    }

    private static func readExactly(_ handle: FileHandle, count: Int) throws -> Data? {
        guard count >= 0 else { return nil }
        var result = Data()
        while result.count < count {
            guard let chunk = try handle.read(upToCount: count - result.count),
                  !chunk.isEmpty else {
                return nil
            }
            result.append(chunk)
        }
        return result
    }

    private static func readUInt32(_ data: Data) -> UInt32 {
        data.reduce(0) { ($0 << 8) | UInt32($1) }
    }
}
