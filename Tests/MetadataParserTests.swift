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

    // MARK: - ComfyUI

    @Test("Comfy standard workflow extracts prompt, model, seed, and LoRA")
    func comfyStandardWorkflow() {
        let json = jsonGraph([
            "1": ["class_type": "CheckpointLoaderSimple",
                  "inputs": ["ckpt_name": "example_model.safetensors"]],
            "2": ["class_type": "CLIPTextEncode",
                  "inputs": ["text": "a cat, masterpiece", "clip": ["1", 1]]],
            "3": ["class_type": "CLIPTextEncode",
                  "inputs": ["text": "lowres, bad hands", "clip": ["1", 1]]],
            "4": ["class_type": "LoraLoader",
                  "inputs": ["lora_name": "style.safetensors",
                             "strength_model": 0.75,
                             "model": ["1", 0],
                             "clip": ["1", 1]]],
            "5": ["class_type": "KSampler",
                  "inputs": ["seed": 1_234_567_890_123,
                             "steps": 28,
                             "cfg": 6.5,
                             "sampler_name": "euler",
                             "model": ["4", 0],
                             "positive": ["2", 0],
                             "negative": ["3", 0]]],
            "6": ["class_type": "VAEDecode", "inputs": ["samples": ["5", 0]]],
            "7": ["class_type": "SaveImage",
                  "inputs": ["images": ["6", 0], "filename_prefix": "out"]],
        ])

        let parsed = ComfyWorkflowParser.parse(json)

        #expect(parsed.prompt == "a cat, masterpiece")
        #expect(parsed.negativePrompt == "lowres, bad hands")
        #expect(parsed.model == "example_model.safetensors")
        #expect(parsed.seed == 1_234_567_890_123)
        #expect(parsed.steps == 28)
        #expect(parsed.cfgScale == 6.5)
        #expect(parsed.sampler == "euler")
        #expect(parsed.loras == [LoraEntry(name: "style.safetensors", weight: 0.75)])
        #expect(parsed.rawParameters == json)
    }

    @Test("Krea2 workflow uses UNETLoader and has no negative prompt")
    func comfyKrea2() {
        let json = jsonGraph([
            "1": ["class_type": "UNETLoader",
                  "inputs": ["unet_name": "krea2.safetensors", "weight_dtype": "default"]],
            "2": ["class_type": "Krea2TextEncode",
                  "inputs": ["text": "portrait of a woman", "clip": ["1", 1]]],
            "3": ["class_type": "ConditioningZeroOut",
                  "inputs": ["conditioning": ["2", 0]]],
            "4": ["class_type": "KSampler",
                  "inputs": ["seed": 42,
                             "steps": 20,
                             "cfg": 5,
                             "sampler_name": "dpmpp_2m",
                             "model": ["1", 0],
                             "positive": ["2", 0],
                             "negative": ["3", 0]]],
            "5": ["class_type": "VAEDecode", "inputs": ["samples": ["4", 0]]],
            "6": ["class_type": "SaveImage", "inputs": ["images": ["5", 0]]],
        ])

        let parsed = ComfyWorkflowParser.parse(json)

        #expect(parsed.prompt == "portrait of a woman")
        #expect(parsed.negativePrompt == nil)
        #expect(parsed.model == "krea2.safetensors")
        #expect(parsed.seed == 42)
    }

    @Test("broken prompt JSON keeps only raw")
    func comfyBrokenJSON() {
        let parsed = ComfyWorkflowParser.parse("{not json")

        #expect(parsed.prompt == nil)
        #expect(parsed.model == nil)
        #expect(parsed.seed == nil)
        #expect(parsed.rawParameters == "{not json")
    }

    @Test("parameters takes priority when both chunks exist")
    func comfyBothChunks() {
        let comfy = jsonGraph([
            "1": ["class_type": "CheckpointLoaderSimple",
                  "inputs": ["ckpt_name": "comfy_model.safetensors"]],
            "2": ["class_type": "CLIPTextEncode", "inputs": ["text": "comfy prompt"]],
            "3": ["class_type": "KSampler",
                  "inputs": ["seed": 9, "model": ["1", 0], "positive": ["2", 0]]],
            "4": ["class_type": "VAEDecode", "inputs": ["samples": ["3", 0]]],
            "5": ["class_type": "SaveImage", "inputs": ["images": ["4", 0]]],
        ])
        let extracted = MetadataExtractor.extract(
            from: PNGTextChunks(parameters: standard, prompt: comfy)
        )

        #expect(extracted.state == .parsed)
        #expect(extracted.metadata?.prompt == "masterpiece, best quality, 1girl, <lora:my_char_v1:0.8>")
        #expect(extracted.metadata?.model == "example_model")
        #expect(extracted.metadata?.rawParameters == standard)
    }

    @Test("workflow-only chunks are treated as no metadata")
    func workflowOnly() {
        let extracted = MetadataExtractor.extract(
            from: PNGTextChunks(parameters: nil, prompt: nil)
        )
        #expect(extracted.state == .none)
        #expect(extracted.metadata == nil)
    }

    @Test("Flux-style encoder reads clip_l and t5xxl")
    func comfyFluxEncoder() {
        let json = jsonGraph([
            "1": ["class_type": "UNETLoader", "inputs": ["unet_name": "flux.safetensors"]],
            "2": ["class_type": "CLIPTextEncodeFlux",
                  "inputs": ["clip_l": "flux prompt", "t5xxl": "flux prompt"]],
            "3": ["class_type": "KSampler",
                  "inputs": ["seed": 3,
                             "model": ["1", 0],
                             "positive": ["2", 0]]],
            "4": ["class_type": "VAEDecode", "inputs": ["samples": ["3", 0]]],
            "5": ["class_type": "SaveImage", "inputs": ["images": ["4", 0]]],
        ])

        let parsed = ComfyWorkflowParser.parse(json)
        #expect(parsed.prompt == "flux prompt")
        #expect(parsed.model == "flux.safetensors")
    }

    @Test("conditioning pass-through nodes keep positive and negative separate")
    func comfyConditioningChain() {
        let json = jsonGraph([
            "1": ["class_type": "CLIPTextEncode", "inputs": ["text": "same prompt"]],
            "2": ["class_type": "CLIPTextEncode", "inputs": ["text": "same prompt"]],
            "3": ["class_type": "ConditioningCombine",
                  "inputs": ["conditioning_1": ["1", 0],
                             "conditioning_2": ["2", 0]]],
            "4": ["class_type": "ControlNetApplyAdvanced",
                  "inputs": ["positive": ["3", 0], "negative": ["5", 0]]],
            "5": ["class_type": "CLIPTextEncode", "inputs": ["text": "bad hands"]],
            "6": ["class_type": "KSampler",
                  "inputs": ["seed": 1,
                             "positive": ["4", 0],
                             "negative": ["5", 0]]],
            "7": ["class_type": "VAEDecode", "inputs": ["samples": ["6", 0]]],
            "8": ["class_type": "SaveImage", "inputs": ["images": ["7", 0]]],
        ])

        let parsed = ComfyWorkflowParser.parse(json)

        #expect(parsed.prompt == "same prompt")
        #expect(parsed.negativePrompt == "bad hands")
    }

    @Test("SamplerCustomAdvanced resolves guider, noise, sampler, and sigmas")
    func comfySamplerCustomAdvanced() {
        let json = jsonGraph([
            "1": ["class_type": "UNETLoader", "inputs": ["unet_name": "flux.safetensors"]],
            "2": ["class_type": "CLIPTextEncode", "inputs": ["text": "a fox"]],
            "3": ["class_type": "CLIPTextEncode", "inputs": ["text": "ugly"]],
            "4": ["class_type": "CFGGuider",
                  "inputs": ["model": ["1", 0],
                             "positive": ["2", 0],
                             "negative": ["3", 0],
                             "cfg": 4.5]],
            "5": ["class_type": "RandomNoise", "inputs": ["noise_seed": 555]],
            "6": ["class_type": "KSamplerSelect", "inputs": ["sampler_name": "euler"]],
            "7": ["class_type": "BasicScheduler", "inputs": ["steps": 30]],
            "8": ["class_type": "SamplerCustomAdvanced",
                  "inputs": ["guider": ["4", 0],
                             "noise": ["5", 0],
                             "sampler": ["6", 0],
                             "sigmas": ["7", 0]]],
            "9": ["class_type": "VAEDecode", "inputs": ["samples": ["8", 0]]],
            "10": ["class_type": "SaveImage", "inputs": ["images": ["9", 0]]],
        ])

        let parsed = ComfyWorkflowParser.parse(json)

        #expect(parsed.prompt == "a fox")
        #expect(parsed.negativePrompt == "ugly")
        #expect(parsed.model == "flux.safetensors")
        #expect(parsed.seed == 555)
        #expect(parsed.steps == 30)
        #expect(parsed.cfgScale == 4.5)
        #expect(parsed.sampler == "euler")
    }

    @Test("seed can come from a linked node")
    func comfyLinkedSeed() {
        let json = jsonGraph([
            "1": ["class_type": "CLIPTextEncode", "inputs": ["text": "cat"]],
            "2": ["class_type": "SeedNode", "inputs": ["seed": 999]],
            "3": ["class_type": "KSampler",
                  "inputs": ["seed": ["2", 0],
                             "positive": ["1", 0]]],
            "4": ["class_type": "VAEDecode", "inputs": ["samples": ["3", 0]]],
            "5": ["class_type": "SaveImage", "inputs": ["images": ["4", 0]]],
        ])

        let parsed = ComfyWorkflowParser.parse(json)
        #expect(parsed.seed == 999)
    }

    @Test("LoRA order follows the model path")
    func comfyMultipleLoras() {
        let json = jsonGraph([
            "1": ["class_type": "CheckpointLoaderSimple",
                  "inputs": ["ckpt_name": "base.safetensors"]],
            "2": ["class_type": "LoraLoaderModelOnly",
                  "inputs": ["lora_name": "first.safetensors",
                             "strength_model": 1.0,
                             "model": ["1", 0]]],
            "3": ["class_type": "LoraLoaderModelOnly",
                  "inputs": ["lora_name": "second.safetensors",
                             "strength_model": 0.5,
                             "model": ["2", 0]]],
            "4": ["class_type": "CLIPTextEncode", "inputs": ["text": "cat"]],
            "5": ["class_type": "KSampler",
                  "inputs": ["seed": 1,
                             "model": ["3", 0],
                             "positive": ["4", 0]]],
            "6": ["class_type": "VAEDecode", "inputs": ["samples": ["5", 0]]],
            "7": ["class_type": "SaveImage", "inputs": ["images": ["6", 0]]],
        ])

        let parsed = ComfyWorkflowParser.parse(json)
        #expect(parsed.loras == [
            LoraEntry(name: "second.safetensors", weight: 0.5),
            LoraEntry(name: "first.safetensors", weight: 1.0),
        ])
    }

    @Test("seed outside Int64 becomes nil")
    func comfySeedOverflow() {
        let json = jsonGraph([
            "1": ["class_type": "CLIPTextEncode", "inputs": ["text": "cat"]],
            "2": ["class_type": "KSampler",
                  "inputs": ["seed": 1.8446744073709552e19,
                             "positive": ["1", 0]]],
            "3": ["class_type": "VAEDecode", "inputs": ["samples": ["2", 0]]],
            "4": ["class_type": "SaveImage", "inputs": ["images": ["3", 0]]],
        ])

        let parsed = ComfyWorkflowParser.parse(json)
        #expect(parsed.seed == nil)
    }

    @Test("missing and cyclic links do not crash")
    func comfyCyclicLinks() {
        let json = jsonGraph([
            "1": ["class_type": "CLIPTextEncode", "inputs": ["text": ["2", 0]]],
            "2": ["class_type": "CLIPTextEncode", "inputs": ["text": ["1", 0]]],
            "3": ["class_type": "KSampler",
                  "inputs": ["seed": 1,
                             "positive": ["1", 0],
                             "negative": ["99", 0]]],
            "4": ["class_type": "VAEDecode", "inputs": ["samples": ["3", 0]]],
            "5": ["class_type": "SaveImage", "inputs": ["images": ["4", 0]]],
        ])

        let parsed = ComfyWorkflowParser.parse(json)
        #expect(parsed.prompt == nil)
        #expect(parsed.negativePrompt == nil)
        #expect(parsed.rawParameters == json)
    }

    private func jsonGraph(_ nodes: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: nodes, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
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
            let text = try PNGTextChunkReader.read(at: url).parameters
            #expect(text == sample)
        }
    }

    @Test("reads uncompressed iTXt parameters")
    func readsITXt() throws {
        try withPNG(chunks: [.iTXt(keyword: "parameters", text: sample, compressed: false)]) { url in
            let text = try PNGTextChunkReader.read(at: url).parameters
            #expect(text == sample)
        }
    }

    @Test("reads compressed iTXt parameters")
    func readsCompressedITXt() throws {
        try withPNG(chunks: [.iTXt(keyword: "parameters", text: sample, compressed: true)]) { url in
            let text = try PNGTextChunkReader.read(at: url).parameters
            #expect(text == sample)
        }
    }

    @Test("reads zTXt parameters")
    func readsZTXt() throws {
        try withPNG(chunks: [.zTXt(keyword: "parameters", text: sample)]) { url in
            let text = try PNGTextChunkReader.read(at: url).parameters
            #expect(text == sample)
        }
    }

    @Test("reads parameters and prompt together")
    func readsBothChunks() throws {
        let prompt = #"{"1":{"class_type":"KSampler","inputs":{}}}"#
        try withPNG(chunks: [
            .tEXt(keyword: "parameters", text: sample),
            .tEXt(keyword: "prompt", text: prompt),
        ]) { url in
            let chunks = try PNGTextChunkReader.read(at: url)
            #expect(chunks.parameters == sample)
            #expect(chunks.prompt == prompt)
        }
    }

    @Test("reads prompt before parameters regardless of chunk order")
    func readsBothChunksInReverseOrder() throws {
        let prompt = #"{"1":{"class_type":"KSampler","inputs":{}}}"#
        try withPNG(chunks: [
            .tEXt(keyword: "prompt", text: prompt),
            .tEXt(keyword: "parameters", text: sample),
        ]) { url in
            let chunks = try PNGTextChunkReader.read(at: url)
            #expect(chunks.parameters == sample)
            #expect(chunks.prompt == prompt)
        }
    }

    @Test("first value wins when a key appears twice")
    func firstDuplicateWins() throws {
        try withPNG(chunks: [
            .tEXt(keyword: "parameters", text: "first"),
            .tEXt(keyword: "parameters", text: "second"),
        ]) { url in
            let chunks = try PNGTextChunkReader.read(at: url)
            #expect(chunks.parameters == "first")
        }
    }

    @Test("ignores other text chunks")
    func ignoresOtherChunks() throws {
        try withPNG(chunks: [.tEXt(keyword: "Comment", text: sample)]) { url in
            let text = try PNGTextChunkReader.read(at: url).parameters
            #expect(text == nil)
        }
    }

    @Test("non-PNG returns nil")
    func nonPNG() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "not.png")
        try Data("hello".utf8).write(to: url)

        let text = try PNGTextChunkReader.read(at: url).parameters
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
            try PNGTextChunkReader.read(at: url)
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
            try PNGTextChunkReader.read(at: url)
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
