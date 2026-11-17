import CoreFoundation
import Foundation

/// ComfyUI の `prompt` チャンク（API形式ワークフローJSON）を解釈する。
/// 解釈できなくても例外にせず、`rawParameters` だけを残す。
enum ComfyWorkflowParser {
    static func parse(_ json: String) -> ParsedMetadata {
        guard let graph = Graph(json: json) else {
            return ParsedMetadata(rawParameters: json)
        }
        return graph.parse(raw: json)
    }
}

private extension ComfyWorkflowParser {
    enum Role: Sendable {
        case positive
        case negative
    }

    enum JSONValue: Sendable {
        case string(String)
        case integer(Int64)
        case number(Double)
        case link(Int)
        case bool
        case other
    }

    struct Node: Sendable {
        let id: Int
        let classType: String
        let inputs: [String: JSONValue]
    }

    struct Graph: Sendable {
        let nodes: [Int: Node]

        static let samplerTypes: Set<String> = [
            "KSampler",
            "KSamplerAdvanced",
            "SamplerCustom",
            "SamplerCustomAdvanced",
        ]
        static let outputTypes: Set<String> = [
            "SaveImage",
            "PreviewImage",
            "SaveImageWebsocket",
        ]
        static let textKeys = [
            "text", "text_g", "text_l", "clip_l", "t5xxl", "prompt", "string",
        ]
        static let conditioningKeys = [
            "conditioning",
            "conditioning_1",
            "conditioning_2",
            "conditioning_from",
            "conditioning_to",
            "positive",
            "negative",
        ]
        static let maximumDepth = 64

        init?(json: String) {
            guard let data = json.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data),
                  let root = object as? [String: Any] else {
                return nil
            }

            var nodes: [Int: Node] = [:]
            for (key, value) in root {
                guard let id = Int(key),
                      let dictionary = value as? [String: Any],
                      let classType = dictionary["class_type"] as? String else {
                    continue
                }

                let rawInputs = dictionary["inputs"] as? [String: Any] ?? [:]
                var inputs: [String: JSONValue] = [:]
                for (inputKey, inputValue) in rawInputs {
                    inputs[inputKey] = Self.jsonValue(inputValue)
                }
                nodes[id] = Node(id: id, classType: classType, inputs: inputs)
            }

            guard !nodes.isEmpty else { return nil }
            self.nodes = nodes
        }

        func parse(raw: String) -> ParsedMetadata {
            guard let sampler = resolveSampler() else {
                return ParsedMetadata(rawParameters: raw)
            }

            let guider = linkedNode("guider", of: sampler)
            let positive = textInput("positive", of: sampler)
                ?? guider.flatMap { textInput("positive", of: $0) }
                ?? guider.flatMap { textInput("conditioning", of: $0) }
                ?? textInput("conditioning", of: sampler)
            let negative = textInput("negative", of: sampler)
                ?? guider.flatMap { textInput("negative", of: $0) }

            let modelNode = linkedNode("model", of: sampler)
                ?? guider.flatMap { linkedNode("model", of: $0) }
            var loras: [LoraEntry] = []
            var modelName: String?
            if let modelNode {
                collectModel(
                    nodeID: modelNode.id,
                    visited: [],
                    loras: &loras,
                    modelName: &modelName,
                    depth: 0
                )
            }

            let seed = seedValue(from: sampler)
                ?? linkedNode("noise", of: sampler).flatMap { seedValue(from: $0) }
            let steps = stepsValue(from: sampler)
            let cfg = doubleValue(sampler.inputs["cfg"])
                ?? guider.flatMap { doubleValue($0.inputs["cfg"]) }
            let samplerName = stringValue(sampler.inputs["sampler_name"])
                ?? linkedNode("sampler", of: sampler).flatMap {
                    stringValue($0.inputs["sampler_name"])
                }

            return ParsedMetadata(
                prompt: positive,
                negativePrompt: negative,
                seed: seed,
                model: modelName,
                sampler: samplerName,
                steps: steps,
                cfgScale: cfg,
                loras: loras,
                rawParameters: raw
            )
        }

        // MARK: - Sampler resolution

