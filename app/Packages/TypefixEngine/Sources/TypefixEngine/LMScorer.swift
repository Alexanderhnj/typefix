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
    /// The first token of words looked at before. Touched on `queue` only.
    private var firstTokens: [String: Int] = [:]
    /// Starts shorter than this are cheaper to run again than to look up.
    private static let memoryMinTokens = 8, memoryMaxTokens = 1024

    private let residency = ModelResidency()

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
        residency.touch()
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
            // a start that is part of a longer one read before is not worth forgetting that one for: the next word
            // of the sentence needs it again
            if done < q || memory == nil { memory = q <= Self.memoryMaxTokens ? (prefix, layers.map(\.state)) : nil }
            for layer in layers {
                let kv = layer.state
                layer.state = [repeated(kv[0], count: rows, axis: 0), repeated(kv[1], count: rows, axis: 0)]
            }
            cache = layers
        }
        // Row b holds its tokens from position q: the last shared token, then its own tokens but the last, which
        // nothing is asked about. What each of them should be followed by is the same row, one token on.
        let width = seqs.map(\.count).max()! - q - 1
        var ids = [Int32](repeating: 0, count: rows * width), next = ids
        var mask = [Float](repeating: 0, count: rows * width)
        for (b, s) in seqs.enumerated() {
            for t in 0..<(s.count - q - 1) {
                ids[b * width + t] = Int32(s[q + t]); next[b * width + t] = Int32(s[q + t + 1])
                mask[b * width + t] = 1
            }
        }
        let logits = model(MLXArray(ids, [rows, width]), cache: cache).asType(.float32)
        // only the wanted token's number is needed: the full table of log-probabilities is never made
        let target = MLXArray(next, [rows, width]).expandedDimensions(axis: -1)
        let tokenLogp = takeAlong(logits, target, axis: -1).squeezed(axis: -1) - logSumExp(logits, axis: -1)
        let total = (tokenLogp * MLXArray(mask, [rows, width])).sum(axis: 1)
        eval(total)
        return total.asArray(Float.self).map(Double.init)
    }
}

/// Keeps the model where the GPU can reach it while the user types. Left alone, macOS maps the model's memory again
/// for every piece of work, which costs more than the work itself for a word or two (measured: 35 ms down to 21).
/// It lets go after a pause, so the memory can be used by others while nobody types. Does nothing before macOS 15.
final class ModelResidency: @unchecked Sendable {
    private let lock = NSLock()
    private var ticket: WiredMemoryTicket?
    private var lastUse = DispatchTime.now()
    static let pause = 20.0

    func touch() {
        lock.lock(); defer { lock.unlock() }
        lastUse = .now()
        guard ticket == nil else { return }
        let new = WiredMemoryTicket(size: MLX.GPU.activeMemory + (64 << 20), policy: WiredMaxPolicy())
        ticket = new
        Task { _ = await new.start() }
        releaseLater(new, after: Self.pause)
    }

    private func releaseLater(_ ticket: WiredMemoryTicket, after seconds: Double) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self else { Task { _ = await ticket.end() }; return }
            self.lock.lock()
            let idle = Double(DispatchTime.now().uptimeNanoseconds - self.lastUse.uptimeNanoseconds) / 1e9
            if idle >= Self.pause { self.ticket = nil }
            self.lock.unlock()
            if idle >= Self.pause { Task { _ = await ticket.end() } } else { self.releaseLater(ticket, after: Self.pause - idle + 1) }
        }
    }
}

/// One word to look at before anything is scored: where it is, and what else could stand there.
public struct ScreenItem: Sendable {
    /// The word, in the text given to `screen` (UTF-16). A space comes before it, or it starts the text.
    public let range: NSRange
    public let options: [String]
    public init(range: NSRange, options: [String]) { self.range = range; self.options = options }
}

