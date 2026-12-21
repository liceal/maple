import Foundation

/// 可取消的文件夹大小计算作用域：切换目录或关闭窗格时调用 `cancel()`，正在遍历的后台任务会立即中止并释放回调。
final class SizeCalculationScope {
    private let lock = NSLock()
    private var _isCancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isCancelled
    }

    func cancel() {
        lock.lock()
        _isCancelled = true
        lock.unlock()
    }

    deinit {
        cancel()
    }
}

/// 应用程序包（.app）与目录大小的常驻内存缓存与异步并发计算管理器。
/// 解决 macOS 系统对 .app 目录的 fileSize 报 nil 导致列表显示 0 KB 的系统级问题，同时支持按需点击计算并可随时取消。
final class BundleSizeCache {

    static let shared = BundleSizeCache()

    let cache = NSCache<NSURL, NSNumber>()

    private struct PendingRequest {
        weak var scope: SizeCalculationScope?
        let completion: (Int64?) -> Void
    }

    private var pendingCallbacks: [URL: [(Int64) -> Void]] = [:]
    private var scopedRequests: [URL: [PendingRequest]] = [:]
    private let lock = NSLock()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.liceal.maple.sizecalc"
        q.qualityOfService = .utility
        q.maxConcurrentOperationCount = 3
        return q
    }()

    private init() {
        cache.countLimit = 5000
    }

    /// 获取已缓存的包/文件夹大小（单位：字节）
    func size(for url: URL) -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        return cache.object(forKey: url as NSURL)?.int64Value
    }

    /// 手动存入大小
    func set(size: Int64, for url: URL) {
        lock.lock()
        cache.setObject(NSNumber(value: size), forKey: url as NSURL)
        lock.unlock()
    }

    /// 某目录当前是否正在计算中
    func isCalculating(url: URL) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if pendingCallbacks[url] != nil { return true }
        if let reqs = scopedRequests[url] {
            return reqs.contains { $0.scope != nil && $0.scope?.isCancelled == false }
        }
        return false
    }

    /// 递归计算某个目录或包的大小（字节）
    static func calculateDirectorySize(at url: URL) -> Int64 {
        calculateCancellableDirectorySize(at: url, shouldCancel: nil) ?? 0
    }

    private static let sfDatalessFlag: UInt32 = 0x40000000

    /// 判断文件/目录是否为云盘未下载到本地的占位项（dataless stub），避免扫描/计算体积时触发自动下载
    static func isCloudDataless(url: URL, resourceValues: URLResourceValues? = nil) -> Bool {
        if resourceValues?.ubiquitousItemDownloadingStatus == .notDownloaded {
            return true
        }
        // 快路径：普通本地已分配磁盘块的文件或非云盘目录下的目录无需逐项执行 lstat 系统调用
        if let vals = resourceValues, vals.isUbiquitousItem != true {
            if vals.isRegularFile == true, (vals.totalFileAllocatedSize ?? 0) > 0 {
                return false
            }
            if vals.isDirectory == true {
                let p = url.path
                if !p.contains("/CloudStorage/") && !p.contains("/Mobile Documents/") {
                    return false
                }
            }
        }
        var st = stat()
        if lstat(url.path, &st) == 0 && (st.st_flags & sfDatalessFlag) != 0 {
            return true
        }
        if resourceValues?.isUbiquitousItem == true,
           resourceValues?.isRegularFile == true,
           let logical = resourceValues?.fileSize, logical > 0,
           (resourceValues?.totalFileAllocatedSize ?? 1) == 0 {
            return true
        }
        return false
    }

    /// 递归计算某个目录或包的大小（字节），支持中途取消，并自动跳过云盘未下载占位文件。
    static func calculateCancellableDirectorySize(at url: URL, shouldCancel: (() -> Bool)? = nil) -> Int64? {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [
                .totalFileAllocatedSizeKey, .fileSizeKey, .isRegularFileKey,
                .ubiquitousItemDownloadingStatusKey, .isUbiquitousItemKey
            ],
            options: []
        ) else { return 0 }

        var total: Int64 = 0
        var checkedCount = 0
        for case let fileURL as URL in enumerator {
            checkedCount += 1
            if checkedCount & 63 == 0, shouldCancel?() == true {
                return nil
            }
            let vals = try? fileURL.resourceValues(forKeys: [
                .totalFileAllocatedSizeKey, .fileSizeKey, .isRegularFileKey,
                .ubiquitousItemDownloadingStatusKey, .isUbiquitousItemKey
            ])
            if isCloudDataless(url: fileURL, resourceValues: vals) {
                continue
            }
            if vals?.isRegularFile == true {
                if let s = vals?.totalFileAllocatedSize ?? vals?.fileSize {
                    total += Int64(s)
                }
            }
        }
        if shouldCancel?() == true { return nil }
        return total
    }

    /// 异步获取包或目录大小：命中缓存立即回调；未命中则在全局队列异步计算，并在主线程合并回调所有等待方。
    func requestSize(for url: URL, completion: @escaping (Int64) -> Void) {
        lock.lock()
        if let cached = cache.object(forKey: url as NSURL) {
            lock.unlock()
            completion(cached.int64Value)
            return
        }
        if var callbacks = pendingCallbacks[url] {
            callbacks.append(completion)
            pendingCallbacks[url] = callbacks
            lock.unlock()
            return
        }
        pendingCallbacks[url] = [completion]
        lock.unlock()

        queue.addOperation {
            let total = Self.calculateDirectorySize(at: url)
            self.lock.lock()
            let callbacks = self.pendingCallbacks.removeValue(forKey: url) ?? []
            self.cache.setObject(NSNumber(value: total), forKey: url as NSURL)
            self.lock.unlock()

            DispatchQueue.main.async {
                for cb in callbacks {
                    cb(total)
                }
            }
        }
    }

    /// 按需点击计算目录大小（带可取消作用域，切换目录或关闭窗口立即中止遍历并释放）。
    func requestCancellableSize(for url: URL, scope: SizeCalculationScope, completion: @escaping (Int64?) -> Void) {
        lock.lock()
        if let cached = cache.object(forKey: url as NSURL) {
            lock.unlock()
            completion(cached.int64Value)
            return
        }
        let req = PendingRequest(scope: scope, completion: completion)
        if var list = scopedRequests[url] {
            list.append(req)
            scopedRequests[url] = list
            lock.unlock()
            return
        }
        scopedRequests[url] = [req]
        lock.unlock()

        queue.addOperation {
            let shouldCancel: () -> Bool = { [weak self] in
                guard let self else { return true }
                self.lock.lock()
                let list = self.scopedRequests[url] ?? []
                let hasActive = list.contains { ($0.scope?.isCancelled ?? true) == false }
                self.lock.unlock()
                return !hasActive
            }

            let result = Self.calculateCancellableDirectorySize(at: url, shouldCancel: shouldCancel)

            self.lock.lock()
            let requests = self.scopedRequests.removeValue(forKey: url) ?? []
            if let total = result {
                self.cache.setObject(NSNumber(value: total), forKey: url as NSURL)
            }
            self.lock.unlock()

            DispatchQueue.main.async {
                for r in requests {
                    guard let s = r.scope, !s.isCancelled else { continue }
                    r.completion(result)
                }
            }
        }
    }
}
