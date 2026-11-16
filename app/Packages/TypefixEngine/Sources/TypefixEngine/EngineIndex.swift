import Foundation

/// A sorted list of 64-bit hashes, each with the number of a word. Binary search, no allocation.
struct HashPostings {
    let keys: UnsafeBufferPointer<UInt64>
    let values: UnsafeBufferPointer<Int32>

    /// The word numbers stored under `key`, lowest first.
    func values(for key: UInt64) -> Slice<UnsafeBufferPointer<Int32>> {
        var lo = 0, hi = keys.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if keys[mid] < key { lo = mid + 1 } else { hi = mid }
        }
        var end = lo
        while end < keys.count && keys[end] == key { end += 1 }
        return values[lo..<end]
    }
}

/// A set of words stored as sorted hashes: far smaller than a `Set<String>`, and collisions at 64 bits do not occur
/// in lists this size.
struct WordHashes {
    let hashes: UnsafeBufferPointer<UInt64>

    func contains(_ word: String) -> Bool {
        let key = StableHash.of(word)
        var lo = 0, hi = hashes.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if hashes[mid] < key { lo = mid + 1 } else { hi = mid }
        }
        return lo < hashes.count && hashes[lo] == key
    }
}

enum StableHash {
    /// FNV-1a over the UTF-8 bytes.
    static func of(_ word: String) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in word.utf8 { h = (h ^ UInt64(b)) &* 0x100_0000_01b3 }
        return h
    }
}

/// What the engine would otherwise work out from its word lists at every launch: the SymSpell deletes, the
/// phonetic codes and the names in the dictionaries. Worked out once and kept in a file that is memory-mapped, so a
/// later launch takes a millisecond and the pages can be dropped by the system at any time. The file only holds
/// what comes from the bundled word lists, and can be deleted at any time.
final class EngineIndex: @unchecked Sendable {
    /// Bump when the file layout or what goes into it changes.
    private static let formatVersion: UInt64 = 1
    private static let magic: UInt64 = 0x5459_5046_4958_4958  // an arbitrary mark
    private static let headerWords = 7

    struct Contents {
        var symspell: [(UInt64, Int32)]    // sorted by hash, then word number
        var phonetic: [(UInt64, Int32)]    // the same
        var names: [UInt64]                // each list sorted
        var danishNames: [UInt64]
        var acronyms: [UInt64]
    }

    let symspell: HashPostings
    let phonetic: HashPostings
    let names: WordHashes
    let danishNames: WordHashes
    let acronyms: WordHashes
    private let base: UnsafeRawPointer
    private let size: Int
    private let mapped: Bool

    deinit {
        if mapped { munmap(UnsafeMutableRawPointer(mutating: base), size) } else { UnsafeMutableRawPointer(mutating: base).deallocate() }
    }

    /// Maps the file for these `sources` from `directory`, or builds it and writes it there first. Works without a
    /// folder to write to: the index then stays in memory.
    static func open(directory: URL?, sources: [URL], build: () -> Contents) -> EngineIndex {
        let file = directory?.appendingPathComponent("index-\(identity(of: sources)).bin")
        if let file, let index = map(file) { return index }
        let bytes = serialize(build())
        if let directory, let file {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if (try? Data(bytes).write(to: file, options: .atomic)) != nil {
                removeOldFiles(in: directory, keeping: file)
                if let index = map(file) { return index }
            }
        }
        let memory = UnsafeMutableRawPointer.allocate(byteCount: bytes.count, alignment: 8)
        bytes.withUnsafeBytes { memory.copyMemory(from: $0.baseAddress!, byteCount: bytes.count) }
        return EngineIndex(base: UnsafeRawPointer(memory), size: bytes.count, mapped: false)!
    }

    /// Changes with the app's word lists (a new version has other files, or the same ones with a new date).
    private static func identity(of sources: [URL]) -> String {
        var key = "\(formatVersion)"
        for url in sources {
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            key += "|\(url.lastPathComponent):\(attributes?[.size] ?? 0):\((attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        }
        return String(StableHash.of(key), radix: 16)
    }

    private static func map(_ file: URL) -> EngineIndex? {
        let fd = Darwin.open(file.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size >= headerWords * 8 else { return nil }
        let size = Int(info.st_size)
        guard let memory = mmap(nil, size, PROT_READ, MAP_PRIVATE, fd, 0), memory != MAP_FAILED else { return nil }
        guard let index = EngineIndex(base: UnsafeRawPointer(memory), size: size, mapped: true) else {
            munmap(memory, size)
            return nil
        }
        return index
    }

    /// Nil when the layout's sizes do not add up: a damaged file.
    private init?(base: UnsafeRawPointer, size: Int, mapped: Bool) {
        let header = UnsafeBufferPointer(start: base.assumingMemoryBound(to: UInt64.self), count: Self.headerWords)
        guard header[0] == Self.magic, header[1] == Self.formatVersion else { return nil }
        // each entry takes at least 8 bytes, which also keeps the sums below from overflowing
        guard header[2...].allSatisfy({ $0 <= UInt64(size / 8) }) else { return nil }
        let counts = header[2...].map { Int($0) }
        let (sym, phon, nameCount, daCount, acronymCount) = (counts[0], counts[1], counts[2], counts[3], counts[4])
        let hashes = sym + phon + nameCount + daCount + acronymCount
        guard (Self.headerWords + hashes) * 8 + (sym + phon) * 4 == size else { return nil }
        var hashAt = base.assumingMemoryBound(to: UInt64.self) + Self.headerWords
        func nextHashes(_ n: Int) -> UnsafeBufferPointer<UInt64> {
            defer { hashAt += n }
            return UnsafeBufferPointer(start: hashAt, count: n)
        }
        let symKeys = nextHashes(sym), phonKeys = nextHashes(phon)
        names = WordHashes(hashes: nextHashes(nameCount))
        danishNames = WordHashes(hashes: nextHashes(daCount))
        acronyms = WordHashes(hashes: nextHashes(acronymCount))
        let numbers = UnsafeRawPointer(hashAt).assumingMemoryBound(to: Int32.self)
        symspell = HashPostings(keys: symKeys, values: UnsafeBufferPointer(start: numbers, count: sym))
        phonetic = HashPostings(keys: phonKeys, values: UnsafeBufferPointer(start: numbers + sym, count: phon))
        self.base = base
        self.size = size
        self.mapped = mapped
    }

    private static func serialize(_ c: Contents) -> [UInt8] {
        var out: [UInt8] = []
        let hashes = c.symspell.count + c.phonetic.count + c.names.count + c.danishNames.count + c.acronyms.count
        out.reserveCapacity((headerWords + hashes) * 8 + (c.symspell.count + c.phonetic.count) * 4)
        func append<T>(_ values: [T]) { values.withUnsafeBytes { out.append(contentsOf: $0) } }
        append([magic, formatVersion, UInt64(c.symspell.count), UInt64(c.phonetic.count), UInt64(c.names.count),
                UInt64(c.danishNames.count), UInt64(c.acronyms.count)])
        append(c.symspell.map(\.0))
        append(c.phonetic.map(\.0))
        append(c.names)
        append(c.danishNames)
        append(c.acronyms)
        append(c.symspell.map(\.1))
        append(c.phonetic.map(\.1))
        return out
    }

    private static func removeOldFiles(in directory: URL, keeping file: URL) {
        let all = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for old in all where old.lastPathComponent.hasPrefix("index-") && old.pathExtension == "bin"
            && old.lastPathComponent != file.lastPathComponent {
            try? FileManager.default.removeItem(at: old)
        }
    }
}
