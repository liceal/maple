import AppKit
import CoreServices
import Foundation

// MARK: - 应用卸载与重置引擎（严格精准匹配，杜绝误删其他软件数据）

enum AppArtifactKind: Int, CaseIterable {
    case appBundle
    case appData
    case preferences
    case caches
    case logsAndAgents

    var title: String {
        switch self {
        case .appBundle:     return "应用本体".localized
        case .appData:       return "应用数据与容器".localized
        case .preferences:   return "偏好设置".localized
        case .caches:        return "缓存与状态".localized
        case .logsAndAgents: return "日志与启动项".localized
        }
    }

    var symbolName: String {
        switch self {
        case .appBundle:     return "app.fill"
        case .appData:       return "folder.fill"
        case .preferences:   return "slider.horizontal.3"
        case .caches:        return "internaldrive"
        case .logsAndAgents: return "doc.text"
        }
    }

    var accentColor: NSColor {
        switch self {
        case .appBundle:     return .systemBlue
        case .appData:       return .systemPurple
        case .preferences:   return .systemOrange
        case .caches:        return .systemTeal
        case .logsAndAgents: return .secondaryLabelColor
        }
    }
}

struct AppArtifactItem: Identifiable {
    let id = UUID()
    let url: URL
    let name: String
    let kind: AppArtifactKind
    let size: Int64
    let isDirectory: Bool
    let requiresAdmin: Bool
    var isSelected: Bool
}

struct InstalledAppEntry: Identifiable {
    let id: String
    let url: URL
    let name: String
    let bundleID: String
    let version: String
    let appSize: Int64
    let lastUsedDate: Date?
    let daysUnused: Int?
    let isUnused90Days: Bool
    var isRunning: Bool
    let isDeletable: Bool
    var artifacts: [AppArtifactItem]?

    var associatedTotalSize: Int64 {
        guard let artifacts else { return 0 }
        return artifacts.reduce(0) { $0 + ($1.kind == .appBundle ? 0 : max(0, $1.size)) }
    }

    var totalSize: Int64 {
        appSize + associatedTotalSize
    }
}

final class AppUninstallerEngine {
    static let shared = AppUninstallerEngine()

    private let workQueue = DispatchQueue(label: "com.maple.cleaner.uninstaller", qos: .userInitiated)
    private let sizeQueue = DispatchQueue(label: "com.maple.cleaner.uninstaller.size", qos: .userInitiated, attributes: .concurrent)
    private static let unusedThresholdDays = 90

    /// 过于通用的英文/单词名，绝不用来匹配 `Application Support` / `Caches` / `Logs` 防止误伤其他软件
    private static let genericAppNames: Set<String> = [
        "app", "code", "data", "mail", "music", "notes", "photos", "files", "tools",
        "helper", "update", "updater", "client", "server", "desktop", "studio", "player",
        "browser", "viewer", "editor", "reader", "manager", "launcher", "assistant",
        "service", "system", "home", "finder", "preview", "terminal", "calendar", "chat"
    ]

    /// 知名应用与其 `~/Library/Application Support` 目录下非 Bundle ID 子目录名的显式映射
    private static let knownSupportFoldersByBundleID: [String: [String]] = [
        "com.microsoft.VSCode": ["Code"],
        "com.todesktop.230313mzl4w4u92": ["Cursor"],
        "com.electron.lark": ["LarkShell"],
        "com.alibaba.DingTalkMac": ["DingTalkMac"],
        "com.tinyspeck.slackmacgap": ["Slack"],
        "com.hnc.Discord": ["discord"],
        "notion.id": ["Notion"],
        "com.figma.Desktop": ["Figma"],
        "com.google.Chrome": ["Google/Chrome"],
        "com.microsoft.edgemac": ["Microsoft Edge"],
        "com.brave.Browser": ["BraveSoftware/Brave-Browser"],
        "company.thebrowser.Browser": ["Arc"],
        "com.spotify.client": ["Spotify"],
        "com.valvesoftware.steam": ["Steam"]
    ]