        private func resolveSampler() -> Node? {
            let outputs = nodes.values.filter { Self.outputTypes.contains($0.classType) }
            if !outputs.isEmpty {
                var best: (node: Node, distance: Int)?
                var queue: [(id: Int, distance: Int)] = outputs.map { ($0.id, 0) }
                var visited = Set<Int>()
                var index = 0

                while index < queue.count {
                    let current = queue[index]
                    index += 1

                    guard visited.insert(current.id).inserted,
                          let node = nodes[current.id] else {
                        continue
                    }

                    if current.distance > 0, isSamplerNode(node) {
                        if let currentBest = best {
                            if current.distance < currentBest.distance
                                || (current.distance == currentBest.distance
                                    && node.id < currentBest.node.id) {
                                best = (node, current.distance)
                            }
                        } else {
                            best = (node, current.distance)
                        }
                    }

                    for value in node.inputs.values {
                        if case .link(let target) = value {
                            queue.append((target, current.distance + 1))
                        }
                    }
                }

                if let best {
                    return best.node
                }
            }

            return nodes.values
                .filter(isSamplerNode)
                .sorted { $0.id < $1.id }
                .first
        }

        private func isSamplerNode(_ node: Node) -> Bool {
            if Self.samplerTypes.contains(node.classType) {
                return true
            }
            if node.inputs["positive"] != nil {
                return true
            }
            let hasGuider = node.inputs["guider"] != nil
            let hasSchedule = node.inputs["noise"] != nil || node.inputs["sigmas"] != nil
            return hasGuider && hasSchedule
        }

        // MARK: - Conditioning text

        private func textInput(_ key: String, of node: Node) -> String? {
            guard let value = node.inputs[key] else { return nil }

            switch value {
            case .link(let target):
                var visited = Set<Int>()
                var texts: [String] = []
                collectText(
                    nodeID: target,
                    role: key == "negative" ? .negative : .positive,
                    visited: &visited,
                    texts: &texts,
                    depth: 0
                )
                return joinedTexts(texts)

            case .string(let text):
                return normalizedText(text)

            default:
                return nil
            }
        }

        private func collectText(
            nodeID: Int,
            role: Role,
            visited: inout Set<Int>,
            texts: inout [String],
            depth: Int
        ) {
            guard depth < Self.maximumDepth,
                  visited.insert(nodeID).inserted,
                  let node = nodes[nodeID] else {
                return
            }

            // ゼロ化された負プロンプトは「無し」として扱う。
            if node.classType.localizedCaseInsensitiveContains("zeroout") {
                return
            }

            for key in Self.textKeys {
                guard let value = node.inputs[key] else { continue }

                switch value {
                case .string(let text):
                    appendText(text, to: &texts)
                case .link(let target):
                    collectText(
                        nodeID: target,
                        role: role,
                        visited: &visited,
                        texts: &texts,
                        depth: depth + 1
                    )
                default:
                    break
                }
            }

            for key in Self.conditioningKeys {
                if role == .positive && key == "negative" { continue }
                if role == .negative && key == "positive" { continue }

                guard let value = node.inputs[key],
                      case .link(let target) = value else {
                    continue
                }
                collectText(
                    nodeID: target,
                    role: role,
                    visited: &visited,
                    texts: &texts,
                    depth: depth + 1
                )
            }
        }

        private func appendText(_ text: String, to texts: inout [String]) {
            guard let normalized = normalizedText(text), !texts.contains(normalized) else {
                return
            }
            texts.append(normalized)
        }

        private func joinedTexts(_ texts: [String]) -> String? {
            let joined = texts.joined(separator: "\n")
            return joined.isEmpty ? nil : joined
        }

        // MARK: - Model and LoRA

        private func collectModel(
            nodeID: Int,
            visited: Set<Int>,
            loras: inout [LoraEntry],
            modelName: inout String?,
            depth: Int
        ) {
            guard depth < Self.maximumDepth,
                  !visited.contains(nodeID),
                  let node = nodes[nodeID] else {
                return
            }

            var visited = visited
            visited.insert(nodeID)

            if modelName == nil {
                modelName = loaderName(in: node)
            }

            if let lora = loraEntry(in: node),
               !loras.contains(where: { sameLoraName($0.name, lora.name) }) {
                loras.append(lora)
            }

            let modelKeys = node.inputs.keys
                .filter { $0 == "model" || $0.hasPrefix("model") }
                .sorted()
            for key in modelKeys {
                guard let value = node.inputs[key],
                      case .link(let target) = value else {
                    continue
                }
                collectModel(
                    nodeID: target,
                    visited: visited,
                    loras: &loras,
                    modelName: &modelName,
                    depth: depth + 1
                )
            }
        }

