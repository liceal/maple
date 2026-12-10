import Foundation

/// 云存储与 iCloud 侧栏项发现服务（1:1 对标 macOS 访达侧栏的 iCloud 与 CloudStorage 云盘规则）。
enum CloudStorageDiscovery {

    struct CloudProviderEntry: Equatable {
        let name: String
        let url: URL
        let symbol: String
    }

    static var cloudStorageRootURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/CloudStorage")
    }

    /// iCloud 云盘根目录（若本机已启用 iCloud 云盘则返回路径）。
    static func iCloudDriveURL() -> URL? {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        return url
    }

    /// 检测「文稿」是否已开启 iCloud 桌面与文稿同步；若开启返回用户文稿目录。
    static func iCloudDocumentsURL() -> URL? {
        guard let cloud = iCloudDriveURL() else { return nil }
        let cloudDocs = cloud.appendingPathComponent("Documents")
        guard FileManager.default.fileExists(atPath: cloudDocs.path) else { return nil }
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? cloudDocs.resolvingSymlinksInPath()
    }

    /// 检测「桌面」是否已开启 iCloud 桌面与文稿同步；若开启返回用户桌面目录。
    static func iCloudDesktopURL() -> URL? {
        guard let cloud = iCloudDriveURL() else { return nil }
        let cloudDesktop = cloud.appendingPathComponent("Desktop")
        guard FileManager.default.fileExists(atPath: cloudDesktop.path) else { return nil }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? cloudDesktop.resolvingSymlinksInPath()
    }

    /// 扫描 `~/Library/CloudStorage/` 下已挂载的第三方 FileProvider 云盘（OneDrive、Google Drive、Dropbox 等）。
    static func cloudStorageProviders() -> [CloudProviderEntry] {
        let root = cloudStorageRootURL
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isHiddenKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let dirs = urls.filter { url in
            let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isHiddenKey])
            return (vals?.isDirectory ?? false) && !(vals?.isHidden ?? false)
        }
        guard !dirs.isEmpty else { return [] }

        // 解析品牌与账号后缀（如 OneDrive-个人 -> ("OneDrive", "个人")）
        struct Parsed {
            let url: URL
            let brand: String
            let account: String?
        }

        let parsed: [Parsed] = dirs.map { url in
            let raw = url.lastPathComponent
            if let dash = raw.firstIndex(of: "-") {
                let rawBrand = String(raw[..<dash])
                let account = String(raw[raw.index(after: dash)...]).trimmingCharacters(in: .whitespaces)
                return Parsed(url: url,
                              brand: prettifyBrand(rawBrand),
                              account: account.isEmpty ? nil : account)
            }
            return Parsed(url: url, brand: prettifyBrand(raw), account: nil)
        }

        // 与访达一致：同一品牌只有一个账号时简写为品牌名（如 OneDrive）；多个账号时附加账号名区分
        var brandCounts: [String: Int] = [:]
        for item in parsed {
            brandCounts[item.brand, default: 0] += 1
        }

        return parsed
            .map { item in
                let displayName: String
                if (brandCounts[item.brand] ?? 1) > 1, let account = item.account {
                    displayName = "\(item.brand) - \(account)"
                } else {
                    displayName = item.brand
                }
                return CloudProviderEntry(name: displayName, url: item.url, symbol: "cloud")
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func prettifyBrand(_ raw: String) -> String {
        switch raw.lowercased() {
        case "onedrive": return "OneDrive"
        case "googledrive": return "Google Drive"
        case "dropbox": return "Dropbox"
        case "box": return "Box"
        default: return raw
        }
    }
}

/// iCloud「共享」虚拟视图查询器：通过系统 Spotlight 元数据实时发现所有共享协作文件/文件夹。
final class SharedFilesSearch {

    private var query: NSMetadataQuery?
    private var observerTokens: [NSObjectProtocol] = []
    private var onUpdate: (([FileItem]) -> Void)?

