import Foundation
import Testing
@testable import Madobe

@Suite("Metadata parser")
struct MetadataParserTests {
    private let standard = #"""
    masterpiece, best quality, 1girl, <lora:my_char_v1:0.8>
    Negative prompt: lowres, bad anatomy
    Steps: 20, Sampler: Euler a, Schedule type: Automatic, CFG scale: 7, Seed: 1234567890, Size: 832x1216, Model hash: abcdef1234, Model: example_model, Lora hashes: "my_char_v1: 0123456789ab", Version: Forge Neo
    """#

    @Test("SPEC standard fixture")
    func standardFixture() {
        let parsed = A1111ParametersParser.parse(standard)

        #expect(parsed.prompt == "masterpiece, best quality, 1girl, <lora:my_char_v1:0.8>")
        #expect(parsed.negativePrompt == "lowres, bad anatomy")
        #expect(parsed.seed == 1_234_567_890)
        #expect(parsed.model == "example_model")
        #expect(parsed.sampler == "Euler a")
        #expect(parsed.steps == 20)
        #expect(parsed.cfgScale == 7)
        #expect(parsed.loras == [
            LoraEntry(name: "my_char_v1", weight: 0.8, hash: "0123456789ab"),
        ])
        #expect(parsed.rawParameters == standard)
    }

    @Test("negative prompt is optional")
    func optionalNegative() {
        let text = """
        a cat
        Steps: 10, Sampler: Euler, CFG scale: 5, Seed: 1, Model: m
        """
        let parsed = A1111ParametersParser.parse(text)

        #expect(parsed.prompt == "a cat")
        #expect(parsed.negativePrompt == nil)
        #expect(parsed.seed == 1)
        #expect(parsed.steps == 10)
        #expect(parsed.cfgScale == 5)
        #expect(parsed.model == "m")
    }

    @Test("multiline prompt and quoted values")
    func multilinePromptAndQuotedValue() {
        let text = #"""
        a cat, sitting: on a mat
        with a red hat
        Steps: 30, Sampler: DPM++ 2M, CFG scale: 7.5, Seed: 42, Model: "my model, v2"
        """#
        let parsed = A1111ParametersParser.parse(text)

        #expect(parsed.prompt == "a cat, sitting: on a mat\nwith a red hat")
        #expect(parsed.model == "my model, v2")
        #expect(parsed.steps == 30)
        #expect(parsed.cfgScale == 7.5)
    }

    @Test("no parameters leaves only raw text")
    func noParameters() {
        let parsed = A1111ParametersParser.parse("just a prompt")

        #expect(parsed.prompt == nil)
        #expect(parsed.negativePrompt == nil)
        #expect(parsed.seed == nil)
        #expect(parsed.loras.isEmpty)
        #expect(parsed.rawParameters == "just a prompt")
    }

    @Test("broken parameter line does not throw")
    func brokenParameterLine() {
        let broken = #"Steps: many, Seed: nope, Lora hashes: "broken"#
        let parsed = A1111ParametersParser.parse(broken)

        #expect(parsed.prompt == nil)
        #expect(parsed.steps == nil)
        #expect(parsed.seed == nil)
        #expect(parsed.loras.isEmpty)
        #expect(parsed.rawParameters == broken)
    }

    @Test("seed outside Int64 becomes nil")
    func seedOverflow() {
        let parsed = A1111ParametersParser.parse(
            "Steps: 1, Seed: 9223372036854775808"
        )
        #expect(parsed.seed == nil)
    }

    @Test("negative seed is kept")
    func negativeSeed() {
        let parsed = A1111ParametersParser.parse("Steps: 1, Seed: -1")
        #expect(parsed.seed == -1)
    }

    @Test("CRLF is accepted")
    func crlf() {
        let text = standard.replacingOccurrences(of: "\n", with: "\r\n")
        let parsed = A1111ParametersParser.parse(text)

        #expect(parsed.seed == 1_234_567_890)
        #expect(parsed.model == "example_model")
        #expect(parsed.rawParameters == text)
    }

    @Test("LoRA notation and hashes are merged")
    func loraMerge() {
        let text = #"""
        <lora:a:0.5> <lora:b> <lora:a:0.9>
        Negative prompt: <lora:c:0.2>
        Steps: 1, Seed: 1, Lora hashes: "a: aaa, c: ccc, d: ddd"
        """#
        let parsed = A1111ParametersParser.parse(text)

        #expect(parsed.loras == [
            LoraEntry(name: "a", weight: 0.5, hash: "aaa"),
            LoraEntry(name: "b"),
            LoraEntry(name: "c", hash: "ccc"),
            LoraEntry(name: "d", hash: "ddd"),
        ])
    }

    @Test("empty text has only raw")
    func emptyText() {
        let parsed = A1111ParametersParser.parse("")
        #expect(parsed.prompt == nil)
        #expect(parsed.loras.isEmpty)
        #expect(parsed.rawParameters.isEmpty)
    }
}

@Suite("PNG text chunks")
struct PNGTextChunkReaderTests {
    private let sample = #"""
    cat, masterpiece
    Negative prompt: lowres
    Steps: 20, Seed: 7, Model: test
    """#

    @Test("reads tEXt parameters")
    func readsTEXt() throws {
        try withPNG(chunks: [.tEXt(keyword: "parameters", text: sample)]) { url in
            let text = try PNGTextChunkReader.parametersText(at: url)
            #expect(text == sample)
        }
    }

    @Test("reads uncompressed iTXt parameters")
    func readsITXt() throws {
        try withPNG(chunks: [.iTXt(keyword: "parameters", text: sample, compressed: false)]) { url in
            let text = try PNGTextChunkReader.parametersText(at: url)
            #expect(text == sample)
        }
    }

    @Test("reads compressed iTXt parameters")
    func readsCompressedITXt() throws {
        try withPNG(chunks: [.iTXt(keyword: "parameters", text: sample, compressed: true)]) { url in
            let text = try PNGTextChunkReader.parametersText(at: url)
            #expect(text == sample)
        }
    }

    @Test("reads zTXt parameters")
    func readsZTXt() throws {
        try withPNG(chunks: [.zTXt(keyword: "parameters", text: sample)]) { url in
            let text = try PNGTextChunkReader.parametersText(at: url)
            #expect(text == sample)
        }
    }

    @Test("ignores other text chunks")
    func ignoresOtherChunks() throws {
        try withPNG(chunks: [.tEXt(keyword: "Comment", text: sample)]) { url in
            let text = try PNGTextChunkReader.parametersText(at: url)
            #expect(text == nil)
        }
    }

    @Test("non-PNG returns nil")
    func nonPNG() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "not.png")
        try Data("hello".utf8).write(to: url)

        let text = try PNGTextChunkReader.parametersText(at: url)
        #expect(text == nil)
    }

    @Test("truncated chunk throws")
    func truncatedChunk() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "truncated.png")

        var data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        data.append(contentsOf: [0, 0, 0, 100])
        data.append(Data("tEXt".utf8))
        try data.write(to: url)

        #expect(throws: PNGTextChunkReader.ReadError.truncated) {
            try PNGTextChunkReader.parametersText(at: url)
        }
    }

    @Test("oversized text chunk throws")
    func oversizedTextChunk() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "large.png")

        var data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        data.append(contentsOf: [
            UInt8((PNGTextChunkReader.maxTextChunkLength + 1) >> 24 & 0xFF),
            UInt8((PNGTextChunkReader.maxTextChunkLength + 1) >> 16 & 0xFF),
            UInt8((PNGTextChunkReader.maxTextChunkLength + 1) >> 8 & 0xFF),
            UInt8((PNGTextChunkReader.maxTextChunkLength + 1) & 0xFF),
        ])
        data.append(Data("tEXt".utf8))
        try data.write(to: url)

        #expect(throws: PNGTextChunkReader.ReadError.chunkTooLarge) {
            try PNGTextChunkReader.parametersText(at: url)
        }
    }

    private func withPNG(
        chunks: [PNGChunkFixtures.Chunk],
        body: (URL) throws -> Void
    ) throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "fixture.png")
        try PNGChunkFixtures.writePNG(at: url, chunks: chunks)
        try body(url)
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "madobe-png-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