        private func loaderName(in node: Node) -> String? {
            for key in ["unet_name", "ckpt_name"] {
                if let name = stringValue(node.inputs[key]), !name.isEmpty {
                    return name
                }
            }
            return nil
        }

        private func loraEntry(in node: Node) -> LoraEntry? {
            guard let name = stringValue(node.inputs["lora_name"]), !name.isEmpty else {
                return nil
            }
            return LoraEntry(
                name: name,
                weight: doubleValue(node.inputs["strength_model"])
            )
        }

        // MARK: - Scalar fields

        private func seedValue(from node: Node) -> Int64? {
            for key in ["seed", "noise_seed"] {
                guard let value = node.inputs[key] else { continue }

                if let integer = integerValue(value) {
                    return integer
                }

                guard case .link(let target) = value,
                      let linked = nodes[target] else {
                    continue
                }
                for linkedKey in ["seed", "noise_seed", "value"] {
                    if let integer = linked.inputs[linkedKey].flatMap(integerValue) {
                        return integer
                    }
                }
            }
            return nil
        }

        private func stepsValue(from node: Node) -> Int? {
            if let steps = node.inputs["steps"].flatMap(integerValue), steps > 0 {
                return Int(steps)
            }

            guard let sigmas = linkedNode("sigmas", of: node),
                  let steps = sigmas.inputs["steps"].flatMap(integerValue),
                  steps > 0 else {
                return nil
            }
            return Int(steps)
        }

        private func linkedNode(_ key: String, of node: Node) -> Node? {
            guard let value = node.inputs[key],
                  case .link(let target) = value else {
                return nil
            }
            return nodes[target]
        }

        private func stringValue(_ value: JSONValue?) -> String? {
            guard let value, case .string(let text) = value else { return nil }
            return normalizedText(text)
        }

        private func integerValue(_ value: JSONValue) -> Int64? {
            switch value {
            case .integer(let integer):
                return integer
            case .number(let number):
                guard number.rounded() == number,
                      number >= -9_223_372_036_854_775_808.0,
                      number < 9_223_372_036_854_775_808.0 else {
                    return nil
                }
                return Int64(number)
            case .string(let text):
                return Int64(text.trimmingCharacters(in: .whitespacesAndNewlines))
            default:
                return nil
            }
        }

        private func doubleValue(_ value: JSONValue?) -> Double? {
            guard let value else { return nil }

            switch value {
            case .integer(let integer):
                return Double(integer)
            case .number(let number):
                return number
            case .string(let text):
                return Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
            default:
                return nil
            }
        }

        private func normalizedText(_ text: String) -> String? {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return trimmed.precomposedStringWithCanonicalMapping
        }

        private func sameLoraName(_ lhs: String, _ rhs: String) -> Bool {
            lhs.compare(rhs, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }

        // MARK: - JSON conversion

        private static func jsonValue(_ value: Any) -> JSONValue {
            if let text = value as? String {
                return .string(text)
            }

            if let number = value as? NSNumber {
                if CFGetTypeID(number) == CFBooleanGetTypeID() {
                    return .bool
                }

                let text = number.stringValue
                if let integer = Int64(text) {
                    return .integer(integer)
                }
                if let double = Double(text) {
                    return .number(double)
                }
                return .other
            }

            if let array = value as? [Any], array.count == 2 {
                let target: Int?
                if let text = array[0] as? String {
                    target = Int(text)
                } else if let number = array[0] as? NSNumber,
                          CFGetTypeID(number) != CFBooleanGetTypeID() {
                    target = number.intValue
                } else {
                    target = nil
                }

                if let target,
                   array[1] is NSNumber {
                    return .link(target)
                }
            }

            return .other
        }
    }
}