extension LMScorer {
    /// Reads `text` once and says, for each word and each of its options, how much more likely the option is than
    /// the word itself after what comes before it. Only an option's first token is looked at, so the number is the
    /// most it can be: an option that is hopeless here is hopeless once the rest is read too. One reading answers
    /// for every word, which is what makes it possible to offer the model many options and score only a few.
    public func screen(_ text: String, _ items: [ScreenItem]) -> [[Double]] {
        queue.sync { screenLocked(text, items) }
    }

    private func screenLocked(_ text: String, _ items: [ScreenItem]) -> [[Double]] {
        guard !items.isEmpty else { return [] }
        residency.touch()
        let ns = text as NSString
        // the tokenizer never joins a word with the one before it, so the text can be cut before each word
        var ids = [bos]
        var spots: [(start: Int, length: Int)] = []
        var at = 0
        func encode(_ s: String) -> [Int] { s.isEmpty ? [] : tokenizer.encode(text: s, addSpecialTokens: false) }
        for item in items {
            let start = max(at, item.range.location > 0 ? item.range.location - 1 : 0)
            ids += encode(ns.substring(with: NSRange(location: at, length: start - at)))
            let word = encode(ns.substring(with: NSRange(location: start, length: NSMaxRange(item.range) - start)))
            spots.append((ids.count, word.count))
            ids += word
            at = NSMaxRange(item.range)
        }
        let firsts = items.map { item in
            item.options.map { option -> Int in
                let piece = item.range.location > 0 ? " " + option : option
                if let known = firstTokens[piece] { return known }
                let first = encode(piece).first ?? bos
                if firstTokens.count > 50_000 { firstTokens.removeAll() }
                firstTokens[piece] = first
                return first
            }
        }
        // the token before the first word has to be read again: what follows it is the question
        let needed = spots[0].start - 1
        let layers = (0..<model.kvHeads.count).map { _ in KVCacheSimple() }
        var done = 0
        if let m = memory {
            var c = 0
            let limit = min(m.tokens.count, needed)
            while c < limit && m.tokens[c] == ids[c] { c += 1 }
            if c >= Self.memoryMinTokens {
                for (layer, kv) in zip(layers, m.state) {
                    layer.state = c == m.tokens.count ? kv : kv.map { $0[0..., 0..., ..<c, 0...] }
                }
                done = c
            }
        }
        let logits = model(MLXArray(ids[done...].map(Int32.init)).reshaped(1, ids.count - done), cache: layers)
        // one row for every token of every word
        var rows: [Int32] = [], targets: [Int32] = []
        for spot in spots {
            for i in 0..<spot.length { rows.append(Int32(spot.start - 1 + i - done)); targets.append(Int32(ids[spot.start + i])) }
        }
        let picked = logits[0][MLXArray(rows)].asType(.float32)
        let logp = picked - logSumExp(picked, axis: -1, keepDims: true)
        let own = takeAlong(logp, MLXArray(targets).expandedDimensions(axis: -1), axis: -1).squeezed(axis: -1)
        let width = max(1, firsts.map(\.count).max() ?? 1)
        var wordRows: [Int32] = [], wanted = [Int32](repeating: 0, count: items.count * width)
        var row = 0
        for (i, spot) in spots.enumerated() {
            wordRows.append(Int32(row))
            row += spot.length
            for (j, token) in firsts[i].enumerated() { wanted[i * width + j] = Int32(token) }
        }
        let others = takeAlong(logp[MLXArray(wordRows)], MLXArray(wanted, [items.count, width]), axis: -1)
        eval(own, others)
        if ids.count <= Self.memoryMaxTokens { memory = (ids, layers.map(\.state)) }
        let ownValues = own.asArray(Float.self), otherValues = others.asArray(Float.self)
        row = 0
        return spots.enumerated().map { i, spot in
            let typed = ownValues[row..<(row + spot.length)].reduce(0, +)
            row += spot.length
            return firsts[i].indices.map { Double(otherValues[i * width + $0] - typed) }
        }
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
