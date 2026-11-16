import Foundation
import MLX
import MLXLLM
import MLXLMCommon
import Tokenizers

/// Scores candidate sentences with Qwen3 0.6B on the GPU. The LM only ranks dictionary candidates;
/// it never writes text. All candidates of one word go in one batch, and the shared start of the
/// sentence runs once: its key/value cache is copied to every row.
public final class LMScorer: @unchecked Sendable {
    private let model: Qwen3Model
    private let tokenizer: any Tokenizers.Tokenizer
    private let bos: Int
    private let queue = DispatchQueue(label: "dk.typefix.lm", qos: .userInitiated)
    /// The last sentence start the model read, and its key/value cache (one row, per layer). The next word in
    /// the same text usually starts with it, so only the new tokens run. Touched on `queue` only.
    private var memory: (tokens: [Int], state: [[MLXArray]])?
    /// Starts shorter than this are cheaper to run again than to look up.
    private static let memoryMinTokens = 8, memoryMaxTokens = 1024

    private init(model: Qwen3Model, tokenizer: any Tokenizers.Tokenizer) {
        self.model = model
        self.tokenizer = tokenizer
        // Qwen has no BOS token; <|endoftext|> separates documents in pre-training.
        bos = tokenizer.bosTokenId ?? tokenizer.eosTokenId ?? 151_643
    }

    public static func load(directory: URL) async throws -> LMScorer {
        let data = try Data(contentsOf: directory.appendingPathComponent("config.json"))
        let base = try JSONDecoder().decode(BaseConfiguration.self, from: data)
        let config = try JSONDecoder().decode(Qwen3Configuration.self, from: data)
        let model = Qwen3Model(config)
        try await loadWeights(modelDirectory: directory, model: model,
                              perLayerQuantization: base.perLayerQuantization)
        let tokenizer = try await AutoTokenizer.from(modelFolder: directory)
        MLX.GPU.set(cacheLimit: 64 * 1024 * 1024)
        let scorer = LMScorer(model: model, tokenizer: tokenizer)
        _ = scorer.score(["Warm up the model.", "Warm up the modal."])
        return scorer
    }

    /// Hands the GPU buffers kept for reuse back to the system.
    public static func releaseMemory() { MLX.GPU.clearCache() }

    /// Forgets the sentence it read last (memory pressure, or the user moved to another field).
    public func forgetSentence() { queue.async { self.memory = nil } }

    public func tokens(_ text: String) -> [Int] {
        [bos] + tokenizer.encode(text: text, addSpecialTokens: false)
    }

    /// Natural-log probability of each text (after the shared start, which is the same for all of them
    /// and so does not change the ranking).
    public func score(_ texts: [String]) -> [Double] {
        queue.sync { scoreLocked(texts) }
    }

    private func scoreLocked(_ texts: [String]) -> [Double] {
        guard !texts.isEmpty else { return [] }
        let seqs = texts.map(tokens)
        let minLen = seqs.map(\.count).min()!
        var p = 0
        while p < minLen && seqs.allSatisfy({ $0[p] == seqs[0][p] }) { p += 1 }
        p = max(1, min(p, minLen - 1))
        let q = p - 1                     // tokens that only fill the cache
        let rows = seqs.count
        var cache: [KVCache]? = nil
        if q > 0 {
            let layers = (0..<model.kvHeads.count).map { _ in KVCacheSimple() }
            let prefix = Array(seqs[0][..<q])
            // the part of this start the model has read already: from the last word, in the same text
            var done = 0
            if let m = memory {
                var c = 0
                let limit = min(m.tokens.count, q)
                while c < limit && m.tokens[c] == prefix[c] { c += 1 }
                if c >= Self.memoryMinTokens {
                    for (layer, kv) in zip(layers, m.state) {
                        layer.state = c == m.tokens.count ? kv : kv.map { $0[0..., 0..., ..<c, 0...] }
                    }
                    done = c
                }
            }
            if done < q {
                _ = model.model(MLXArray(prefix[done...].map(Int32.init)).reshaped(1, q - done), cache: layers)
            }
            memory = q <= Self.memoryMaxTokens ? (prefix, layers.map(\.state)) : nil
            for layer in layers {
                let kv = layer.state
                layer.state = [repeated(kv[0], count: rows, axis: 0), repeated(kv[1], count: rows, axis: 0)]
            }
            cache = layers
        }
        // Row b holds its tokens from position q: the last shared token, then its own tokens.
        let width = seqs.map(\.count).max()! - q
        var ids = [Int32](repeating: 0, count: rows * width)
        var mask = [Float](repeating: 0, count: rows * (width - 1))
        for (b, s) in seqs.enumerated() {
            for (t, tok) in s[q...].enumerated() { ids[b * width + t] = Int32(tok) }
            for t in 0..<(s.count - q - 1) { mask[b * (width - 1) + t] = 1 }
        }
        let x = MLXArray(ids, [rows, width])
        let logits = model(x, cache: cache)[0..., ..<(width - 1), 0...].asType(.float32)
        let logp = logits - logSumExp(logits, axis: -1, keepDims: true)
        let target = x[0..., 1...].expandedDimensions(axis: -1)
        let tokenLogp = takeAlong(logp, target, axis: -1).squeezed(axis: -1)
        let total = (tokenLogp * MLXArray(mask, [rows, width - 1])).sum(axis: 1)
        eval(total)
        return total.asArray(Float.self).map(Double.init)
    }
}

/// Builds the sentences the LM compares: everything left of the word, the candidate, and the next
/// three words to the right ("right3" in Phase 0).
public enum LMContext {
    public static func rightWords(_ rest: String, _ n: Int) -> String {
        let parts = rest.split(separator: " ", omittingEmptySubsequences: false)
        return parts.prefix(rest.hasPrefix(" ") ? n + 1 : n).joined(separator: " ")
    }

    /// `maxLeft`: characters of left context to keep (cut at a word boundary).
    public static func texts(text: String, range: NSRange, typed: String, candidates: [String],
                             maxLeft: Int = 400) -> [String] {
        let ns = text as NSString
        var left = ns.substring(to: range.location)
        if (left as NSString).length > maxLeft {
            let cut = (left as NSString).substring(from: (left as NSString).length - maxLeft)
            left = cut.firstIndex(of: " ").map { String(cut[cut.index(after: $0)...]) } ?? cut
        }
        let right = rightWords(ns.substring(from: range.location + range.length), 3)
        return candidates.map { left + matchCase(typed, $0) + right }
    }
}
