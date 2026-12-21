import Foundation

/// 清理查重持久化哈希缓存（按 `路径 + 文件大小 + 修改时间(ms)` 精准索引 SHA-256）。
/// 存储在 `~/Library/Caches/com.maple.app/cleaner-hash-cache-v1.tsv`，
/// 受「清除 Maple 缓存」统一管理；二次扫描命中率接近 100%，大幅缩短查重耗时。
final class CleanerScanCache {
    static let shared = CleanerScanCache()

    struct Entry {
        let size: Int64
        let mtimeMs: Int64
        let sha256: String
    }

    private let lock = NSLock()
    private let cacheURL: URL
    private var entries: [String: Entry] = [:]
    private var hasLoaded = false
    private var isDirty = false
    private static let maxEntries = 30_000

    private(set) var sessionHits: Int = 0
    private(set) var sessionMisses: Int = 0

    static var defaultCacheURL: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("com.maple.app", isDirectory: true)
            .appendingPathComponent("cleaner-hash-cache-v1.tsv")
    }

    init(cacheURL: URL? = nil) {
        self.cacheURL = cacheURL ?? Self.defaultCacheURL
    }

    var entryCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    var diskSizeBytes: Int64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: cacheURL.path),
              let size = attrs[.size] as? Int64 else {
            return 0
        }
        return size
    }

    func resetSessionStats() {
        lock.lock()
        sessionHits = 0
        sessionMisses = 0
        lock.unlock()
    }

    func loadIfNeeded() {
        lock.lock()
        if hasLoaded {
            lock.unlock()
            return
        }
        hasLoaded = true
        let url = cacheURL
        lock.unlock()

        guard let content = try? String(contentsOf: url, encoding: .utf8), !content.isEmpty else {
            return
        }

        var loaded: [String: Entry] = [:]
        loaded.reserveCapacity(min(Self.maxEntries, 4096))

        for line in content.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false)
            guard parts.count == 4,
                  let size = Int64(parts[0]), size >= 0,
                  let mtimeMs = Int64(parts[1]),
                  parts[2].count == 64 else {
                continue
            }
            guard let path = Self.unescapePath(String(parts[3])), !path.isEmpty else {
                continue
            }
            loaded[path] = Entry(size: size, mtimeMs: mtimeMs, sha256: String(parts[2]))
            if loaded.count >= Self.maxEntries { break }
        }

        lock.lock()
        if entries.isEmpty {
            entries = loaded
        } else {
            for (k, v) in loaded where entries[k] == nil {
                entries[k] = v
            }
        }
        lock.unlock()
    }

    func cachedHash(path: String, size: Int64, mtime: Date) -> String? {
        let targetMs = Self.milliseconds(from: mtime)
        lock.lock()
        defer { lock.unlock() }
        if let entry = entries[path], entry.size == size, entry.mtimeMs == targetMs {
            sessionHits += 1
            return entry.sha256
        }
        sessionMisses += 1
        return nil
    }

    func storeHash(_ sha256: String, path: String, size: Int64, mtime: Date) {
        let targetMs = Self.milliseconds(from: mtime)
        lock.lock()
        entries[path] = Entry(size: size, mtimeMs: targetMs, sha256: sha256)
        isDirty = true
        lock.unlock()
    }

    func flushToDisk() {
        lock.lock()
        guard isDirty else {
            lock.unlock()
            return
        }
        isDirty = false
        if entries.count > Self.maxEntries {
            let trimmedKeys = Array(entries.keys.prefix(entries.count - Self.maxEntries))
            for k in trimmedKeys { entries.removeValue(forKey: k) }
        }
        let snapshot = entries
        let url = cacheURL
        lock.unlock()

        var lines: [String] = []
        lines.reserveCapacity(snapshot.count)
        for (path, entry) in snapshot {
            lines.append("\(entry.size)\t\(entry.mtimeMs)\t\(entry.sha256)\t\(Self.escapePath(path))")
        }
        let text = lines.joined(separator: "\n")
        guard let data = text.data(using: .utf8) else { return }

        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    func clearAll() {
        lock.lock()
        entries.removeAll(keepingCapacity: false)
        hasLoaded = true
        isDirty = false
        sessionHits = 0
        sessionMisses = 0
        let url = cacheURL
        lock.unlock()

        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - 编码与时间戳工具

    private static func milliseconds(from date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000.0).rounded())
    }

    private static func escapePath(_ path: String) -> String {
        path.replacingOccurrences(of: "%", with: "%25")
            .replacingOccurrences(of: "\t", with: "%09")
            .replacingOccurrences(of: "\n", with: "%0A")
            .replacingOccurrences(of: "\r", with: "%0D")
    }

    private static func unescapePath(_ escaped: String) -> String? {
        escaped.removingPercentEncoding
    }
}