    private init() {}

    // MARK: - 扫描本机已安装的第三方独立应用

    func scanInstalledApps(token: CleanerCancellationToken,
                           onProgress: ((_ fraction: Double, _ completed: Int, _ total: Int, _ currentAppName: String) -> Void)? = nil,
                           onComplete: @escaping ([InstalledAppEntry]) -> Void) {
        workQueue.async {
            let fm = FileManager()
            let home = fm.homeDirectoryForCurrentUser
            let selfAppPath = Bundle.main.bundleURL.standardizedFileURL.path
            let runningBundleIDs = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier })
            let runningPaths = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.standardizedFileURL.path })
            let now = Date()

            let searchDirs: [URL] = [
                URL(fileURLWithPath: "/Applications"),
                home.appendingPathComponent("Applications")
            ]

            var seenPaths = Set<String>()
            struct RawAppMeta {
                let url: URL
                let stdPath: String
                let name: String
                let bundleID: String
                let version: String
                let lastUsedDate: Date?
                let daysUnused: Int?
                let isUnused90Days: Bool
                let isRunning: Bool
                let isDeletable: Bool
            }
            var metas: [RawAppMeta] = []

            for dir in searchDirs {
                if token.isCancelled { return }
                guard let children = try? fm.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .creationDateKey, .addedToDirectoryDateKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }

                for appURL in children {
                    if token.isCancelled { return }
                    guard appURL.pathExtension.lowercased() == "app" else { continue }
                    let stdURL = appURL.standardizedFileURL
                    let stdPath = stdURL.path
                    guard seenPaths.insert(stdPath).inserted else { continue }
                    if stdPath.hasPrefix("/System/") || stdPath == selfAppPath { continue }

                    let bundle = Bundle(url: stdURL)
                    let bid = bundle?.bundleIdentifier ?? ""
                    if bid.hasPrefix("com.apple.") { continue }

                    let rawDisplay = fm.displayName(atPath: stdPath)
                    let cleanName = rawDisplay.hasSuffix(".app") ? String(rawDisplay.dropLast(4)) : rawDisplay
                    let version = (bundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
                        ?? (bundle?.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
                        ?? ""

                    var lastOpened: Date?
                    if let mdItem = MDItemCreateWithURL(kCFAllocatorDefault, stdURL as CFURL),
                       let used = MDItemCopyAttribute(mdItem, kMDItemLastUsedDate) as? Date {
                        lastOpened = used
                    }
                    let vals = try? stdURL.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey, .addedToDirectoryDateKey])
                    let refDate = lastOpened ?? [vals?.addedToDirectoryDate, vals?.contentModificationDate, vals?.creationDate].compactMap { $0 }.max()
                    let daysUnused: Int? = refDate.map { max(0, Int(now.timeIntervalSince($0) / 86400)) }
                    let isUnused90 = (daysUnused ?? 0) >= Self.unusedThresholdDays

                    let isRunning = runningPaths.contains(stdPath) || (!bid.isEmpty && runningBundleIDs.contains(bid))
                    let isDeletable = fm.isDeletableFile(atPath: stdPath) && CleanerSafetyGuard.isSafeToDelete(stdURL)

                    metas.append(RawAppMeta(
                        url: stdURL,
                        stdPath: stdPath,
                        name: cleanName,
                        bundleID: bid,
                        version: version,
                        lastUsedDate: lastOpened,
                        daysUnused: daysUnused,
                        isUnused90Days: isUnused90,
                        isRunning: isRunning,
                        isDeletable: isDeletable
                    ))
                }
            }

            // 并发计算应用包体积并复用 BundleSizeCache（最多 4 个并发工作线程）
            let totalApps = metas.count
            if let onProgress {
                DispatchQueue.main.async {
                    guard !token.isCancelled else { return }
                    onProgress(0.05, 0, totalApps, "")
                }
            }

            let sem = DispatchSemaphore(value: 4)
            let group = DispatchGroup()
            let lock = NSLock()
            var entries: [InstalledAppEntry] = []
            entries.reserveCapacity(totalApps)
            var completedCount = 0
            var lastEmitTime: CFAbsoluteTime = 0

            for meta in metas {
                if token.isCancelled { break }
                sem.wait()
                if token.isCancelled {
                    sem.signal()
                    break
                }
                group.enter()
                self.sizeQueue.async {
                    defer {
                        sem.signal()
                        group.leave()
                    }
                    guard !token.isCancelled else { return }
                    let appSize: Int64
                    if let cached = BundleSizeCache.shared.size(for: meta.url) {
                        appSize = cached
                    } else {
                        let computed = BundleSizeCache.calculateCancellableDirectorySize(at: meta.url) { token.isCancelled } ?? 0
                        if !token.isCancelled {
                            BundleSizeCache.shared.set(size: computed, for: meta.url)
                        }
                        appSize = computed
                    }
                    let entry = InstalledAppEntry(
                        id: meta.stdPath,
                        url: meta.url,
                        name: meta.name,
                        bundleID: meta.bundleID,
                        version: meta.version,
                        appSize: appSize,
                        lastUsedDate: meta.lastUsedDate,
                        daysUnused: meta.daysUnused,
                        isUnused90Days: meta.isUnused90Days,
                        isRunning: meta.isRunning,
                        isDeletable: meta.isDeletable,
                        artifacts: nil
                    )
                    let now = CFAbsoluteTimeGetCurrent()
                    var emitPayload: (Double, Int, Int, String)?
                    lock.lock()
                    entries.append(entry)
                    completedCount += 1
                    if completedCount == totalApps || (now - lastEmitTime) >= 0.06 {
                        lastEmitTime = now
                        let frac = max(0.05, Double(completedCount) / Double(max(1, totalApps)))
                        emitPayload = (frac, completedCount, totalApps, meta.name)
                    }
                    lock.unlock()

                    if let payload = emitPayload, let onProgress {
                        DispatchQueue.main.async {
                            guard !token.isCancelled else { return }
                            onProgress(payload.0, payload.1, payload.2, payload.3)
                        }
                    }
                }
            }
            group.wait()
            if token.isCancelled { return }

            entries.sort { $0.appSize > $1.appSize }
            DispatchQueue.main.async {
                guard !token.isCancelled else { return }
                onComplete(entries)
            }
        }
    }

    // MARK: - 精确扫描指定应用的关联残留文件

    func scanArtifacts(for app: InstalledAppEntry,
                       token: CleanerCancellationToken,
                       onProgress: ((_ fraction: Double, _ stage: String) -> Void)? = nil,
                       onComplete: @escaping ([AppArtifactItem]) -> Void) {
        workQueue.async {
            func emit(_ frac: Double, _ stage: String) {
                guard let onProgress else { return }
                DispatchQueue.main.async {
                    guard !token.isCancelled else { return }
                    onProgress(frac, stage)
                }
            }

            let fm = FileManager()
            let home = fm.homeDirectoryForCurrentUser
            let lib = home.appendingPathComponent("Library")
            var items: [AppArtifactItem] = []
            var seenPaths = Set<String>()

            func appendIfValid(url: URL, kind: AppArtifactKind, forceAdmin: Bool = false) {
                if token.isCancelled { return }
                let std = url.standardizedFileURL
                let path = std.path
                guard seenPaths.insert(path).inserted else { return }
                guard fm.fileExists(atPath: path) else { return }

                let deletable = !forceAdmin && fm.isDeletableFile(atPath: path) && CleanerSafetyGuard.isSafeToDelete(std)
                let vals = try? std.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                let isDir = vals?.isDirectory ?? false
                let size: Int64 = isDir
                    ? (BundleSizeCache.calculateCancellableDirectorySize(at: std) { token.isCancelled } ?? 0)
                    : Int64(vals?.fileSize ?? 0)
                if token.isCancelled { return }

                items.append(AppArtifactItem(
                    url: std,
                    name: std.lastPathComponent,
                    kind: kind,
                    size: size,
                    isDirectory: isDir,
                    requiresAdmin: !deletable,
                    isSelected: deletable
                ))
            }

            // 1. 应用本体
            let appDeletable = app.isDeletable && CleanerSafetyGuard.isSafeToDelete(app.url)
            items.append(AppArtifactItem(
                url: app.url,
                name: app.url.lastPathComponent,
                kind: .appBundle,
                size: app.appSize,
                isDirectory: true,
                requiresAdmin: !appDeletable,
                isSelected: appDeletable
            ))
            seenPaths.insert(app.url.standardizedFileURL.path)

            let bid = app.bundleID
            let bundleName = app.url.deletingPathExtension().lastPathComponent
            let candidateNames = Self.safeExactAppNames(displayName: app.name, bundleName: bundleName)

            if !bid.isEmpty {
                let bidLower = bid.lowercased()

                // 2. Preferences & ByHost（严格精确匹配 <bundleID>.plist / <bundleID>.*.plist）
                emit(0.15, AppArtifactKind.preferences.title)
                let prefsDir = lib.appendingPathComponent("Preferences")
                self.scanMatchingChildren(in: prefsDir, fm: fm, token: token) { fileName in
                    let lower = fileName.lowercased()
                    return lower == "\(bidLower).plist" || lower.hasPrefix("\(bidLower).") && lower.hasSuffix(".plist")
                } onMatch: { url in
                    appendIfValid(url: url, kind: .preferences)
                }
                let byHostDir = prefsDir.appendingPathComponent("ByHost")
                self.scanMatchingChildren(in: byHostDir, fm: fm, token: token) { fileName in
                    let lower = fileName.lowercased()
                    return lower.hasPrefix("\(bidLower).") && lower.hasSuffix(".plist")
                } onMatch: { url in
                    appendIfValid(url: url, kind: .preferences)
                }

                // 3. Application Support（精确 Bundle ID、显式映射、非通用应用名）
                emit(0.40, AppArtifactKind.appData.title)
                let appSupportDir = lib.appendingPathComponent("Application Support")
                appendIfValid(url: appSupportDir.appendingPathComponent(bid), kind: .appData)
                if let knownRels = Self.knownSupportFoldersByBundleID[bid] {
                    for rel in knownRels {
                        appendIfValid(url: appSupportDir.appendingPathComponent(rel), kind: .appData)
                    }
                }
                for name in candidateNames {
                    appendIfValid(url: appSupportDir.appendingPathComponent(name), kind: .appData)
                }

                // 4. Containers（精确 Bundle ID）
                appendIfValid(url: lib.appendingPathComponent("Containers").appendingPathComponent(bid), kind: .appData)

                // 5. Group Containers（严格匹配 bundleID / group.<bundleID> / <teamID>.<bundleID>，绝不做厂商前缀匹配）
                let groupDir = lib.appendingPathComponent("Group Containers")
                self.scanMatchingChildren(in: groupDir, fm: fm, token: token) { entryName in
                    let lower = entryName.lowercased()
                    if lower == bidLower || lower == "group.\(bidLower)" { return true }
                    if let dotIdx = lower.firstIndex(of: ".") {
                        let suffix = lower[lower.index(after: dotIdx)...]
                        return suffix == bidLower || suffix == "group.\(bidLower)"
                    }
                    return false
                } onMatch: { url in
                    appendIfValid(url: url, kind: .appData)
                }

                // 6. Caches / Saved Application State / HTTPStorages / WebKit
                emit(0.65, AppArtifactKind.caches.title)
                let cachesDir = lib.appendingPathComponent("Caches")
                appendIfValid(url: cachesDir.appendingPathComponent(bid), kind: .caches)
                for name in candidateNames {
                    appendIfValid(url: cachesDir.appendingPathComponent(name), kind: .caches)
                }
                appendIfValid(url: lib.appendingPathComponent("Saved Application State").appendingPathComponent("\(bid).savedState"), kind: .caches)
                appendIfValid(url: lib.appendingPathComponent("HTTPStorages").appendingPathComponent(bid), kind: .caches)
                appendIfValid(url: lib.appendingPathComponent("HTTPStorages").appendingPathComponent("\(bid).binarycookies"), kind: .caches)
                appendIfValid(url: lib.appendingPathComponent("WebKit").appendingPathComponent(bid), kind: .caches)

                // 7. Logs & LaunchAgents
                emit(0.85, AppArtifactKind.logsAndAgents.title)
                let logsDir = lib.appendingPathComponent("Logs")
                appendIfValid(url: logsDir.appendingPathComponent(bid), kind: .logsAndAgents)
                for name in candidateNames {
                    appendIfValid(url: logsDir.appendingPathComponent(name), kind: .logsAndAgents)
                }
                let launchAgentsDir = lib.appendingPathComponent("LaunchAgents")
                self.scanMatchingChildren(in: launchAgentsDir, fm: fm, token: token) { fileName in
                    let lower = fileName.lowercased()
                    return lower == "\(bidLower).plist" || (lower.hasPrefix("\(bidLower).") && lower.hasSuffix(".plist"))
                } onMatch: { url in
                    appendIfValid(url: url, kind: .logsAndAgents)
                }

                // 8. 仅作只读提示的系统级关联项（不静默跳过，也不强行提权）
                let sysSupport = URL(fileURLWithPath: "/Library/Application Support").appendingPathComponent(bid)
                if fm.fileExists(atPath: sysSupport.path) {
                    appendIfValid(url: sysSupport, kind: .appData, forceAdmin: !fm.isDeletableFile(atPath: sysSupport.path))
                }
                let sysDaemons = URL(fileURLWithPath: "/Library/LaunchDaemons")
                self.scanMatchingChildren(in: sysDaemons, fm: fm, token: token) { fileName in
                    let lower = fileName.lowercased()
                    return lower == "\(bidLower).plist" || (lower.hasPrefix("\(bidLower).") && lower.hasSuffix(".plist"))
                } onMatch: { url in
                    appendIfValid(url: url, kind: .logsAndAgents, forceAdmin: !fm.isDeletableFile(atPath: url.path))
                }
            }

            items.sort { lhs, rhs in
                if lhs.kind != rhs.kind { return lhs.kind.rawValue < rhs.kind.rawValue }
                return lhs.size > rhs.size
            }

            emit(1.0, "")
            DispatchQueue.main.async {
                guard !token.isCancelled else { return }
                onComplete(items)
            }
        }
    }

    // MARK: - 卸载 / 重置执行

    func executeUninstall(app: InstalledAppEntry,
                          items: [AppArtifactItem],
                          mode: CleanerDeleteMode,
                          quitIfRunning: Bool,
                          onProgress: @escaping (Double, String) -> Void,
                          onComplete: @escaping (CleanerExecutionSummary) -> Void) {
        workQueue.async {
            if quitIfRunning {
                self.terminateRunningInstances(of: app)
            }

            let fm = FileManager()
            let eligible = items.filter { !$0.requiresAdmin }
            var uniqueByPath: [String: AppArtifactItem] = [:]
            for item in eligible {
                uniqueByPath[item.url.standardizedFileURL.path] = item
            }
            let sortedPaths = uniqueByPath.keys.sorted { $0.count < $1.count }
            var dirPrefixes: [String] = []
            var targets: [AppArtifactItem] = []
            for path in sortedPaths {
                guard let item = uniqueByPath[path] else { continue }
                if dirPrefixes.contains(where: { path.hasPrefix($0) }) { continue }
                targets.append(item)
                if item.isDirectory {
                    dirPrefixes.append(path.hasSuffix("/") ? path : path + "/")
                }
            }

            let uid = getuid()
            let launchAgentsPrefix = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents").standardizedFileURL.path + "/"
            let total = max(1, targets.count)
            var deleted = 0
            var failed = 0
            var freed: Int64 = 0
            var failedSamples: [String] = []

            for (idx, item) in targets.enumerated() {
                let frac = Double(idx) / Double(total)
                DispatchQueue.main.async { onProgress(frac, item.name) }

                guard CleanerSafetyGuard.isSafeToDelete(item.url) else {
                    failed += 1
                    if failedSamples.count < 5 { failedSamples.append(item.name) }
                    continue
                }
                let stdPath = item.url.standardizedFileURL.path
                guard fm.fileExists(atPath: stdPath) else { continue }

                // 删除用户 LaunchAgents 前尽力 bootout，避免重启前继续残留调度
                if stdPath.hasPrefix(launchAgentsPrefix) && stdPath.hasSuffix(".plist") {
                    self.bootoutLaunchAgent(at: stdPath, uid: uid)
                }

                do {
                    if mode == .permanent {
                        try fm.removeItem(at: item.url)
                    } else {
                        try fm.trashItem(at: item.url, resultingItemURL: nil)
                    }
                    deleted += 1
                    freed += max(0, item.size)
                } catch {
                    failed += 1
                    if failedSamples.count < 5 {
                        failedSamples.append("\(item.name) (\(error.localizedDescription))")
                    }
                }
            }

            BundleSizeCache.shared.cache.removeAllObjects()
            let summary = CleanerExecutionSummary(
                deletedCount: deleted,
                failedCount: failed,
                freedBytes: freed,
                mode: mode,
                failedSamples: failedSamples
            )
            DispatchQueue.main.async {
                onProgress(1.0, "")
                NotificationCenter.default.post(name: .filesDidChangeOnDisk, object: nil)
                onComplete(summary)
            }
        }
    }

    /// 仅重置应用：严格保留应用本体（`.appBundle`），仅将关联配置/缓存/数据安全移入废纸篓
    func executeReset(app: InstalledAppEntry,
                      artifacts: [AppArtifactItem],
                      quitIfRunning: Bool,
                      onProgress: @escaping (Double, String) -> Void,
                      onComplete: @escaping (CleanerExecutionSummary) -> Void) {
        let resetTargets = artifacts.filter { $0.kind != .appBundle && !$0.requiresAdmin }
        executeUninstall(
            app: app,
            items: resetTargets,
            mode: .trash,
            quitIfRunning: quitIfRunning,
            onProgress: onProgress,
            onComplete: onComplete
        )
    }

    // MARK: - 内部辅助

    private static func safeExactAppNames(displayName: String, bundleName: String) -> [String] {
        var result: [String] = []
        for raw in [displayName, bundleName] {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 4,
                  !trimmed.contains("/"),
                  !trimmed.contains(".."),
                  !genericAppNames.contains(trimmed.lowercased()) else { continue }
            if !result.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                result.append(trimmed)
            }
        }
        return result
    }

    private func scanMatchingChildren(in directory: URL,
                                      fm: FileManager,
                                      token: CleanerCancellationToken,
                                      predicate: (String) -> Bool,
                                      onMatch: (URL) -> Void) {
        guard let children = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: []) else {
            return
        }
        for child in children {
            if token.isCancelled { return }
            if predicate(child.lastPathComponent) {
                onMatch(child)
            }
        }
    }

    private func terminateRunningInstances(of app: InstalledAppEntry) {
        let targetPath = app.url.standardizedFileURL.path
        let targetID = app.bundleID
        DispatchQueue.main.sync {
            for proc in NSWorkspace.shared.runningApplications {
                let matchesPath = proc.bundleURL?.standardizedFileURL.path == targetPath
                let matchesID = !targetID.isEmpty && proc.bundleIdentifier == targetID
                if matchesPath || matchesID {
                    proc.terminate()
                }
            }
        }
        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline {
            let stillRunning = NSWorkspace.shared.runningApplications.contains { proc in
                proc.bundleURL?.standardizedFileURL.path == targetPath || (!targetID.isEmpty && proc.bundleIdentifier == targetID)
            }
            if !stillRunning { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    private func bootoutLaunchAgent(at path: String, uid: uid_t) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = ["bootout", "gui/\(uid)", path]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try? proc.run()
        proc.waitUntilExit()
    }
}
