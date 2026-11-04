import Foundation

/// セッション内で固定のシャッフル。同じseedと同じ入力なら同じ順序を返す。
struct SessionShuffle: Sendable {
    let seed: UInt64

    init(seed: UInt64 = UInt64.random(in: UInt64.min...UInt64.max)) {
        self.seed = seed
    }

    func shuffled<T>(_ values: [T]) -> [T] {
        guard values.count > 1 else { return values }

        var generator = SplitMix64(state: seed)
        var result = values
        for index in stride(from: result.count - 1, through: 1, by: -1) {
            let other = Int.random(in: 0...index, using: &generator)
            result.swapAt(index, other)
        }
        return result
    }
}

/// 再現性のあるシャッフル用の簡易PRNG（SplitMix64）。
private struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58476D1CE4E5B9
        value = (value ^ (value >> 27)) &* 0x94D049BB133111EB
        return value ^ (value >> 31)
    }
}
