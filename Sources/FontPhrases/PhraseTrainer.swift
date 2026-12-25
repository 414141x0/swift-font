// FontPhrases/PhraseTrainer.swift
// Learns a model from sentences whose words or phrases are marked.

/// Makes a `PhraseModel` out of examples, with an averaged perceptron. Give it sentences, train, and take the model.
public struct PhraseTrainer: Sendable {
    /// The features present at each place that could be a boundary, 13 each, and whether it is one.
    private var features: [UInt32] = []
    private var isBoundary: [Bool] = []
    private var numbers: [Key: UInt32] = [:]
    private var keys: [Key] = []

    private struct Key: Hashable { var feature: PhraseModel.Feature; var a: UInt32; var b: UInt32; var c: UInt32 }

    public init() {}

    /// A sentence and the positions in it where words or phrases begin.
    public mutating func add(_ scalars: [UInt32], boundaries: [Int]) {
        var next = 0
        for i in stride(from: 1, to: scalars.count, by: 1) {
            while next < boundaries.count, boundaries[next] < i { next &+= 1 }
            isBoundary.append(next < boundaries.count && boundaries[next] == i)
            for f in PhraseModel.Feature.allCases {
                let start = i &+ Self.start(f), end = start &+ f.length
                guard start >= 0, end <= scalars.count else { features.append(.max); continue }
                let key = Key(feature: f, a: scalars[start], b: f.length > 1 ? scalars[start &+ 1] : 0, c: f.length > 2 ? scalars[start &+ 2] : 0)
                if let n = numbers[key] { features.append(n) } else {
                    let n = UInt32(keys.count)
                    numbers[key] = n
                    keys.append(key)
                    features.append(n)
                }
            }
        }
    }

    /// A sentence with `separator` between its words or phrases.
    public mutating func add(_ sentence: String, separator: Unicode.Scalar = "\u{2581}") {
        var scalars: [UInt32] = [], boundaries: [Int] = []
        for c in sentence.unicodeScalars {
            if c == separator { boundaries.append(scalars.count) } else { scalars.append(c.value) }
        }
        add(scalars, boundaries: boundaries)
    }

    /// Where a feature's first character is, from the boundary.
    private static func start(_ f: PhraseModel.Feature) -> Int {
        switch f {
        case .one1, .three1: -3
        case .one2, .two1, .three2: -2
        case .one3, .two2, .three3: -1
        case .one4, .two3, .three4: 0
        case .one5: 1
        case .one6: 2
        }
    }

    /// Goes over the examples `rounds` times. Features seen fewer than `minimumCount` times are left out: they would
    /// only learn the examples by heart.
    public func train(rounds: Int = 10, minimumCount: Int = 2) -> PhraseModel {
        var counts = [Int](repeating: 0, count: keys.count)
        for f in features where f != .max { counts[Int(f)] &+= 1 }
        // Each weight, and the sum of what was added to it times when, from which the average over time follows.
        var weights = [Float](repeating: 0, count: keys.count), late = weights
        var bias: Float = 0, lateBias: Float = 0, time: Float = 1
        let n = isBoundary.count
        // Going through in steps that share no factor with the count mixes sentences without needing chance.
        var step = max(1, Int(Double(n) * 0.618)) | 1
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
        while n > 0, gcd(step, n) != 1 { step &+= 2 }
        for _ in 0..<rounds {
            var e = 0
            for _ in 0..<n {
                var sum = bias
                for k in e &* 13..<e &* 13 &+ 13 where features[k] != .max && counts[Int(features[k])] >= minimumCount { sum += weights[Int(features[k])] }
                let wanted: Float = isBoundary[e] ? 1 : -1
                // Asking for some distance makes it surer of itself on text it hasn't seen.
                if sum * wanted <= 2 {
                    for k in e &* 13..<e &* 13 &+ 13 where features[k] != .max && counts[Int(features[k])] >= minimumCount {
                        weights[Int(features[k])] += wanted
                        late[Int(features[k])] += wanted * time
                    }
                    bias += wanted; lateBias += wanted * time
                }
                time += 1
                e = (e &+ step) % n
            }
        }
        var largest: Float = 1
        for i in weights.indices { weights[i] -= late[i] / time; largest = max(largest, abs(weights[i])) }
        let scale = min(1000, 30_000 / largest)
        var out: [PhraseModel.Weight] = []
        for (i, k) in keys.enumerated() {
            let w = Int16((weights[i] * scale).rounded())
            if w != 0 { out.append(PhraseModel.Weight(k.feature, SIMD3(k.a, k.b, k.c), w)) }
        }
        return PhraseModel(out, threshold: Int32((-2 * (bias - lateBias / time) * scale).rounded()))
    }
}