    func start(onUpdate: @escaping ([FileItem]) -> Void) {
        stop()
        self.onUpdate = onUpdate

        let q = NSMetadataQuery()
        q.predicate = NSPredicate(format: "kMDItemIsShared == 1")
        q.searchScopes = [
            NSMetadataQueryUbiquitousDocumentsScope,
            NSMetadataQueryUbiquitousDataScope,
            NSMetadataQueryUserHomeScope
        ]
        q.sortDescriptors = [NSSortDescriptor(key: NSMetadataItemFSContentChangeDateKey, ascending: false)]

        let center = NotificationCenter.default
        let finishToken = center.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: q, queue: .main) { [weak self] _ in
            self?.emitResults()
        }
        let updateToken = center.addObserver(forName: .NSMetadataQueryDidUpdate, object: q, queue: .main) { [weak self] _ in
            self?.emitResults()
        }
        observerTokens = [finishToken, updateToken]
        query = q
        q.start()
    }

    func stop() {
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
        observerTokens.removeAll()
        query?.stop()
        query = nil
        onUpdate = nil
    }

    deinit {
        stop()
    }

    private func emitResults() {
        guard let q = query else { return }
        q.disableUpdates()
        defer { q.enableUpdates() }

        var seen = Set<String>()
        var items: [FileItem] = []

        for idx in 0..<q.resultCount {
            guard let mdItem = q.result(at: idx) as? NSMetadataItem,
                  let path = mdItem.value(forAttribute: NSMetadataItemPathKey) as? String else { continue }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            if seen.insert(url.path).inserted, let fileItem = FileItem(url: url) {
                items.append(fileItem)
            }
        }

        // 补充检查 iCloud 云盘根目录中带 ubiquitousItemIsSharedKey 标记的条目（兼容 Spotlight 未索引场景）
        if let cloud = CloudStorageDiscovery.iCloudDriveURL(),
           let urls = try? FileManager.default.contentsOfDirectory(
            at: cloud,
            includingPropertiesForKeys: [.ubiquitousItemIsSharedKey],
            options: [.skipsHiddenFiles]
           ) {
            for url in urls {
                let vals = try? url.resourceValues(forKeys: [.ubiquitousItemIsSharedKey])
                if vals?.ubiquitousItemIsShared == true {
                    let std = url.standardizedFileURL
                    if seen.insert(std.path).inserted, let fileItem = FileItem(url: std) {
                        items.append(fileItem)
                    }
                }
            }
        }

        onUpdate?(items)
    }
}

/// 侧栏「最近使用」虚拟视图查询器：通过系统 Spotlight 元数据列出近期打开/使用过的文件。
final class RecentFilesSearch {

    private var query: NSMetadataQuery?
    private var observerTokens: [NSObjectProtocol] = []
    private var onUpdate: (([FileItem]) -> Void)?

    func start(onUpdate: @escaping ([FileItem]) -> Void) {
        stop()
        self.onUpdate = onUpdate

        let q = NSMetadataQuery()
        let since = Date(timeIntervalSinceNow: -30 * 24 * 3600) as NSDate
        q.predicate = NSPredicate(
            format: "(kMDItemLastUsedDate >= %@) AND (kMDItemContentType != 'public.folder')",
            since
        )
        q.searchScopes = [NSMetadataQueryUserHomeScope]
        q.sortDescriptors = [NSSortDescriptor(key: "kMDItemLastUsedDate", ascending: false)]

        let center = NotificationCenter.default
        let finishToken = center.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: q, queue: .main) { [weak self] _ in
            self?.emitResults()
        }
        let updateToken = center.addObserver(forName: .NSMetadataQueryDidUpdate, object: q, queue: .main) { [weak self] _ in
            self?.emitResults()
        }
        observerTokens = [finishToken, updateToken]
        query = q
        q.start()
    }

    func stop() {
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
        observerTokens.removeAll()
        query?.stop()
        query = nil
        onUpdate = nil
    }

    deinit {
        stop()
    }

    private func emitResults() {
        guard let q = query else { return }
        q.disableUpdates()
        defer { q.enableUpdates() }

        let homeLibrary = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library").path
        var seen = Set<String>()
        var items: [FileItem] = []
        let limit = 200

        for idx in 0..<q.resultCount {
            if items.count >= limit { break }
            guard let mdItem = q.result(at: idx) as? NSMetadataItem,
                  let path = mdItem.value(forAttribute: NSMetadataItemPathKey) as? String else { continue }
            if path.hasPrefix(homeLibrary) { continue }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            if url.lastPathComponent.hasPrefix(".") { continue }
            if seen.insert(url.path).inserted, let fileItem = FileItem(url: url) {
                items.append(fileItem)
            }
        }

        onUpdate?(items)
    }
}
