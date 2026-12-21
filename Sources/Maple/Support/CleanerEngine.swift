import AppKit
import CoreServices
import CryptoKit
import Foundation

// MARK: - 扫描范围与 7 大树级清理维度（热缓存保留加速 · 聚焦真正无用与久未使用项）

enum CleanerScanScope: Equatable {
    case currentFolder(URL)
    case home
    /// 全盘（此 Mac 本机内置磁盘：主目录 + /Library/Caches + /Library/Logs + /Users/Shared，跳过只读 /System 与外接盘）
    case fullDisk

    var primaryFolderURL: URL {
        switch self {
        case .currentFolder(let url):
            return url.standardizedFileURL
        case .home, .fullDisk:
            return FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        }
    }

    var displayDescription: String {
        switch self {
        case .currentFolder(let url):
            return (url.path as NSString).abbreviatingWithTildeInPath
        case .home:
            let home = FileManager.default.homeDirectoryForCurrentUser.lastPathComponent
            return String(format: "主目录 (%@)".localized, home)
        case .fullDisk:
            return "全盘 (此 Mac)".localized
        }
    }
}

enum CleanerCategory: String, CaseIterable, Identifiable {
    case safeCoreJunk
    case unusedApps
    case appData
    case packagesAndBackups
    case devJunk
    case largeAndDuplicates
    case trash

    var id: String { rawValue }

    var title: String {
        switch self {
        case .safeCoreJunk:       return "系统残留与过期缓存".localized
        case .unusedApps:         return "久未使用的软件".localized
        case .appData:            return "应用缓存与附件".localized
        case .packagesAndBackups: return "安装包、备份与下载".localized
        case .devJunk:            return "开发者与包管理".localized
        case .largeAndDuplicates: return "陈年大文件与查重".localized
        case .trash:              return "废纸篓".localized
        }
    }

    var subtitle: String {
        switch self {
        case .safeCoreJunk:       return "已卸载残留、崩溃报告、超 30 天未动过期缓存与目录残留（近期活跃热缓存已自动保护不默认勾选）".localized
        case .unusedApps:         return "超过 90 天未打开的第三方独立软件（排除系统应用与正在运行的软件，按需手动勾选）".localized
        case .appData:            return "展开按单个应用查看：近期活跃缓存默认保留加速，仅超 30 天冷缓存默认勾选；微信/QQ 附件仅供人工核对".localized
        case .packagesAndBackups: return "未完成下载碎片、旧安装包镜像、超 30 天过期压缩包与 iPhone/iPad 本地备份".localized
        case .devJunk:            return "按开发生态归类并标注闲置天数（近期刚编译的建议保留，久未动的可按需清理）".localized
        case .largeAndDuplicates: return "超半年未动的陈年大文件、≥ 50 MB 大文件雷达与 SHA-256 精确重复文件（默认不勾选）".localized
        case .trash:              return "废纸篓中等待清理的项目（永久清空，默认不勾选）".localized
        }
    }

    var symbolName: String {
        switch self {
        case .safeCoreJunk:       return "sparkles"
        case .unusedApps:         return "app.badge"
        case .appData:            return "square.grid.2x2"
        case .packagesAndBackups: return "archivebox"
        case .devJunk:            return "hammer"
        case .largeAndDuplicates: return "doc.on.doc"
        case .trash:              return "trash"
        }
    }

    var accentColor: NSColor {
        switch self {
        case .safeCoreJunk:       return .systemTeal
        case .unusedApps:         return .systemIndigo
        case .appData:            return .systemBlue
        case .packagesAndBackups: return .systemOrange
        case .devJunk:            return .systemPurple
        case .largeAndDuplicates: return .systemPink
        case .trash:              return .systemRed
        }
    }

    /// 扫描完成后默认在左侧展开的顶层分类
    var expandByDefault: Bool {
        self == .safeCoreJunk || self == .appData
    }
}

enum CleanerDeleteMode {
    case trash
    case permanent
}

enum DuplicateKeepStrategy: Int, CaseIterable {
    case newest
    case oldest
    case shallowestPath

    var title: String {
        switch self {
        case .newest:         return "保留最新修改的 1 份".localized
        case .oldest:         return "保留最旧修改的 1 份".localized
        case .shallowestPath: return "保留路径最浅的 1 份".localized
        }
    }

    static func preferredKeepIndex(in items: [CleanerItem], strategy: DuplicateKeepStrategy) -> Int {
        guard !items.isEmpty else { return 0 }
        var bestIdx = 0
        for idx in 1..<items.count {
            let candidate = items[idx]
            let current = items[bestIdx]
            let better: Bool
            switch strategy {
            case .newest:
                if candidate.modified != current.modified {
                    better = candidate.modified > current.modified
                } else {
                    better = candidate.url.path.count < current.url.path.count
                }
            case .oldest:
                if candidate.modified != current.modified {
                    better = candidate.modified < current.modified
                } else {
                    better = candidate.url.path.count < current.url.path.count
                }
            case .shallowestPath:
                let cDepth = candidate.url.pathComponents.count
                let bDepth = current.url.pathComponents.count
                if cDepth != bDepth {
                    better = cDepth < bDepth
                } else {
                    better = candidate.modified > current.modified
                }
            }
            if better { bestIdx = idx }
        }
        return bestIdx
    }
}

struct CleanerItem: Identifiable, Hashable {
    let id = UUID()
    let url: URL
    let name: String
    let explanation: String
    let size: Int64
    let modified: Date
    let category: CleanerCategory
    let isDirectory: Bool
    let safetyLevel: CleanerSafetyLevel
    let detailTag: String
    let appBundlePath: String?
    let isOrphanedApp: Bool
    /// 是否为近期活跃热缓存（30 天内有读写：保留有助于保持软件流畅，默认不勾选）
    let isActiveHotCache: Bool

    let treeGroupID: String?
    let treeGroupTitle: String?
    let treeGroupSymbol: String?
    let treeGroupSortOrder: Int

    let subGroupTitle: String?

    let duplicateGroupID: Int?
    var isKeepRecommended: Bool
    let duplicatePeers: [String]
    var isSelected: Bool

    static func == (lhs: CleanerItem, rhs: CleanerItem) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

enum CleanerSubGroupID {
    static let sysOrphans = "sys_orphans"
    static let sysCrashes = "sys_crashes"
    static let sysColdCaches = "sys_cold_caches"
    static let sysFolderJunk = "sys_folder_junk"
    static let sysOldLogs = "sys_old_logs"
    static let sysHotCaches = "sys_hot_caches"

    static let devApple = "dev_apple"
    static let devHomebrew = "dev_homebrew"
    static let devJS = "dev_js"
    static let devPython = "dev_python"
    static let devLangs = "dev_langs"
    static let devProjects = "dev_projects"

    static let pkgIncomplete = "pkg_incomplete"
    static let pkgInstallers = "pkg_installers"
    static let pkgArchives = "pkg_archives"
    static let pkgBackups = "pkg_backups"

    static let ldStale = "ld_stale"
    static let ldLarge = "ld_large"
    static let ldDuplicates = "ld_duplicates"
}

struct CleanerSubGroup {
    let id: String
    let title: String
    let symbolName: String
    let bundlePath: String?
    let isOrphanedGroup: Bool
    let sortOrder: Int
    let itemIndices: [Int]
    let totalSize: Int64
    let selectedCount: Int

    var isDuplicateGroup: Bool { id == CleanerSubGroupID.ldDuplicates }
}

struct CleanerCategoryResult {
    let category: CleanerCategory
    var items: [CleanerItem]
    var permissionHint: String?

    var totalSize: Int64 {
        if category == .largeAndDuplicates {
            var unique: [String: Int64] = [:]
            for item in items {
                let k = item.url.standardizedFileURL.path
                unique[k] = max(unique[k] ?? 0, max(0, item.size))
            }
            return unique.values.reduce(0, +)
        }
        return items.reduce(0) { $0 + max(0, $1.size) }
    }

    var selectedSize: Int64 { items.reduce(0) { $0 + ($1.isSelected ? max(0, $1.size) : 0) } }
    var selectedCount: Int { items.reduce(0) { $0 + ($1.isSelected ? 1 : 0) } }

    func subGroups() -> [CleanerSubGroup] {
        guard category != .trash && category != .unusedApps else { return [] }
        var grouped: [String: (title: String, symbol: String, bundle: String?, orphaned: Bool, order: Int, indices: [Int], size: Int64, selected: Int)] = [:]
        for (idx, item) in items.enumerated() {
            guard let gid = item.treeGroupID else { continue }
            let title = item.treeGroupTitle ?? item.name
            let symbol = item.treeGroupSymbol ?? category.symbolName
            var cur = grouped[gid] ?? (title, symbol, item.appBundlePath, item.isOrphanedApp, item.treeGroupSortOrder, [], 0, 0)
            if cur.bundle == nil, let b = item.appBundlePath { cur.bundle = b }
            cur.indices.append(idx)
            cur.size += max(0, item.size)
            if item.isSelected { cur.selected += 1 }
            grouped[gid] = cur
        }
        return grouped.map { key, val in
            CleanerSubGroup(
                id: key,
                title: val.title,
                symbolName: val.symbol,
                bundlePath: val.bundle,
                isOrphanedGroup: val.orphaned,
                sortOrder: val.order,
                itemIndices: val.indices,
                totalSize: val.size,
                selectedCount: val.selected
            )
        }.sorted { lhs, rhs in
            if category == .appData {
                return lhs.totalSize > rhs.totalSize
            }
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            return lhs.totalSize > rhs.totalSize
        }
    }
}

struct CleanerScanProgress {
    let fraction: Double
    let currentCategoryTitle: String
    let currentPath: String
    let accumulatedBytes: Int64
    let elapsedSeconds: TimeInterval
}

struct CleanerScanReport {
    let scope: CleanerScanScope
    let results: [CleanerCategoryResult]
    let elapsedSeconds: TimeInterval
}

struct CleanerExecutionSummary {
    let deletedCount: Int
    let failedCount: Int
    let freedBytes: Int64
    let mode: CleanerDeleteMode
    let failedSamples: [String]
}

// MARK: - 取消令牌

final class CleanerCancellationToken {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

// MARK: - 硬编码安全围栏

enum CleanerSafetyGuard {
    private static let protectedSystemPrefixes: [String] = [
        "/System", "/bin", "/sbin", "/usr", "/etc", "/dev", "/cores"
    ]

    private static let protectedExactPaths: Set<String> = {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        return [
            "/", "/Applications", "/Applications/Utilities",
            "/Library", "/Library/Caches", "/Library/Logs", "/Library/Logs/DiagnosticReports",
            "/Users", "/Users/Shared", "/Volumes", "/private", "/var", "/opt",
            home,
            "\(home)/Desktop",
            "\(home)/Documents",
            "\(home)/Downloads",
            "\(home)/Pictures",
            "\(home)/Movies",
            "\(home)/Music",
            "\(home)/Public",
            "\(home)/Applications",
            "\(home)/Library",
            "\(home)/Library/Caches",
            "\(home)/Library/Logs",
            "\(home)/Library/Logs/DiagnosticReports",
            "\(home)/Library/Logs/CrashReporter",
            "\(home)/Library/Application Support",
            "\(home)/Library/Application Support/MobileSync",
            "\(home)/Library/Application Support/MobileSync/Backup",
            "\(home)/Library/Preferences",
            "\(home)/Library/Containers",
            "\(home)/Library/Group Containers",
            "\(home)/Library/Mobile Documents",
            "\(home)/Library/Saved Application State",
            "\(home)/Library/HTTPStorages",
            "\(home)/Library/Keychains",
            "\(home)/Library/Accounts",
            "\(home)/Library/Mail",
            "\(home)/Library/Messages",
            "\(home)/Library/Calendars",
            "\(home)/Library/Contacts",
            "\(home)/Library/Cookies",
            "\(home)/Library/Safari",
            "\(home)/Library/CloudStorage",
            "\(home)/Library/Passwords",
            "\(home)/Library/Developer",
            "\(home)/Library/Developer/Xcode",
            "\(home)/Library/Developer/Xcode/DerivedData",
            "\(home)/Library/Developer/Xcode/Archives",
            "\(home)/Library/Developer/Xcode/iOS DeviceSupport",
            "\(home)/Library/Developer/Xcode/watchOS DeviceSupport",
            "\(home)/Library/Developer/CoreSimulator/Caches",
            "\(home)/.Trash",
            "\(home)/.ssh",
            "\(home)/.gnupg",
            "\(home)/.aws",
            "\(home)/.kube",
            "\(home)/.config",
            "\(home)/.docker",
            "\(home)/Parallels",
            "\(home)/Virtual Machines.localized"
        ]
    }()

    private static let protectedHomeSubtreeRelativePaths: [String] = [
        ".ssh", ".gnupg", ".aws", ".kube",
        "Library/Keychains", "Library/Accounts", "Library/Mail",
        "Library/Messages", "Library/Calendars", "Library/Contacts",
        "Library/CloudStorage", "Library/Mobile Documents", "Library/Passwords"
    ]

    static let excludedCacheNames: Set<String> = [
        "com.apple.Safari",
        "com.apple.CloudKit",
        "com.apple.bird",
        "com.apple.homed",
        "com.apple.accountsd",
        "com.apple.nsurlsessiond",
        "com.apple.securityd",
        "com.apple.TCC",
        "com.apple.iCloudHelper",
        "CloudKit",
        "com.liceal.maple",
        "com.maple.app"
    ]

    static func isSafeToDelete(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let stdPath = url.standardizedFileURL.path
        guard !stdPath.isEmpty, stdPath.hasPrefix("/") else { return false }
        if protectedExactPaths.contains(stdPath) { return false }

        // 禁止清理 Maple 自身应用包
        let selfAppPath = Bundle.main.bundleURL.standardizedFileURL.path
        if !selfAppPath.isEmpty && (stdPath == selfAppPath || stdPath.hasPrefix(selfAppPath + "/")) {
            return false
        }

        for sysPrefix in protectedSystemPrefixes {
            if stdPath == sysPrefix || stdPath.hasPrefix(sysPrefix + "/") {
                return false
            }
        }

        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        for rel in protectedHomeSubtreeRelativePaths {
            let protectedDir = "\(home)/\(rel)"
            if stdPath == protectedDir || stdPath.hasPrefix(protectedDir + "/") {
                return false
            }
        }

        let isSymlink = (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? false
        if !isSymlink {
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
            if protectedExactPaths.contains(resolved) { return false }
            for sysPrefix in protectedSystemPrefixes {
                if resolved == sysPrefix || resolved.hasPrefix(sysPrefix + "/") {
                    return false
                }
            }
            for rel in protectedHomeSubtreeRelativePaths {
                let protectedDir = "\(home)/\(rel)"
                if resolved == protectedDir || resolved.hasPrefix(protectedDir + "/") {
                    return false
                }
            }
        }

        return true
    }
}

// MARK: - 清理扫描与执行引擎

final class CleanerEngine {
    static let shared = CleanerEngine()

    private let workQueue = DispatchQueue(label: "com.maple.cleaner.engine", qos: .userInitiated)

    /// 缓存冷热分界线：30 天内有读写视为“活跃热缓存”（有用，保留加速，默认不勾选）；超 30 天未动视为“过期冷缓存”
    private static let coldCacheMinAgeDays: Double = 30
    /// 独立软件长期未使用阈值：90 天未打开且体积 ≥ 30 MB
    private static let unusedAppMinAgeDays: Double = 90
    private static let unusedAppMinBytes: Int64 = 30 * 1024 * 1024

    private static let oldInstallerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "xip", "ipa", "apk", "ipsw"]
    private static let oldInstallerMinAgeDays: Double = 14
    private static let oldArchiveExtensions: Set<String> = ["zip", "rar", "7z", "tar", "gz", "tgz", "xz", "bz2"]
    private static let oldArchiveMinAgeDays: Double = 30
    private static let oldArchiveMinBytes: Int64 = 20 * 1024 * 1024
    private static let incompleteDownloadExtensions: Set<String> = ["crdownload", "download", "part", "aria2"]
    private static let largeFileMinBytes: Int64 = 50 * 1024 * 1024
    private static let staleFileMinBytes: Int64 = 20 * 1024 * 1024
    private static let staleFileMinAgeDays: Double = 180
    private static let duplicateMinBytes: Int64 = 100 * 1024

    private static let devOwnedLibraryCacheNames: Set<String> = [
        "Homebrew", "pip", "Yarn", "pnpm", "CocoaPods",
        "org.swift.swiftpm", "go-build", "pypoetry",
        "typescript", "ms-playwright", "Cypress", "electron", "node-gyp"
    ]

    private static let safeDevCacheDirNames: Set<String> = [
        ".build", "DerivedData", "node_modules", "Pods",
        "__pycache__", ".pytest_cache", ".mypy_cache",
        ".next", ".nuxt", ".turbo", ".parcel-cache", ".dart_tool"
    ]

    private static let packageExtensions: Set<String> = [
        "app", "framework", "bundle", "plugin", "kext", "xcodeproj", "xcworkspace",
        "photoslibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle", "pkg", "mpkg",
        "pages", "numbers", "key", "rtfd", "xcassets", "scnassets",
        "pvm", "utm", "vmwarevm", "band", "logicx", "sketch", "playground", "docset"
    ]

    private static let skipTraverseDirNames: Set<String> = [
        ".git", ".hg", ".svn", ".Trash", "Library",
        "CloudStorage", "Mobile Documents", "Parallels", "Virtual Machines.localized"
    ]

    // MARK: - 应用专项档案

    private struct AppSubRule {
        let subGroupTitle: String
        let explanation: String
        let relativePaths: [String]
        let isCache: Bool
        let expandChildren: Bool
    }

    private struct AppCleanProfile {
        let id: String
        let appTitle: String
        let bundleID: String?
        let rules: [AppSubRule]
    }

    private static let appProfiles: [AppCleanProfile] = [
        AppCleanProfile(
            id: "wechat", appTitle: "微信", bundleID: "com.tencent.xinWeChat",
            rules: [
                AppSubRule(
                    subGroupTitle: "程序与网页缓存",
                    explanation: "微信程序临时与内置网页缓存（不动聊天记录与收发文件）",
                    relativePaths: [
                        "Library/Caches/com.tencent.xinWeChat",
                        "Library/Containers/com.tencent.xinWeChat/Data/Library/Caches",
                        "Library/Containers/com.tencent.xinWeChat/Data/Library/Application Support/com.tencent.xinWeChat/WebviewCache",
                        "Library/Containers/com.tencent.xinWeChat/Data/Library/Application Support/com.tencent.xinWeChat/Temp",
                        "Library/Containers/com.tencent.xinWeChat/Data/Library/Application Support/com.tencent.xinWeChat/Log"
                    ],
                    isCache: true, expandChildren: true
                )
            ]
        ),
        AppCleanProfile(
            id: "qq", appTitle: "QQ", bundleID: "com.tencent.qq",
            rules: [
                AppSubRule(
                    subGroupTitle: "程序缓存",
                    explanation: "QQ 临时与网页渲染缓存（不动聊天记录与接收文件）",
                    relativePaths: ["Library/Caches/com.tencent.qq", "Library/Containers/com.tencent.qq/Data/Library/Caches"],
                    isCache: true, expandChildren: true
                )
            ]
        ),
        AppCleanProfile(
            id: "wecom", appTitle: "企业微信", bundleID: "com.tencent.WeWorkMac",
            rules: [
                AppSubRule(
                    subGroupTitle: "程序缓存",
                    explanation: "企业微信程序与网页缓存（不动聊天记录与文件）",
                    relativePaths: ["Library/Caches/com.tencent.WeWorkMac", "Library/Containers/com.tencent.WeWorkMac/Data/Library/Caches"],
                    isCache: true, expandChildren: true
                )
            ]
        ),
        AppCleanProfile(
            id: "dingtalk", appTitle: "钉钉", bundleID: "com.alibaba.DingTalkMac",
            rules: [
                AppSubRule(
                    subGroupTitle: "程序与网页缓存",
                    explanation: "钉钉程序与渲染缓存（不动聊天记录与云端文件）",
                    relativePaths: [
                        "Library/Caches/com.alibaba.DingTalkMac",
                        "Library/Application Support/DingTalkMac/Cache",
                        "Library/Application Support/DingTalkMac/Code Cache",
                        "Library/Application Support/DingTalkMac/GPUCache"
                    ],
                    isCache: true, expandChildren: false
                )
            ]
        ),
        AppCleanProfile(
            id: "feishu", appTitle: "飞书", bundleID: "com.electron.lark",
            rules: [
                AppSubRule(
                    subGroupTitle: "程序与网页缓存",
                    explanation: "飞书网页与 GPU 渲染缓存（消息与云文档均在云端）",
                    relativePaths: [
                        "Library/Caches/com.electron.lark",
                        "Library/Caches/com.bytedance.feishu",
                        "Library/Application Support/LarkShell/Cache",
                        "Library/Application Support/LarkShell/Code Cache",
                        "Library/Application Support/LarkShell/GPUCache"
                    ],
                    isCache: true, expandChildren: false
                )
            ]
        ),
        AppCleanProfile(
            id: "telegram", appTitle: "Telegram", bundleID: "ru.keepcoder.Telegram",
            rules: [
                AppSubRule(
                    subGroupTitle: "程序缓存",
                    explanation: "Telegram 本地界面与临时缓存（云端记录不受影响）",
                    relativePaths: ["Library/Caches/ru.keepcoder.Telegram", "Library/Containers/ru.keepcoder.Telegram/Data/Library/Caches"],
                    isCache: true, expandChildren: true
                )
            ]
        ),
        AppCleanProfile(
            id: "discord", appTitle: "Discord", bundleID: "com.hnc.Discord",
            rules: [
                AppSubRule(
                    subGroupTitle: "渲染缓存",
                    explanation: "Discord 图片、脚本与 GPU 渲染缓存",
                    relativePaths: [
                        "Library/Caches/com.hnc.Discord",
                        "Library/Application Support/discord/Cache",
                        "Library/Application Support/discord/Code Cache",
                        "Library/Application Support/discord/GPUCache"
                    ],
                    isCache: true, expandChildren: false
                )
            ]
        ),
        AppCleanProfile(
            id: "slack", appTitle: "Slack", bundleID: "com.tinyspeck.slackmacgap",
            rules: [
                AppSubRule(
                    subGroupTitle: "渲染缓存",
                    explanation: "Slack 工作区网页与 GPU 缓存",
                    relativePaths: [
                        "Library/Caches/com.tinyspeck.slackmacgap",
                        "Library/Application Support/Slack/Cache",
                        "Library/Application Support/Slack/Code Cache",
                        "Library/Application Support/Slack/GPUCache",
                        "Library/Application Support/Slack/Service Worker/CacheStorage"
                    ],
                    isCache: true, expandChildren: false
                )
            ]
        ),
        AppCleanProfile(
            id: "chrome", appTitle: "Google Chrome", bundleID: "com.google.Chrome",
            rules: [
                AppSubRule(
                    subGroupTitle: "浏览器磁盘缓存",
                    explanation: "网页图片与脚本缓存（不影响书签、历史、密码与扩展）",
                    relativePaths: ["Library/Caches/Google/Chrome", "Library/Caches/com.google.Chrome"],
                    isCache: true, expandChildren: false
                )
            ]
        ),
        AppCleanProfile(
            id: "edge", appTitle: "Microsoft Edge", bundleID: "com.microsoft.edgemac",
            rules: [
                AppSubRule(
                    subGroupTitle: "浏览器磁盘缓存",
                    explanation: "Edge 网页与脚本缓存（不影响书签、历史与密码）",
                    relativePaths: ["Library/Caches/Microsoft Edge", "Library/Caches/com.microsoft.edgemac"],
                    isCache: true, expandChildren: false
                )
            ]
        ),
        AppCleanProfile(
            id: "arc", appTitle: "Arc", bundleID: "company.thebrowser.Browser",
            rules: [
                AppSubRule(
                    subGroupTitle: "浏览器磁盘缓存",
                    explanation: "Arc 网页与渲染缓存（不影响空间、书签与登录状态）",
                    relativePaths: ["Library/Caches/Arc", "Library/Caches/company.thebrowser.Browser"],
                    isCache: true, expandChildren: false
                )
            ]
        ),
        AppCleanProfile(
            id: "brave", appTitle: "Brave", bundleID: "com.brave.Browser",
            rules: [
                AppSubRule(
                    subGroupTitle: "浏览器磁盘缓存",
                    explanation: "Brave 网页磁盘缓存（不影响书签与密码）",
                    relativePaths: ["Library/Caches/BraveSoftware/Brave-Browser", "Library/Caches/com.brave.Browser"],
                    isCache: true, expandChildren: false
                )
            ]
        ),
        AppCleanProfile(
            id: "firefox", appTitle: "Firefox", bundleID: "org.mozilla.firefox",
            rules: [
                AppSubRule(
                    subGroupTitle: "浏览器磁盘缓存",
                    explanation: "火狐浏览器网页与媒体缓存（不影响书签与密码）",
                    relativePaths: ["Library/Caches/Firefox", "Library/Caches/org.mozilla.firefox"],
                    isCache: true, expandChildren: false
                )
            ]
        ),
        AppCleanProfile(
            id: "mail", appTitle: "Apple 邮件", bundleID: "com.apple.mail",
            rules: [
                AppSubRule(
                    subGroupTitle: "邮件下载附件缓存",
                    explanation: "查阅邮件时自动缓存在本地的附件副本（云端邮件仍保留原件，请按需核对）",
                    relativePaths: ["Library/Containers/com.apple.mail/Data/Library/Mail Downloads"],
                    isCache: false, expandChildren: true
                )
            ]
        ),
        AppCleanProfile(
            id: "spotify", appTitle: "Spotify", bundleID: "com.spotify.client",
            rules: [
                AppSubRule(
                    subGroupTitle: "播放缓冲",
                    explanation: "流媒体音乐试听缓存（不影响歌单与已下载离线曲目）",
                    relativePaths: ["Library/Caches/com.spotify.client"],
                    isCache: true, expandChildren: false
                )
            ]
        ),
        AppCleanProfile(
            id: "netease", appTitle: "网易云音乐", bundleID: "com.netease.163music",
            rules: [
                AppSubRule(
                    subGroupTitle: "播放缓存",
                    explanation: "在线试听音频与专辑封面缓存",
                    relativePaths: ["Library/Caches/com.netease.163music", "Library/Containers/com.netease.163music/Data/Caches"],
                    isCache: true, expandChildren: true
                )
            ]
        ),
        AppCleanProfile(
            id: "qqmusic", appTitle: "QQ 音乐", bundleID: "com.tencent.QQMusicMac",
            rules: [
                AppSubRule(
                    subGroupTitle: "播放缓存",
                    explanation: "在线试听音频与专辑封面缓存",
                    relativePaths: ["Library/Caches/com.tencent.QQMusicMac", "Library/Containers/com.tencent.QQMusicMac/Data/Library/Caches"],
                    isCache: true, expandChildren: true
                )
            ]
        ),
        AppCleanProfile(
            id: "adobe", appTitle: "Adobe 创意套件", bundleID: nil,
            rules: [
                AppSubRule(
                    subGroupTitle: "媒体与预览缓存",
                    explanation: "Premiere / After Effects / Photoshop 临时媒体与音频波形缓存",
                    relativePaths: [
                        "Library/Application Support/Adobe/Common/Media Cache",
                        "Library/Application Support/Adobe/Common/Media Cache Files",
                        "Library/Application Support/Adobe/Common/Peak Files",
                        "Library/Caches/Adobe"
                    ],
                    isCache: true, expandChildren: false
                )
            ]
        ),
        AppCleanProfile(
            id: "jianying", appTitle: "剪映专业版", bundleID: "com.lemon.lvpro",
            rules: [
                AppSubRule(
                    subGroupTitle: "渲染缓存",
                    explanation: "视频预览渲染临时缓存（不影响草稿工程文件）",
                    relativePaths: ["Library/Caches/com.lemon.lvpro", "Library/Containers/com.lemon.lvpro/Data/Library/Caches"],
                    isCache: true, expandChildren: true
                )
            ]
        ),
        AppCleanProfile(
            id: "bilibili", appTitle: "哔哩哔哩", bundleID: "tv.danmaku.bili",
            rules: [
                AppSubRule(
                    subGroupTitle: "播放缓存",
                    explanation: "B 站客户端图片与临时视频缓冲",
                    relativePaths: ["Library/Caches/tv.danmaku.bili", "Library/Containers/tv.danmaku.bili/Data/Library/Caches"],
                    isCache: true, expandChildren: true
                )
            ]
        ),
        AppCleanProfile(
            id: "baidunetdisk", appTitle: "百度网盘", bundleID: "com.baidu.BaiduNetdisk-mac",
            rules: [
                AppSubRule(
                    subGroupTitle: "临时缓存",
                    explanation: "网盘预览缩略图与程序临时缓存（不影响已下载文件）",
                    relativePaths: ["Library/Caches/com.baidu.BaiduNetdisk-mac"],
                    isCache: true, expandChildren: false
                )
            ]
        ),
        AppCleanProfile(
            id: "vscode", appTitle: "VS Code", bundleID: "com.microsoft.VSCode",
            rules: [
                AppSubRule(
                    subGroupTitle: "渲染缓存",
                    explanation: "VS Code 界面与脚本缓存（不影响代码、插件与设置）",
                    relativePaths: [
                        "Library/Caches/com.microsoft.VSCode",
                        "Library/Application Support/Code/Cache",
                        "Library/Application Support/Code/CachedData",
                        "Library/Application Support/Code/Code Cache",
                        "Library/Application Support/Code/GPUCache"
                    ],
                    isCache: true, expandChildren: false
                )
            ]
        ),
        AppCleanProfile(
            id: "cursor", appTitle: "Cursor", bundleID: "com.todesktop.230313mzl4w4u92",
            rules: [
                AppSubRule(
                    subGroupTitle: "渲染缓存",
                    explanation: "Cursor 编辑器界面与缓存数据（不影响代码、插件与设置）",
                    relativePaths: [
                        "Library/Caches/com.todesktop.230313mzl4w4u92",
                        "Library/Application Support/Cursor/Cache",
                        "Library/Application Support/Cursor/CachedData",
                        "Library/Application Support/Cursor/Code Cache",
                        "Library/Application Support/Cursor/GPUCache"
                    ],
                    isCache: true, expandChildren: false
                )
            ]
        ),
        AppCleanProfile(
            id: "jetbrains", appTitle: "JetBrains IDE", bundleID: nil,
            rules: [
                AppSubRule(
                    subGroupTitle: "索引与系统缓存",
                    explanation: "IDEA / PyCharm / WebStorm 缓存索引（重启 IDE 自动重建）",
                    relativePaths: ["Library/Caches/JetBrains"],
                    isCache: true, expandChildren: true
                )
            ]
        ),
        AppCleanProfile(
            id: "notion", appTitle: "Notion", bundleID: "notion.id",
            rules: [
                AppSubRule(
                    subGroupTitle: "本地渲染缓存",
                    explanation: "Notion 客户端本地渲染缓存（文档保存在云端）",
                    relativePaths: [
                        "Library/Caches/notion.id",
                        "Library/Application Support/Notion/Cache",
                        "Library/Application Support/Notion/Code Cache",
                        "Library/Application Support/Notion/GPUCache"
                    ],
                    isCache: true, expandChildren: false
                )
            ]
        ),
        AppCleanProfile(
            id: "figma", appTitle: "Figma", bundleID: "com.figma.Desktop",
            rules: [
                AppSubRule(
                    subGroupTitle: "画布与渲染缓存",
                    explanation: "Figma 桌面端字体与画布渲染缓存（文件在云端）",
                    relativePaths: [
                        "Library/Caches/com.figma.Desktop",
                        "Library/Application Support/Figma/Cache",
                        "Library/Application Support/Figma/Code Cache",
                        "Library/Application Support/Figma/GPUCache"
                    ],
                    isCache: true, expandChildren: false
                )
            ]
        ),
        AppCleanProfile(
            id: "steam", appTitle: "Steam", bundleID: "com.valvesoftware.steam",
            rules: [
                AppSubRule(
                    subGroupTitle: "商店与社区缓存",
                    explanation: "Steam 商店网页与社区图片缓存（不影响已安装游戏）",
                    relativePaths: ["Library/Caches/com.valvesoftware.steam"],
                    isCache: true, expandChildren: false
                )
            ]
        )
    ]

    private struct GlobalDevCacheSpec {
        let treeGroupID: String
        let treeGroupTitle: String
        let treeGroupSymbol: String
        let treeOrder: Int
        let name: String
        let explanation: String
        let relativePath: String
        let expandChildren: Bool
        let bundleID: String?
    }

    private static let globalDevCacheSpecs: [GlobalDevCacheSpec] = [
        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devApple, treeGroupTitle: "Xcode 与 Apple 开发", treeGroupSymbol: "hammer", treeOrder: 1, name: "Xcode DerivedData", explanation: "Xcode 项目编译派生数据与索引（重新编译自动生成）", relativePath: "Library/Developer/Xcode/DerivedData", expandChildren: true, bundleID: "com.apple.dt.Xcode"),
        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devApple, treeGroupTitle: "Xcode 与 Apple 开发", treeGroupSymbol: "hammer", treeOrder: 1, name: "iOS DeviceSupport", explanation: "历史 iOS 真机调试符号（连接真机时可重新提取）", relativePath: "Library/Developer/Xcode/iOS DeviceSupport", expandChildren: true, bundleID: "com.apple.dt.Xcode"),
        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devApple, treeGroupTitle: "Xcode 与 Apple 开发", treeGroupSymbol: "hammer", treeOrder: 1, name: "watchOS DeviceSupport", explanation: "历史 watchOS 真机调试符号", relativePath: "Library/Developer/Xcode/watchOS DeviceSupport", expandChildren: true, bundleID: "com.apple.dt.Xcode"),
        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devApple, treeGroupTitle: "Xcode 与 Apple 开发", treeGroupSymbol: "hammer", treeOrder: 1, name: "CoreSimulator 缓存", explanation: "iOS 模拟器运行时与镜像临时缓存", relativePath: "Library/Developer/CoreSimulator/Caches", expandChildren: true, bundleID: "com.apple.dt.Xcode"),
        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devApple, treeGroupTitle: "Xcode 与 Apple 开发", treeGroupSymbol: "hammer", treeOrder: 1, name: "SwiftPM 依赖缓存", explanation: "Swift Package Manager 下载的依赖仓库缓存", relativePath: "Library/Caches/org.swift.swiftpm", expandChildren: false, bundleID: "com.apple.dt.Xcode"),
        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devApple, treeGroupTitle: "Xcode 与 Apple 开发", treeGroupSymbol: "hammer", treeOrder: 1, name: "CocoaPods 缓存", explanation: "CocoaPods 下载的第三方库源码与规格缓存", relativePath: "Library/Caches/CocoaPods", expandChildren: false, bundleID: nil),

        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devHomebrew, treeGroupTitle: "Homebrew 缓存", treeGroupSymbol: "shippingbox", treeOrder: 2, name: "Homebrew 下载缓存", explanation: "brew 安装软件后遗留的历史压缩包与 bottle 缓存", relativePath: "Library/Caches/Homebrew", expandChildren: false, bundleID: nil),

        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devJS, treeGroupTitle: "前端与 Node.js", treeGroupSymbol: "chevron.left.forwardslash.chevron.right", treeOrder: 3, name: "npm 下载缓存", explanation: "Node.js npm 全局包缓存 (~/.npm/_cacache)", relativePath: ".npm/_cacache", expandChildren: false, bundleID: nil),
        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devJS, treeGroupTitle: "前端与 Node.js", treeGroupSymbol: "chevron.left.forwardslash.chevron.right", treeOrder: 3, name: "Yarn 全局缓存", explanation: "Node.js Yarn 全局下载包缓存", relativePath: "Library/Caches/Yarn", expandChildren: false, bundleID: nil),
        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devJS, treeGroupTitle: "前端与 Node.js", treeGroupSymbol: "chevron.left.forwardslash.chevron.right", treeOrder: 3, name: "pnpm 存储缓存", explanation: "Node.js pnpm 全局包缓存", relativePath: "Library/Caches/pnpm", expandChildren: false, bundleID: nil),
        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devJS, treeGroupTitle: "前端与 Node.js", treeGroupSymbol: "chevron.left.forwardslash.chevron.right", treeOrder: 3, name: "pnpm Store", explanation: "Node.js pnpm 本地内容寻址仓库", relativePath: "Library/pnpm/store", expandChildren: false, bundleID: nil),
        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devJS, treeGroupTitle: "前端与 Node.js", treeGroupSymbol: "chevron.left.forwardslash.chevron.right", treeOrder: 3, name: "Bun 包缓存", explanation: "Bun 运行时下载的全局依赖包缓存", relativePath: ".bun/install/cache", expandChildren: false, bundleID: nil),
        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devJS, treeGroupTitle: "前端与 Node.js", treeGroupSymbol: "chevron.left.forwardslash.chevron.right", treeOrder: 3, name: "Playwright 浏览器缓存", explanation: "Playwright 自动化测试下载的浏览器内核缓存", relativePath: "Library/Caches/ms-playwright", expandChildren: false, bundleID: nil),
        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devJS, treeGroupTitle: "前端与 Node.js", treeGroupSymbol: "chevron.left.forwardslash.chevron.right", treeOrder: 3, name: "Cypress 缓存", explanation: "Cypress 测试框架预编译二进制缓存", relativePath: "Library/Caches/Cypress", expandChildren: false, bundleID: nil),
        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devJS, treeGroupTitle: "前端与 Node.js", treeGroupSymbol: "chevron.left.forwardslash.chevron.right", treeOrder: 3, name: "Electron 构建缓存", explanation: "Electron 框架预编译包本地缓存", relativePath: "Library/Caches/electron", expandChildren: false, bundleID: nil),

        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devPython, treeGroupTitle: "Python 缓存", treeGroupSymbol: "terminal", treeOrder: 4, name: "Python pip 缓存", explanation: "pip 下载的 .whl / .tar.gz 历史安装包缓存", relativePath: "Library/Caches/pip", expandChildren: false, bundleID: nil),
        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devPython, treeGroupTitle: "Python 缓存", treeGroupSymbol: "terminal", treeOrder: 4, name: "Python uv 缓存", explanation: "uv 包管理器下载与虚拟环境构建缓存", relativePath: ".cache/uv", expandChildren: false, bundleID: nil),
        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devPython, treeGroupTitle: "Python 缓存", treeGroupSymbol: "terminal", treeOrder: 4, name: "Python Poetry 缓存", explanation: "Poetry 依赖包与仓库元数据缓存", relativePath: "Library/Caches/pypoetry", expandChildren: false, bundleID: nil),
        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devPython, treeGroupTitle: "Python 缓存", treeGroupSymbol: "terminal", treeOrder: 4, name: "Conda 包缓存", explanation: "Miniconda 已下载的 tar 包缓存 (pkgs，不影响现有环境)", relativePath: "miniconda3/pkgs", expandChildren: false, bundleID: nil),
        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devPython, treeGroupTitle: "Python 缓存", treeGroupSymbol: "terminal", treeOrder: 4, name: "Anaconda 包缓存", explanation: "Anaconda 已下载的 tar 包缓存 (pkgs，不影响现有环境)", relativePath: "anaconda3/pkgs", expandChildren: false, bundleID: nil),
        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devPython, treeGroupTitle: "Python 缓存", treeGroupSymbol: "terminal", treeOrder: 4, name: "Miniforge 包缓存", explanation: "Miniforge 已下载的 tar 包缓存 (pkgs，不影响现有环境)", relativePath: "miniforge3/pkgs", expandChildren: false, bundleID: nil),

        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devLangs, treeGroupTitle: "Java / Rust / Go / Flutter", treeGroupSymbol: "cpu", treeOrder: 5, name: "Gradle 全局缓存", explanation: "Java / Android Gradle 下载的依赖与构建缓存", relativePath: ".gradle/caches", expandChildren: false, bundleID: nil),
        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devLangs, treeGroupTitle: "Java / Rust / Go / Flutter", treeGroupSymbol: "cpu", treeOrder: 5, name: "Maven 本地仓库", explanation: "Maven 下载的 .jar 依赖缓存（下次构建自动重新拉取）", relativePath: ".m2/repository", expandChildren: false, bundleID: nil),
        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devLangs, treeGroupTitle: "Java / Rust / Go / Flutter", treeGroupSymbol: "cpu", treeOrder: 5, name: "Rust Cargo 包缓存", explanation: "Cargo 下载的 crate 源码压缩包缓存", relativePath: ".cargo/registry/cache", expandChildren: false, bundleID: nil),
        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devLangs, treeGroupTitle: "Java / Rust / Go / Flutter", treeGroupSymbol: "cpu", treeOrder: 5, name: "Rust Cargo 解压源码", explanation: "Cargo 展开的 crate 源码缓存（编译时自动重建）", relativePath: ".cargo/registry/src", expandChildren: false, bundleID: nil),
        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devLangs, treeGroupTitle: "Java / Rust / Go / Flutter", treeGroupSymbol: "cpu", treeOrder: 5, name: "Go 编译缓存", explanation: "Go 增量编译中间产物缓存 (go-build)", relativePath: "Library/Caches/go-build", expandChildren: false, bundleID: nil),
        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devLangs, treeGroupTitle: "Java / Rust / Go / Flutter", treeGroupSymbol: "cpu", treeOrder: 5, name: "Go Module 下载缓存", explanation: "Go 模块下载归档缓存 (pkg/mod/cache)", relativePath: "go/pkg/mod/cache", expandChildren: false, bundleID: nil),
        GlobalDevCacheSpec(treeGroupID: CleanerSubGroupID.devLangs, treeGroupTitle: "Java / Rust / Go / Flutter", treeGroupSymbol: "cpu", treeOrder: 5, name: "Flutter / Dart Pub 缓存", explanation: "Pub 下载的 Dart / Flutter 依赖包缓存", relativePath: ".pub-cache", expandChildren: false, bundleID: nil)
    ]

    private init() {}

    // MARK: - 并发与节流进度辅助

    private let concurrentWorkerQueue = DispatchQueue(label: "com.maple.cleaner.workers", qos: .userInitiated, attributes: .concurrent)

    private static var recommendedWorkerCount: Int {
        min(4, max(2, ProcessInfo.processInfo.activeProcessorCount / 2))
    }

    private func runBoundedConcurrent<T>(_ items: [T],
                                         maxWorkers: Int = CleanerEngine.recommendedWorkerCount,
                                         token: CleanerCancellationToken,
                                         body: @escaping (T) -> Void) {
        guard !items.isEmpty else { return }
        if items.count == 1 || maxWorkers <= 1 {
            for item in items {
                if token.isCancelled { return }
                body(item)
            }
            return
        }
        let semaphore = DispatchSemaphore(value: max(1, maxWorkers))
        let group = DispatchGroup()
        for item in items {
            if token.isCancelled { break }
            semaphore.wait()
            if token.isCancelled {
                semaphore.signal()
                break
            }
            group.enter()
            concurrentWorkerQueue.async {
                defer {
                    semaphore.signal()
                    group.leave()
                }
                guard !token.isCancelled else { return }
                body(item)
            }
        }
        group.wait()
    }

    private final class ScanProgressReporter {
        private let lock = NSLock()
        private let startTime: CFAbsoluteTime
        private let totalSteps: Int
        private let onProgress: (CleanerScanProgress) -> Void
        private var accumulatedBytes: Int64 = 0
        private var completedSteps: Int = 0
        private var lastEmitTime: CFAbsoluteTime = 0

        init(startTime: CFAbsoluteTime, totalSteps: Int, onProgress: @escaping (CleanerScanProgress) -> Void) {
            self.startTime = startTime
            self.totalSteps = max(1, totalSteps)
            self.onProgress = onProgress
        }

        func report(categoryTitle: String, path: String, force: Bool = false) {
            let now = CFAbsoluteTimeGetCurrent()
            lock.lock()
            if !force && (now - lastEmitTime) < 0.08 {
                lock.unlock()
                return
            }
            lastEmitTime = now
            let frac = min(0.98, Double(completedSteps) / Double(totalSteps))
            let bytes = accumulatedBytes
            lock.unlock()

            let progress = CleanerScanProgress(
                fraction: frac,
                currentCategoryTitle: categoryTitle,
                currentPath: (path as NSString).abbreviatingWithTildeInPath,
                accumulatedBytes: bytes,
                elapsedSeconds: now - startTime
            )
            DispatchQueue.main.async { [onProgress] in onProgress(progress) }
        }

        func markStepFinished(addedBytes: Int64, categoryTitle: String) {
            let now = CFAbsoluteTimeGetCurrent()
            lock.lock()
            completedSteps += 1
            accumulatedBytes += max(0, addedBytes)
            lastEmitTime = now
            let frac = min(0.99, Double(completedSteps) / Double(totalSteps))
            let bytes = accumulatedBytes
            lock.unlock()

            let progress = CleanerScanProgress(
                fraction: frac,
                currentCategoryTitle: categoryTitle,
                currentPath: "",
                accumulatedBytes: bytes,
                elapsedSeconds: now - startTime
            )
            DispatchQueue.main.async { [onProgress] in onProgress(progress) }
        }

        var totalAccumulatedBytes: Int64 {
            lock.lock()
            defer { lock.unlock() }
            return accumulatedBytes
        }
    }

    struct UnifiedRootScanOutput {
        var folderJunkItems: [CleanerItem] = []
        var projectDevDirs: [(url: URL, name: String)] = []
        var largeCandidates: [(URL, Int64, Date)] = []
        var staleCandidates: [(URL, Int64, Date)] = []
        var sizeBuckets: [Int64: [(URL, Date)]] = [:]
    }

    /// 使用 POSIX `opendir` / `readdir` 极速判断目录是否为空：读到第一个真实子项立刻返回 `false`，零字符串数组分配。
    static func isDirectoryEmptyFast(atPath path: String) -> Bool {
        guard let dir = opendir(path) else { return false }
        defer { closedir(dir) }
        while let entry = readdir(dir) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { ptr -> String in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) {
                    String(cString: $0)
                }
            }
            if name != "." && name != ".." {
                return false
            }
        }
        return true
    }

    // MARK: - 统一单趟多核并发扫描（Wave 1 并行采样 + Wave 2 并行汇总 + 多级查重漏斗）

    func scan(scope: CleanerScanScope,
              token: CleanerCancellationToken,
              hashCache: CleanerScanCache = .shared,
              onProgress: @escaping (CleanerScanProgress) -> Void,
              onComplete: @escaping (CleanerScanReport) -> Void) {
        workQueue.async { [weak self] in
            guard let self else { return }
            let startTime = CFAbsoluteTimeGetCurrent()
            CleanerRecognizer.shared.resetDynamicCache()
            hashCache.loadIfNeeded()

            let homePath = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
            let isFolderOnlyScope: Bool
            if case .currentFolder(let dir) = scope {
                isFolderOnlyScope = dir.standardizedFileURL.path != homePath
            } else {
                isFolderOnlyScope = false
            }

            let roots = self.folderScanRoots(for: scope)
            let totalSteps = isFolderOnlyScope ? 4 : 9
            let reporter = ScanProgressReporter(startTime: startTime, totalSteps: totalSteps, onProgress: onProgress)
            reporter.report(
                categoryTitle: isFolderOnlyScope ? CleanerCategory.largeAndDuplicates.title : CleanerCategory.appData.title,
                path: scope.primaryFolderURL.path,
                force: true
            )

            let stateLock = NSLock()
            var appDataRes = CleanerCategoryResult(category: .appData, items: [], permissionHint: nil)
            var appClaimed = Set<String>()
            var globalDevItems: [CleanerItem] = []
            var devClaimed = Set<String>()
            var unifiedOutput = UnifiedRootScanOutput()
            var unusedAppsRes = CleanerCategoryResult(category: .unusedApps, items: [], permissionHint: nil)
            var packagesRes = CleanerCategoryResult(category: .packagesAndBackups, items: [], permissionHint: nil)
            var trashRes = CleanerCategoryResult(category: .trash, items: [], permissionHint: nil)

            // Wave 1：互不依赖的目录扫描全部并发执行（当前目录模式仅扫描所选文件夹本身，秒出结果）
            let wave1 = DispatchGroup()

            if !isFolderOnlyScope {
                wave1.enter()
                self.concurrentWorkerQueue.async {
                    defer { wave1.leave() }
                    guard !token.isCancelled else { return }
                    var localClaimed = Set<String>()
                    let res = self.scanAppData(claimedPaths: &localClaimed, token: token) { path in
                        reporter.report(categoryTitle: CleanerCategory.appData.title, path: path)
                    }
                    stateLock.lock()
                    appDataRes = res
                    appClaimed = localClaimed
                    stateLock.unlock()
                    reporter.markStepFinished(addedBytes: res.totalSize, categoryTitle: CleanerCategory.appData.title)
                }

                wave1.enter()
                self.concurrentWorkerQueue.async {
                    defer { wave1.leave() }
                    guard !token.isCancelled else { return }
                    let pair = self.scanGlobalDevCaches(token: token) { path in
                        reporter.report(categoryTitle: CleanerCategory.devJunk.title, path: path)
                    }
                    stateLock.lock()
                    globalDevItems = pair.items
                    devClaimed = pair.claimed
                    stateLock.unlock()
                    reporter.markStepFinished(addedBytes: 0, categoryTitle: CleanerCategory.devJunk.title)
                }

                wave1.enter()
                self.concurrentWorkerQueue.async {
                    defer { wave1.leave() }
                    guard !token.isCancelled else { return }
                    let res = self.scanUnusedStandaloneApps(token: token) { path in
                        reporter.report(categoryTitle: CleanerCategory.unusedApps.title, path: path)
                    }
                    stateLock.lock()
                    unusedAppsRes = res
                    stateLock.unlock()
                    reporter.markStepFinished(addedBytes: res.totalSize, categoryTitle: CleanerCategory.unusedApps.title)
                }

                wave1.enter()
                self.concurrentWorkerQueue.async {
                    defer { wave1.leave() }
                    guard !token.isCancelled else { return }
                    let res = self.scanTrash(token: token) { path in
                        reporter.report(categoryTitle: CleanerCategory.trash.title, path: path)
                    }
                    stateLock.lock()
                    trashRes = res
                    stateLock.unlock()
                    reporter.markStepFinished(addedBytes: res.totalSize, categoryTitle: CleanerCategory.trash.title)
                }
            }

            wave1.enter()
            self.concurrentWorkerQueue.async {
                defer { wave1.leave() }
                guard !token.isCancelled else { return }
                let out = self.unifiedScanUserRoots(in: roots, token: token) { path in
                    reporter.report(categoryTitle: CleanerCategory.largeAndDuplicates.title, path: path)
                }
                stateLock.lock()
                unifiedOutput = out
                stateLock.unlock()
                reporter.markStepFinished(addedBytes: 0, categoryTitle: CleanerCategory.largeAndDuplicates.title)
            }

            wave1.enter()
            self.concurrentWorkerQueue.async {
                defer { wave1.leave() }
                guard !token.isCancelled else { return }
                let res = self.scanPackagesAndBackups(isFolderOnlyScope: isFolderOnlyScope, in: roots, token: token) { path in
                    reporter.report(categoryTitle: CleanerCategory.packagesAndBackups.title, path: path)
                }
                stateLock.lock()
                packagesRes = res
                stateLock.unlock()
                reporter.markStepFinished(addedBytes: res.totalSize, categoryTitle: CleanerCategory.packagesAndBackups.title)
            }

            wave1.wait()
            if token.isCancelled { return }

            // Wave 2：基于 Wave 1 的单趟结果并行汇总系统缓存、项目构建产物、大文件与多级并发查重
            var safeCoreRes = CleanerCategoryResult(category: .safeCoreJunk, items: [], permissionHint: nil)
            var devJunkRes = CleanerCategoryResult(category: .devJunk, items: [], permissionHint: nil)
            var largeAndDupRes = CleanerCategoryResult(category: .largeAndDuplicates, items: [], permissionHint: nil)
            let mergedClaimed = appClaimed.union(devClaimed)

            let wave2 = DispatchGroup()

            wave2.enter()
            self.concurrentWorkerQueue.async {
                defer { wave2.leave() }
                guard !token.isCancelled else { return }
                var localClaimed = mergedClaimed
                let res = self.scanSafeCoreJunk(
                    scope: scope,
                    isFolderOnlyScope: isFolderOnlyScope,
                    folderJunkItems: unifiedOutput.folderJunkItems,
                    claimedPaths: &localClaimed,
                    token: token
                ) { path in
                    reporter.report(categoryTitle: CleanerCategory.safeCoreJunk.title, path: path)
                }
                stateLock.lock()
                safeCoreRes = res
                stateLock.unlock()
                reporter.markStepFinished(addedBytes: res.totalSize, categoryTitle: CleanerCategory.safeCoreJunk.title)
            }

            wave2.enter()
            self.concurrentWorkerQueue.async {
                defer { wave2.leave() }
                guard !token.isCancelled else { return }
                let res = self.finalizeProjectDevDirs(
                    globalItems: globalDevItems,
                    globalClaimed: devClaimed,
                    projectDirs: unifiedOutput.projectDevDirs,
                    token: token
                ) { path in
                    reporter.report(categoryTitle: CleanerCategory.devJunk.title, path: path)
                }
                stateLock.lock()
                devJunkRes = res
                stateLock.unlock()
                reporter.markStepFinished(addedBytes: res.totalSize, categoryTitle: CleanerCategory.devJunk.title)
            }

            wave2.enter()
            self.concurrentWorkerQueue.async {
                defer { wave2.leave() }
                guard !token.isCancelled else { return }
                let res = self.finalizeLargeAndDuplicates(
                    unified: unifiedOutput,
                    hashCache: hashCache,
                    token: token
                ) { path in
                    reporter.report(categoryTitle: CleanerCategory.largeAndDuplicates.title, path: path)
                }
                stateLock.lock()
                largeAndDupRes = res
                stateLock.unlock()
                reporter.markStepFinished(addedBytes: res.totalSize, categoryTitle: CleanerCategory.largeAndDuplicates.title)
            }

            wave2.wait()
            if token.isCancelled { return }

            hashCache.flushToDisk()

            let resultMap: [CleanerCategory: CleanerCategoryResult] = [
                .safeCoreJunk: safeCoreRes,
                .unusedApps: unusedAppsRes,
                .appData: appDataRes,
                .packagesAndBackups: packagesRes,
                .devJunk: devJunkRes,
                .largeAndDuplicates: largeAndDupRes,
                .trash: trashRes
            ]
            let orderedResults = CleanerCategory.allCases.map {
                resultMap[$0] ?? CleanerCategoryResult(category: $0, items: [], permissionHint: nil)
            }
            let totalBytes = orderedResults.reduce(Int64(0)) { $0 + $1.totalSize }
            let elapsed = CFAbsoluteTimeGetCurrent() - startTime
            let doneProgress = CleanerScanProgress(
                fraction: 1.0,
                currentCategoryTitle: "扫描完成".localized,
                currentPath: "",
                accumulatedBytes: totalBytes,
                elapsedSeconds: elapsed
            )
            let scanReport = CleanerScanReport(scope: scope, results: orderedResults, elapsedSeconds: elapsed)
            DispatchQueue.main.async {
                guard !token.isCancelled else { return }
                onProgress(doneProgress)
                onComplete(scanReport)
            }
        }
    }

    // MARK: - 单趟多核并发目录遍历（合并空目录/.DS_Store + 项目构建产物 + 大文件/陈年文件 + 查重分桶）

    func unifiedScanUserRoots(in roots: [URL],
                                      token: CleanerCancellationToken,
                                      reportPath: @escaping (String) -> Void) -> UnifiedRootScanOutput {
        let now = Date()
        let staleCutoff = now.addingTimeInterval(-Self.staleFileMinAgeDays * 86400)
        let resourceKeys: Set<URLResourceKey> = [
            .isDirectoryKey, .isPackageKey, .isRegularFileKey,
            .fileSizeKey, .totalFileAllocatedSizeKey, .contentModificationDateKey,
            .isSymbolicLinkKey, .fileResourceIdentifierKey,
            .ubiquitousItemDownloadingStatusKey, .isUbiquitousItemKey
        ]
        let keyArray = Array(resourceKeys)

        let mergeLock = NSLock()
        var merged = UnifiedRootScanOutput()
        var seenInodes = Set<AnyHashable>()
        var seenProjectPaths = Set<String>()
        var junkCount = 0

        func makeEmptyFolderItem(url: URL, name: String, mod: Date) -> CleanerItem {
            CleanerItem(
                url: url,
                name: name,
                explanation: "超过 7 天为空的可见文件夹，请核对是否仍需保留".localized,
                size: 0,
                modified: mod,
                category: .safeCoreJunk,
                isDirectory: true,
                safetyLevel: .review,
                detailTag: "空文件夹".localized,
                appBundlePath: nil,
                isOrphanedApp: false,
                isActiveHotCache: false,
                treeGroupID: CleanerSubGroupID.sysFolderJunk,
                treeGroupTitle: "目录残留与空文件夹".localized,
                treeGroupSymbol: "folder.badge.minus",
                treeGroupSortOrder: 4,
                subGroupTitle: nil,
                duplicateGroupID: nil,
                isKeepRecommended: false,
                duplicatePeers: [],
                isSelected: false
            )
        }

        func makeMetaJunkItem(url: URL, name: String, size: Int64, mod: Date) -> CleanerItem {
            let explain = CleanerRecognizer.shared.fileTypeExplanation(for: url, isDirectory: false)
            return CleanerItem(
                url: url,
                name: name,
                explanation: explain,
                size: size,
                modified: mod,
                category: .safeCoreJunk,
                isDirectory: false,
                safetyLevel: .safe,
                detailTag: name == ".DS_Store" ? "系统索引残留".localized : "AppleDouble 残留".localized,
                appBundlePath: nil,
                isOrphanedApp: false,
                isActiveHotCache: false,
                treeGroupID: CleanerSubGroupID.sysFolderJunk,
                treeGroupTitle: "目录残留与空文件夹".localized,
                treeGroupSymbol: "folder.badge.minus",
                treeGroupSortOrder: 4,
                subGroupTitle: nil,
                duplicateGroupID: nil,
                isKeepRecommended: false,
                duplicatePeers: [],
                isSelected: true
            )
        }

        func classifyRegularFile(url: URL,
                                 name: String,
                                 vals: URLResourceValues?,
                                 junkRemaining: Int,
                                 outJunk: inout [CleanerItem],
                                 outLarge: inout [(URL, Int64, Date)],
                                 outStale: inout [(URL, Int64, Date)],
                                 onBucket: (Int64, URL, Date, AnyHashable?) -> Void) {
            if name == ".DS_Store" || (name.hasPrefix("._") && CleanerRecognizer.shared.isValidAppleDoubleFile(url)) {
                if junkRemaining > 0, CleanerSafetyGuard.isSafeToDelete(url) {
                    let size = Int64(vals?.fileSize ?? 0)
                    outJunk.append(makeMetaJunkItem(url: url, name: name, size: size, mod: vals?.contentModificationDate ?? .distantPast))
                }
                return
            }
            guard !name.hasPrefix(".") else { return }
            let size = Int64(vals?.fileSize ?? 0)
            guard size >= Self.duplicateMinBytes, CleanerSafetyGuard.isSafeToDelete(url) else { return }
            let mod = vals?.contentModificationDate ?? .distantPast
            let inodeKey: AnyHashable? = (vals?.fileResourceIdentifier as? NSObject).map { AnyHashable($0) }
            onBucket(size, url, mod, inodeKey)
            if size >= Self.largeFileMinBytes { outLarge.append((url, size, mod)) }
            if size >= Self.staleFileMinBytes && mod <= staleCutoff { outStale.append((url, size, mod)) }
        }

        // 两级目录展开后再投入并发池，避免单个超大顶层目录（如 ~/Code、~/flutter）独占一个线程
        var dirsToFanOut: [URL] = []
        let topFM = FileManager()

        func inspectImmediateChildren(of parentDir: URL, expandSubdirs: Bool) {
            guard let children = try? topFM.contentsOfDirectory(
                at: parentDir,
                includingPropertiesForKeys: keyArray,
                options: []
            ) else { return }

            for child in children {
                if token.isCancelled { break }
                let vals = try? child.resourceValues(forKeys: resourceKeys)
                if BundleSizeCache.isCloudDataless(url: child, resourceValues: vals) { continue }
                let name = child.lastPathComponent
                let isDir = vals?.isDirectory ?? false
                let isSymlink = vals?.isSymbolicLink ?? false
                let isPkg = (vals?.isPackage ?? false) || Self.packageExtensions.contains(child.pathExtension.lowercased())

                if isDir {
                    if isSymlink || isPkg || Self.skipTraverseDirNames.contains(name) { continue }
                    let isRustTarget = (name == "target") && topFM.fileExists(atPath: child.deletingLastPathComponent().appendingPathComponent("Cargo.toml").path)
                    if Self.safeDevCacheDirNames.contains(name) || isRustTarget {
                        if CleanerSafetyGuard.isSafeToDelete(child) {
                            let std = child.standardizedFileURL.path
                            if seenProjectPaths.insert(std).inserted {
                                merged.projectDevDirs.append((child, name))
                            }
                        }
                        continue
                    }
                    if name.hasPrefix(".") { continue }
                    if Self.isDirectoryEmptyFast(atPath: child.path) {
                        let folderMod = vals?.contentModificationDate ?? now
                        if junkCount < 500,
                           CleanerSafetyGuard.isSafeToDelete(child),
                           !CleanerRecognizer.shared.isInsideCodeRepository(child),
                           idleDays(since: folderMod, now: now) >= 7 {
                            junkCount += 1
                            merged.folderJunkItems.append(makeEmptyFolderItem(url: child, name: name, mod: folderMod))
                        }
                        continue
                    }
                    if expandSubdirs {
                        inspectImmediateChildren(of: child, expandSubdirs: false)
                    } else {
                        dirsToFanOut.append(child)
                    }
                } else if vals?.isRegularFile == true {
                    var localJunk: [CleanerItem] = []
                    var localLarge: [(URL, Int64, Date)] = []
                    var localStale: [(URL, Int64, Date)] = []
                    var localBucketEntries: [(Int64, URL, Date, AnyHashable?)] = []
                    classifyRegularFile(
                        url: child,
                        name: name,
                        vals: vals,
                        junkRemaining: 500 - junkCount,
                        outJunk: &localJunk,
                        outLarge: &localLarge,
                        outStale: &localStale
                    ) { size, url, mod, inodeKey in
                        localBucketEntries.append((size, url, mod, inodeKey))
                    }
                    if !localJunk.isEmpty {
                        merged.folderJunkItems.append(contentsOf: localJunk)
                        junkCount += localJunk.count
                    }
                    if !localLarge.isEmpty { merged.largeCandidates.append(contentsOf: localLarge) }
                    if !localStale.isEmpty { merged.staleCandidates.append(contentsOf: localStale) }
                    for (size, url, mod, inodeKey) in localBucketEntries {
                        if let key = inodeKey, !seenInodes.insert(key).inserted { continue }
                        merged.sizeBuckets[size, default: []].append((url, mod))
                    }
                }
            }
        }

        for root in roots {
            if token.isCancelled { break }
            inspectImmediateChildren(of: root, expandSubdirs: true)
        }

        // 将两级展开后的子目录分配给受控多核工作池并发遍历
        runBoundedConcurrent(dirsToFanOut, token: token) { dirURL in
            let fm = FileManager()
            var localJunk: [CleanerItem] = []
            var localDevDirs: [(URL, String)] = []
            var localLarge: [(URL, Int64, Date)] = []
            var localStale: [(URL, Int64, Date)] = []
            var localBuckets: [Int64: [(URL, Date, AnyHashable?)]] = [:]

            guard let enumerator = fm.enumerator(
                at: dirURL,
                includingPropertiesForKeys: keyArray,
                options: []
            ) else { return }

            var scanned = 0
            for case let url as URL in enumerator {
                if token.isCancelled { break }
                scanned += 1
                if scanned & 255 == 0 { reportPath(url.path) }

                let vals = try? url.resourceValues(forKeys: resourceKeys)
                if BundleSizeCache.isCloudDataless(url: url, resourceValues: vals) {
                    if vals?.isDirectory == true { enumerator.skipDescendants() }
                    continue
                }
                let name = url.lastPathComponent
                let isDir = vals?.isDirectory ?? false
                let isSymlink = vals?.isSymbolicLink ?? false
                let isPkg = (vals?.isPackage ?? false) || Self.packageExtensions.contains(url.pathExtension.lowercased())

                if isDir {
                    if isSymlink || isPkg || Self.skipTraverseDirNames.contains(name) {
                        enumerator.skipDescendants()
                        continue
                    }
                    let isRustTarget = (name == "target") && fm.fileExists(atPath: url.deletingLastPathComponent().appendingPathComponent("Cargo.toml").path)
                    if Self.safeDevCacheDirNames.contains(name) || isRustTarget {
                        enumerator.skipDescendants()
                        if CleanerSafetyGuard.isSafeToDelete(url) {
                            localDevDirs.append((url, name))
                        }
                        continue
                    }
                    if name.hasPrefix(".") {
                        enumerator.skipDescendants()
                        continue
                    }
                    if Self.isDirectoryEmptyFast(atPath: url.path) {
                        let folderMod = vals?.contentModificationDate ?? now
                        if localJunk.count < 120,
                           CleanerSafetyGuard.isSafeToDelete(url),
                           !CleanerRecognizer.shared.isInsideCodeRepository(url),
                           self.idleDays(since: folderMod, now: now) >= 7 {
                            localJunk.append(makeEmptyFolderItem(url: url, name: name, mod: folderMod))
                        }
                        enumerator.skipDescendants()
                    }
                } else if vals?.isRegularFile == true {
                    classifyRegularFile(
                        url: url,
                        name: name,
                        vals: vals,
                        junkRemaining: 120 - localJunk.count,
                        outJunk: &localJunk,
                        outLarge: &localLarge,
                        outStale: &localStale
                    ) { size, fileURL, mod, inodeKey in
                        localBuckets[size, default: []].append((fileURL, mod, inodeKey))
                    }
                }
            }

            mergeLock.lock()
            if junkCount < 500 && !localJunk.isEmpty {
                let remaining = 500 - junkCount
                let slice = localJunk.prefix(remaining)
                merged.folderJunkItems.append(contentsOf: slice)
                junkCount += slice.count
            }
            for (url, name) in localDevDirs {
                let std = url.standardizedFileURL.path
                if seenProjectPaths.insert(std).inserted {
                    merged.projectDevDirs.append((url, name))
                }
            }
            merged.largeCandidates.append(contentsOf: localLarge)
            merged.staleCandidates.append(contentsOf: localStale)
            for (size, list) in localBuckets {
                for (url, mod, inodeKey) in list {
                    if let key = inodeKey, !seenInodes.insert(key).inserted { continue }
                    merged.sizeBuckets[size, default: []].append((url, mod))
                }
            }
            mergeLock.unlock()
        }

        return merged
    }

    private func folderScanRoots(for scope: CleanerScanScope) -> [URL] {
        switch scope {
        case .currentFolder(let url):
            return [url.standardizedFileURL]
        case .home:
            return [FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL]
        case .fullDisk:
            var roots = [FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL]
            let shared = URL(fileURLWithPath: "/Users/Shared")
            if FileManager.default.fileExists(atPath: shared.path) {
                roots.append(shared)
            }
            return roots
        }
    }

    /// 评估目录/文件的“最新活跃时间”（对目录采样其直接子项，避免把天天在用的热缓存误判为冷缓存）
    private func latestActivityDate(for url: URL, isDirectory: Bool, fm: FileManager) -> Date {
        var latest = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        if isDirectory, let children = try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            for child in children.prefix(32) {
                if let m = try? child.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, m > latest {
                    latest = m
                }
            }
        }
        return latest
    }

    private func idleDays(since date: Date, now: Date) -> Int {
        max(0, Int(now.timeIntervalSince(date) / 86400))
    }

    // MARK: 1. 系统残留与过期缓存（严格区分：孤立残留/崩溃/冷缓存 默认勾选；30 天内活跃热缓存 默认保留加速！）

    private func scanSafeCoreJunk(scope: CleanerScanScope,
                                  isFolderOnlyScope: Bool,
                                  folderJunkItems: [CleanerItem],
                                  claimedPaths: inout Set<String>,
                                  token: CleanerCancellationToken,
                                  reportPath: @escaping (String) -> Void) -> CleanerCategoryResult {
        if isFolderOnlyScope {
            var sorted = folderJunkItems
            sorted.sort { $0.size > $1.size }
            return CleanerCategoryResult(category: .safeCoreJunk, items: sorted, permissionHint: nil)
        }
        let fm = FileManager()
        let home = fm.homeDirectoryForCurrentUser
        let now = Date()
        var items: [CleanerItem] = folderJunkItems

        // 1.1 已卸载应用孤立残留（软件早卸了，100% 无用 → 核心默认勾选！）
        let orphanRoots: [(URL, String)] = [
            (home.appendingPathComponent("Library/Caches"), "残留缓存".localized),
            (home.appendingPathComponent("Library/Logs"), "残留日志".localized),
            (home.appendingPathComponent("Library/Saved Application State"), "残留窗口状态".localized),
            (home.appendingPathComponent("Library/HTTPStorages"), "残留网络缓存".localized)
        ]
        for (root, subKind) in orphanRoots {
            if token.isCancelled { break }
            guard let children = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for child in children {
                if token.isCancelled { break }
                let stdPath = child.standardizedFileURL.path
                let name = child.lastPathComponent
                if claimedPaths.contains(stdPath) { continue }
                if Self.devOwnedLibraryCacheNames.contains(name) { continue }
                if CleanerSafetyGuard.excludedCacheNames.contains(name) { continue }
                guard CleanerSafetyGuard.isSafeToDelete(child),
                      CleanerRecognizer.shared.isOrphanedBundleDirectory(name: name) else { continue }

                let vals = try? child.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
                let isDir = vals?.isDirectory ?? false
                let lastActive = latestActivityDate(for: child, isDirectory: isDir, fm: fm)
                let daysIdle = idleDays(since: lastActive, now: now)
                // HTTPStorages 保存登录 Cookie/会话，至少闲置 30 天才视为已卸载残留；其余至少 14 天，防止误判活跃辅助工具
                let minOrphanIdleDays = (root.lastPathComponent == "HTTPStorages") ? 30 : 14
                guard daysIdle >= minOrphanIdleDays else { continue }
                let size: Int64 = isDir ? (directorySize(at: child, token: token) ?? 0) : Int64(vals?.fileSize ?? 0)
                guard size >= 32 * 1024 else { continue }

                claimedPaths.insert(stdPath)
                items.append(CleanerItem(
                    url: child,
                    name: name,
                    explanation: String(format: "原应用已卸载 · %@，可彻底清除无任何影响".localized, subKind),
                    size: size,
                    modified: lastActive,
                    category: .safeCoreJunk,
                    isDirectory: isDir,
                    safetyLevel: .safe,
                    detailTag: "原应用已卸载".localized,
                    appBundlePath: nil,
                    isOrphanedApp: true,
                    isActiveHotCache: false,
                    treeGroupID: CleanerSubGroupID.sysOrphans,
                    treeGroupTitle: "已卸载应用残留".localized,
                    treeGroupSymbol: "trash.slash",
                    treeGroupSortOrder: 1,
                    subGroupTitle: nil,
                    duplicateGroupID: nil,
                    isKeepRecommended: false,
                    duplicatePeers: [],
                    isSelected: true
                ))
            }
        }

        // 1.2 崩溃与诊断报告（100% 无用历史日志 → 核心默认勾选！）
        var crashRoots = [
            home.appendingPathComponent("Library/Logs/DiagnosticReports"),
            home.appendingPathComponent("Library/Logs/CrashReporter")
        ]
        if scope == .fullDisk { crashRoots.append(URL(fileURLWithPath: "/Library/Logs/DiagnosticReports")) }
        var crashSeen = Set<String>()
        for crashRoot in crashRoots {
            guard !token.isCancelled else { break }
            guard let children = try? fm.contentsOfDirectory(
                at: crashRoot,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for child in children {
                if token.isCancelled { break }
                let std = child.standardizedFileURL.path
                guard crashSeen.insert(std).inserted, CleanerSafetyGuard.isSafeToDelete(child) else { continue }
                if crashRoot.path.hasPrefix("/Library/"), !fm.isDeletableFile(atPath: std) { continue }
                let vals = try? child.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
                let isDir = vals?.isDirectory ?? false
                let size: Int64 = isDir ? (directorySize(at: child, token: token) ?? 0) : Int64(vals?.fileSize ?? 0)
                guard size > 0 else { continue }
                items.append(CleanerItem(
                    url: child,
                    name: child.lastPathComponent,
                    explanation: "历史应用崩溃或系统诊断日志（.ips / .crash），删除无任何影响".localized,
                    size: size,
                    modified: vals?.contentModificationDate ?? .distantPast,
                    category: .safeCoreJunk,
                    isDirectory: isDir,
                    safetyLevel: .safe,
                    detailTag: "崩溃报告".localized,
                    appBundlePath: nil,
                    isOrphanedApp: false,
                    isActiveHotCache: false,
                    treeGroupID: CleanerSubGroupID.sysCrashes,
                    treeGroupTitle: "崩溃与诊断报告".localized,
                    treeGroupSymbol: "exclamationmark.triangle",
                    treeGroupSortOrder: 2,
                    subGroupTitle: nil,
                    duplicateGroupID: nil,
                    isKeepRecommended: false,
                    duplicatePeers: [],
                    isSelected: true
                ))
            }
        }

        // 1.3 目录元数据残留（.DS_Store / AppleDouble）与过期空文件夹已由单趟并发遍历收集完毕

        // 1.4 区分「超 30 天未动过期缓存（默认勾选）」vs「近期活跃缓存（有用 · 默认不勾选保留加速）」（并发计算体积）
        let claimedPrefixes = claimedPaths.map { $0 + "/" }
        var cacheRoots = [home.appendingPathComponent("Library/Caches")]
        if scope == .fullDisk { cacheRoots.append(URL(fileURLWithPath: "/Library/Caches")) }

        var cacheJobs: [(url: URL, name: String, isDir: Bool, fileSize: Int64)] = []
        for cacheRoot in cacheRoots {
            guard !token.isCancelled else { break }
            reportPath(cacheRoot.path)
            guard let children = try? fm.contentsOfDirectory(
                at: cacheRoot,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for child in children {
                if token.isCancelled { break }
                let stdPath = child.standardizedFileURL.path
                let name = child.lastPathComponent
                if claimedPaths.contains(stdPath) { continue }
                if claimedPaths.contains(where: { $0.hasPrefix(stdPath + "/") }) { continue }
                if claimedPrefixes.contains(where: { stdPath.hasPrefix($0) }) { continue }
                if Self.devOwnedLibraryCacheNames.contains(name) { continue }
                if CleanerSafetyGuard.excludedCacheNames.contains(name) { continue }
                if name.hasPrefix("com.apple.nsurlsession") || name.hasPrefix("com.apple.bird") { continue }
                guard CleanerSafetyGuard.isSafeToDelete(child) else { continue }
                if cacheRoot.path.hasPrefix("/Library/"), !fm.isDeletableFile(atPath: stdPath) { continue }
                let vals = try? child.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                cacheJobs.append((child, name, vals?.isDirectory ?? false, Int64(vals?.fileSize ?? 0)))
            }
        }

        let coreLock = NSLock()
        runBoundedConcurrent(cacheJobs, token: token) { job in
            reportPath(job.url.path)
            let size: Int64 = job.isDir ? (self.directorySize(at: job.url, token: token) ?? 0) : job.fileSize
            guard size > 0 else { return }
            let localFM = FileManager()
            let lastActive = self.latestActivityDate(for: job.url, isDirectory: job.isDir, fm: localFM)
            let daysIdle = self.idleDays(since: lastActive, now: now)
            let isCold = Double(daysIdle) >= Self.coldCacheMinAgeDays
            let rec = CleanerRecognizer.shared.recognizeLibraryEntry(name: job.name, url: job.url, isLog: false)

            let tag: String
            let explain: String
            if isCold {
                tag = String(format: "已 %d 天未用".localized, daysIdle)
                explain = String(format: "%@（已闲置 %d 天，可安心清理）".localized, rec.explanation, daysIdle)
            } else {
                tag = "近期活跃 · 保留加速".localized
                explain = String(format: "%@（近 30 天内有读写，保留可保持软件流畅）".localized, rec.explanation)
            }
            let item = CleanerItem(
                url: job.url,
                name: rec.displayName,
                explanation: explain,
                size: size,
                modified: lastActive,
                category: .safeCoreJunk,
                isDirectory: job.isDir,
                safetyLevel: isCold ? .safe : .review,
                detailTag: tag,
                appBundlePath: rec.appBundlePath,
                isOrphanedApp: false,
                isActiveHotCache: !isCold,
                treeGroupID: isCold ? CleanerSubGroupID.sysColdCaches : CleanerSubGroupID.sysHotCaches,
                treeGroupTitle: isCold ? "过期冷缓存 (超30天)".localized : "近期活跃缓存 (保留加速)".localized,
                treeGroupSymbol: isCold ? "clock" : "bolt.fill",
                treeGroupSortOrder: isCold ? 3 : 6,
                subGroupTitle: nil,
                duplicateGroupID: nil,
                isKeepRecommended: false,
                duplicatePeers: [],
                isSelected: isCold
            )
            coreLock.lock()
            items.append(item)
            coreLock.unlock()
        }

        // 1.5 历史运行日志（超 30 天默认勾选，近期日志默认不勾选，并发计算体积）
        var logRoots = [home.appendingPathComponent("Library/Logs")]
        if scope == .fullDisk { logRoots.append(URL(fileURLWithPath: "/Library/Logs")) }
        var logJobs: [(url: URL, name: String, isDir: Bool, fileSize: Int64)] = []
        for logRoot in logRoots {
            guard !token.isCancelled else { break }
            reportPath(logRoot.path)
            guard let children = try? fm.contentsOfDirectory(
                at: logRoot,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for child in children {
                if token.isCancelled { break }
                let name = child.lastPathComponent
                if name == "DiagnosticReports" || name == "CrashReporter" { continue }
                let std = child.standardizedFileURL.path
                if claimedPaths.contains(std) { continue }
                guard CleanerSafetyGuard.isSafeToDelete(child) else { continue }
                if logRoot.path.hasPrefix("/Library/"), !fm.isDeletableFile(atPath: std) { continue }
                let vals = try? child.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                logJobs.append((child, name, vals?.isDirectory ?? false, Int64(vals?.fileSize ?? 0)))
            }
        }

        runBoundedConcurrent(logJobs, token: token) { job in
            let size: Int64 = job.isDir ? (self.directorySize(at: job.url, token: token) ?? 0) : job.fileSize
            guard size > 0 else { return }
            let localFM = FileManager()
            let lastActive = self.latestActivityDate(for: job.url, isDirectory: job.isDir, fm: localFM)
            let daysIdle = self.idleDays(since: lastActive, now: now)
            let isCold = Double(daysIdle) >= Self.coldCacheMinAgeDays
            let rec = CleanerRecognizer.shared.recognizeLibraryEntry(name: job.name, url: job.url, isLog: true)
            let item = CleanerItem(
                url: job.url,
                name: rec.displayName,
                explanation: rec.explanation,
                size: size,
                modified: lastActive,
                category: .safeCoreJunk,
                isDirectory: job.isDir,
                safetyLevel: .safe,
                detailTag: isCold ? String(format: "已 %d 天未用".localized, daysIdle) : "近期日志".localized,
                appBundlePath: rec.appBundlePath,
                isOrphanedApp: false,
                isActiveHotCache: !isCold,
                treeGroupID: CleanerSubGroupID.sysOldLogs,
                treeGroupTitle: "历史运行日志".localized,
                treeGroupSymbol: "doc.text",
                treeGroupSortOrder: 5,
                subGroupTitle: nil,
                duplicateGroupID: nil,
                isKeepRecommended: false,
                duplicatePeers: [],
                isSelected: isCold
            )
            coreLock.lock()
            items.append(item)
            coreLock.unlock()
        }

        items.sort { $0.size > $1.size }
        return CleanerCategoryResult(category: .safeCoreJunk, items: items, permissionHint: nil)
    }

    // MARK: 2. 久未使用的独立软件（/Applications & ~/Applications 超 90 天未打开的第三方 .app）

    private func scanUnusedStandaloneApps(token: CleanerCancellationToken,
                                          reportPath: @escaping (String) -> Void) -> CleanerCategoryResult {
        let fm = FileManager()
        let home = fm.homeDirectoryForCurrentUser
        let appDirs = [
            URL(fileURLWithPath: "/Applications"),
            home.appendingPathComponent("Applications")
        ]
        let runningPaths = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.standardizedFileURL.path })
        let now = Date()
        var items: [CleanerItem] = []
        var seen = Set<String>()

        var unusedCandidates: [(url: URL, stdPath: String, tag: String, explain: String, mod: Date)] = []

        for dir in appDirs {
            guard !token.isCancelled else { break }
            reportPath(dir.path)
            guard let children = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .creationDateKey, .addedToDirectoryDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for appURL in children {
                if token.isCancelled { break }
                guard appURL.pathExtension.lowercased() == "app" else { continue }
                let stdPath = appURL.standardizedFileURL.path
                guard seen.insert(stdPath).inserted else { continue }
                guard CleanerSafetyGuard.isSafeToDelete(appURL) else { continue }
                guard !runningPaths.contains(stdPath) else { continue }
                guard fm.isDeletableFile(atPath: stdPath) else { continue }

                // 排除 Apple 原生软件（com.apple.*），仅展示第三方独立软件
                if let bundle = Bundle(url: appURL),
                   let bid = bundle.bundleIdentifier,
                   bid.hasPrefix("com.apple.") {
                    continue
                }

                // 优先用 Spotlight 的 kMDItemLastUsedDate（与访达「上次打开时间」完全一致）
                var lastOpenedDate: Date?
                if let mdItem = MDItemCreateWithURL(kCFAllocatorDefault, appURL as CFURL),
                   let used = MDItemCopyAttribute(mdItem, kMDItemLastUsedDate) as? Date {
                    lastOpenedDate = used
                }

                let vals = try? appURL.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey, .addedToDirectoryDateKey])
                let installRef = [vals?.addedToDirectoryDate, vals?.contentModificationDate, vals?.creationDate].compactMap { $0 }.max() ?? now

                let daysUnused: Int
                let tag: String
                let explain: String
                if let opened = lastOpenedDate {
                    daysUnused = idleDays(since: opened, now: now)
                    guard Double(daysUnused) >= Self.unusedAppMinAgeDays else { continue }
                    tag = String(format: "已 %d 天未打开".localized, daysUnused)
                    explain = String(format: "独立第三方软件 · 距上次打开已超过 %d 天，不用时可安全移到废纸篓".localized, daysUnused)
                } else {
                    daysUnused = idleDays(since: installRef, now: now)
                    guard Double(daysUnused) >= Self.unusedAppMinAgeDays else { continue }
                    tag = String(format: "闲置超 %d 天".localized, daysUnused)
                    explain = String(format: "独立第三方软件 · 安装超过 %d 天且无近期打开记录（请确认是否仍需保留）".localized, daysUnused)
                }
                unusedCandidates.append((appURL, stdPath, tag, explain, lastOpenedDate ?? installRef))
            }
        }

        let itemLock = NSLock()
        runBoundedConcurrent(unusedCandidates, token: token) { cand in
            reportPath(cand.stdPath)
            let size = BundleSizeCache.shared.size(for: cand.url)
                ?? self.directorySize(at: cand.url, token: token)
                ?? 0
            BundleSizeCache.shared.set(size: size, for: cand.url)
            guard size >= Self.unusedAppMinBytes else { return }
            let displayName = FileManager().displayName(atPath: cand.stdPath)
            let cleanTitle = displayName.hasSuffix(".app") ? String(displayName.dropLast(4)) : displayName
            let item = CleanerItem(
                url: cand.url,
                name: cleanTitle,
                explanation: cand.explain,
                size: size,
                modified: cand.mod,
                category: .unusedApps,
                isDirectory: true,
                safetyLevel: .review,
                detailTag: cand.tag,
                appBundlePath: cand.stdPath,
                isOrphanedApp: false,
                isActiveHotCache: false,
                treeGroupID: nil,
                treeGroupTitle: nil,
                treeGroupSymbol: nil,
                treeGroupSortOrder: 0,
                subGroupTitle: nil,
                duplicateGroupID: nil,
                isKeepRecommended: false,
                duplicatePeers: [],
                isSelected: false
            )
            itemLock.lock()
            items.append(item)
            itemLock.unlock()
        }

        items.sort { $0.size > $1.size }
        return CleanerCategoryResult(category: .unusedApps, items: items, permissionHint: nil)
    }

    // MARK: 3. 应用缓存与附件（冷缓存默认勾选 · 近期活跃热缓存默认不勾保留加速 · 微信/QQ 附件仅供人工核对）

    private func scanAppData(claimedPaths: inout Set<String>,
                             token: CleanerCancellationToken,
                             reportPath: @escaping (String) -> Void) -> CleanerCategoryResult {
        let fm = FileManager()
        let home = fm.homeDirectoryForCurrentUser
        let now = Date()
        var items: [CleanerItem] = []

        for profile in Self.appProfiles {
            if token.isCancelled { break }
            let appInfo = profile.bundleID.flatMap { CleanerRecognizer.shared.lookupInstalledApp(bundleID: $0) }
            let appTitle = profile.appTitle.localized

            for rule in profile.rules {
                if token.isCancelled { break }
                for rel in rule.relativePaths {
                    if token.isCancelled { break }
                    let baseTarget = home.appendingPathComponent(rel).standardizedFileURL
                    guard fm.fileExists(atPath: baseTarget.path) else { continue }

                    let isContainerRoot = rel.hasSuffix("/Data/Library/Caches") || rel.hasSuffix("/Data/Caches")
                    let shouldExpand = rule.expandChildren || isContainerRoot
                    let targets: [URL]
                    if shouldExpand {
                        targets = (try? fm.contentsOfDirectory(
                            at: baseTarget,
                            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                            options: [.skipsHiddenFiles]
                        )) ?? []
                    } else {
                        targets = [baseTarget]
                    }

                    for rawTarget in targets {
                        if token.isCancelled { break }
                        let target = rawTarget.standardizedFileURL
                        let stdPath = target.path
                        guard CleanerSafetyGuard.isSafeToDelete(target),
                              claimedPaths.insert(stdPath).inserted else { continue }

                        reportPath(stdPath)
                        let vals = try? target.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
                        let isDir = vals?.isDirectory ?? true
                        let size: Int64 = isDir ? (directorySize(at: target, token: token) ?? 0) : Int64(vals?.fileSize ?? 0)
                        guard size >= 64 * 1024 else { continue }

                        let lastActive = latestActivityDate(for: target, isDirectory: isDir, fm: fm)
                        let daysIdle = idleDays(since: lastActive, now: now)
                        let isCold = Double(daysIdle) >= Self.coldCacheMinAgeDays

                        let isSelected: Bool
                        let safety: CleanerSafetyLevel
                        let tag: String
                        let explain: String
                        let isHot: Bool

                        if rule.isCache {
                            if isCold {
                                isSelected = true
                                safety = .safe
                                tag = String(format: "已 %d 天未用".localized, daysIdle)
                                explain = String(format: "%@（已闲置 %d 天，可安心清理）".localized, rule.explanation.localized, daysIdle)
                                isHot = false
                            } else {
                                isSelected = false
                                safety = .review
                                tag = "近期活跃 · 保留加速".localized
                                explain = String(format: "%@（近 30 天内正在使用，保留可加快加载）".localized, rule.explanation.localized)
                                isHot = true
                            }
                        } else {
                            isSelected = false
                            safety = .review
                            tag = CleanerSafetyLevel.review.badgeTitle
                            explain = rule.explanation.localized
                            isHot = false
                        }

                        let displayName = shouldExpand ? target.lastPathComponent : "\(appTitle) · \(rule.subGroupTitle.localized)"
                        items.append(CleanerItem(
                            url: target,
                            name: displayName,
                            explanation: explain,
                            size: size,
                            modified: lastActive,
                            category: .appData,
                            isDirectory: isDir,
                            safetyLevel: safety,
                            detailTag: tag,
                            appBundlePath: appInfo?.path,
                            isOrphanedApp: false,
                            isActiveHotCache: isHot,
                            treeGroupID: profile.id,
                            treeGroupTitle: appTitle,
                            treeGroupSymbol: "square.grid.2x2",
                            treeGroupSortOrder: 0,
                            subGroupTitle: rule.subGroupTitle.localized,
                            duplicateGroupID: nil,
                            isKeepRecommended: false,
                            duplicatePeers: [],
                            isSelected: isSelected
                        ))
                    }
                }
            }
        }

        if !token.isCancelled {
            items.append(contentsOf: scanWeChatUserAttachments(fm: fm, home: home, claimed: &claimedPaths, token: token, reportPath: reportPath))
            items.append(contentsOf: scanQQUserAttachments(fm: fm, home: home, claimed: &claimedPaths, token: token, reportPath: reportPath))
        }

        items.sort { $0.size > $1.size }
        return CleanerCategoryResult(category: .appData, items: items, permissionHint: nil)
    }

    private func scanWeChatUserAttachments(fm: FileManager,
                                           home: URL,
                                           claimed: inout Set<String>,
                                           token: CleanerCancellationToken,
                                           reportPath: @escaping (String) -> Void) -> [CleanerItem] {
        var found: [CleanerItem] = []
        let appInfo = CleanerRecognizer.shared.lookupInstalledApp(bundleID: "com.tencent.xinWeChat")
        let wechatTitle = "微信".localized
        var attachmentBuckets: [(URL, String, String)] = []

        let v3Root = home.appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data/Library/Application Support/com.tencent.xinWeChat")
        if let versions = try? fm.contentsOfDirectory(at: v3Root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for verDir in versions {
                if token.isCancelled { break }
                guard let accounts = try? fm.contentsOfDirectory(at: verDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { continue }
                for accDir in accounts {
                    let msgTemp = accDir.appendingPathComponent("Message/MessageTemp")
                    guard let chatDirs = try? fm.contentsOfDirectory(at: msgTemp, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { continue }
                    for chatDir in chatDirs {
                        if token.isCancelled { break }
                        for (sub, groupTitle, explain) in [
                            ("File", "接收的文件", "微信聊天中接收的文档与附件（请人工核对）"),
                            ("OpenData", "接收的文件", "微信聊天打开过的文档缓存（请人工核对）"),
                            ("Video", "聊天视频", "微信聊天下载过的视频文件（请人工核对）"),
                            ("Image", "聊天图片缓存", "微信聊天下载的图片缓存（请人工核对）")
                        ] {
                            let target = chatDir.appendingPathComponent(sub)
                            if fm.fileExists(atPath: target.path) {
                                attachmentBuckets.append((target, groupTitle.localized, explain.localized))
                            }
                        }
                    }
                }
            }
        }

        let v4Root = home.appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files")
        if let accounts = try? fm.contentsOfDirectory(at: v4Root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for accDir in accounts {
                if token.isCancelled { break }
                for (sub, groupTitle, explain) in [
                    ("msg/file", "接收的文件", "微信聊天中接收的文档与附件（请人工核对）"),
                    ("msg/attach", "接收的文件", "微信聊天附件（请人工核对）"),
                    ("msg/video", "聊天视频", "微信聊天下载过的视频文件（请人工核对）")
                ] {
                    let target = accDir.appendingPathComponent(sub)
                    if fm.fileExists(atPath: target.path) {
                        attachmentBuckets.append((target, groupTitle.localized, explain.localized))
                    }
                }
            }
        }

        let now = Date()
        let lock = NSLock()
        var candidates: [(url: URL, size: Int64, mod: Date, subGroup: String, explain: String)] = []
        runBoundedConcurrent(attachmentBuckets, token: token) { bucket in
            let (dir, subGroup, explain) = bucket
            reportPath(dir.path)
            let localFM = FileManager()
            guard let enumerator = localFM.enumerator(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { return }
            let bucketDeadline = CFAbsoluteTimeGetCurrent() + 4.0
            var visited = 0
            var localCandidates: [(url: URL, size: Int64, mod: Date, subGroup: String, explain: String)] = []
            for case let fileURL as URL in enumerator {
                if token.isCancelled { break }
                visited += 1
                if visited >= 20_000 || (visited & 255 == 0 && CFAbsoluteTimeGetCurrent() >= bucketDeadline) { break }
                let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
                guard vals?.isRegularFile == true else { continue }
                let size = Int64(vals?.fileSize ?? 0)
                guard size >= 1024 * 1024 else { continue }
                guard CleanerSafetyGuard.isSafeToDelete(fileURL) else { continue }
                localCandidates.append((fileURL, size, vals?.contentModificationDate ?? .distantPast, subGroup, explain))
            }
            if !localCandidates.isEmpty {
                lock.lock()
                candidates.append(contentsOf: localCandidates)
                lock.unlock()
            }
        }

        candidates.sort { $0.size > $1.size }
        for entry in candidates.prefix(80) {
            let std = entry.url.standardizedFileURL.path
            guard claimed.insert(std).inserted else { continue }
            let days = idleDays(since: entry.mod, now: now)
            let tag = days >= 30 ? String(format: "%d 天未动".localized, days) : CleanerSafetyLevel.review.badgeTitle
            found.append(CleanerItem(
                url: entry.url,
                name: entry.url.lastPathComponent,
                explanation: entry.explain,
                size: entry.size,
                modified: entry.mod,
                category: .appData,
                isDirectory: false,
                safetyLevel: .review,
                detailTag: tag,
                appBundlePath: appInfo?.path,
                isOrphanedApp: false,
                isActiveHotCache: false,
                treeGroupID: "wechat",
                treeGroupTitle: wechatTitle,
                treeGroupSymbol: "square.grid.2x2",
                treeGroupSortOrder: 0,
                subGroupTitle: entry.subGroup,
                duplicateGroupID: nil,
                isKeepRecommended: false,
                duplicatePeers: [],
                isSelected: false
            ))
        }
        return found
    }

    private func scanQQUserAttachments(fm: FileManager,
                                       home: URL,
                                       claimed: inout Set<String>,
                                       token: CleanerCancellationToken,
                                       reportPath: (String) -> Void) -> [CleanerItem] {
        var found: [CleanerItem] = []
        let appInfo = CleanerRecognizer.shared.lookupInstalledApp(bundleID: "com.tencent.qq")
        let qqRoot = home.appendingPathComponent("Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ")
        guard let accounts = try? fm.contentsOfDirectory(at: qqRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return []
        }

        let now = Date()
        var candidates: [(url: URL, size: Int64, mod: Date, subGroup: String, explain: String)] = []
        for acc in accounts {
            if token.isCancelled { break }
            for (rel, subGroup, explain) in [
                ("nt_qq/nt_data/File", "接收的文件", "QQ 聊天接收的文档与附件（请人工核对）"),
                ("nt_qq/nt_data/Video", "聊天视频", "QQ 聊天下载的视频文件（请人工核对）")
            ] {
                let dir = acc.appendingPathComponent(rel)
                guard fm.fileExists(atPath: dir.path) else { continue }
                reportPath(dir.path)
                guard let enumerator = fm.enumerator(
                    at: dir,
                    includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }
                for case let fileURL as URL in enumerator {
                    if token.isCancelled { break }
                    let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
                    guard vals?.isRegularFile == true else { continue }
                    let size = Int64(vals?.fileSize ?? 0)
                    guard size >= 1024 * 1024 else { continue }
                    guard CleanerSafetyGuard.isSafeToDelete(fileURL) else { continue }
                    candidates.append((fileURL, size, vals?.contentModificationDate ?? .distantPast, subGroup.localized, explain.localized))
                }
            }
        }

        candidates.sort { $0.size > $1.size }
        for entry in candidates.prefix(50) {
            let std = entry.url.standardizedFileURL.path
            guard claimed.insert(std).inserted else { continue }
            let days = idleDays(since: entry.mod, now: now)
            let tag = days >= 30 ? String(format: "%d 天未动".localized, days) : CleanerSafetyLevel.review.badgeTitle
            found.append(CleanerItem(
                url: entry.url,
                name: entry.url.lastPathComponent,
                explanation: entry.explain,
                size: entry.size,
                modified: entry.mod,
                category: .appData,
                isDirectory: false,
                safetyLevel: .review,
                detailTag: tag,
                appBundlePath: appInfo?.path,
                isOrphanedApp: false,
                isActiveHotCache: false,
                treeGroupID: "qq",
                treeGroupTitle: "QQ",
                treeGroupSymbol: "square.grid.2x2",
                treeGroupSortOrder: 0,
                subGroupTitle: entry.subGroup,
                duplicateGroupID: nil,
                isKeepRecommended: false,
                duplicatePeers: [],
                isSelected: false
            ))
        }
        return found
    }

    // MARK: 4. 开发者与包管理（标注闲置天数，帮你区分近期项目与久未动缓存）

    private func scanGlobalDevCaches(token: CleanerCancellationToken,
                                     reportPath: @escaping (String) -> Void) -> (items: [CleanerItem], claimed: Set<String>) {
        let fm = FileManager()
        let home = fm.homeDirectoryForCurrentUser
        let now = Date()
        var items: [CleanerItem] = []
        var claimed = Set<String>()
        var jobs: [(url: URL, title: String, spec: GlobalDevCacheSpec, appPath: String?, minBytes: Int64)] = []

        for spec in Self.globalDevCacheSpecs {
            if token.isCancelled { break }
            let target = home.appendingPathComponent(spec.relativePath).standardizedFileURL
            guard fm.fileExists(atPath: target.path) else { continue }
            let appInfo = spec.bundleID.flatMap { CleanerRecognizer.shared.lookupInstalledApp(bundleID: $0) }
            let minBytes: Int64 = spec.expandChildren ? (256 * 1024) : (512 * 1024)

            if spec.expandChildren {
                let kids = (try? fm.contentsOfDirectory(
                    at: target,
                    includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                    options: [.skipsHiddenFiles]
                )) ?? []
                for kid in kids where CleanerSafetyGuard.isSafeToDelete(kid) {
                    let std = kid.standardizedFileURL.path
                    if claimed.insert(std).inserted {
                        jobs.append((kid, "\(spec.name.localized) · \(kid.lastPathComponent)", spec, appInfo?.path, minBytes))
                    }
                }
            } else if CleanerSafetyGuard.isSafeToDelete(target) {
                let std = target.standardizedFileURL.path
                if claimed.insert(std).inserted {
                    jobs.append((target, spec.name.localized, spec, appInfo?.path, minBytes))
                }
            }
        }

        let lock = NSLock()
        runBoundedConcurrent(jobs, token: token) { job in
            reportPath(job.url.path)
            let size = self.directorySize(at: job.url, token: token) ?? 0
            guard size >= job.minBytes else { return }
            let localFM = FileManager()
            let lastActive = self.latestActivityDate(for: job.url, isDirectory: true, fm: localFM)
            let days = self.idleDays(since: lastActive, now: now)
            let isCold = Double(days) >= Self.coldCacheMinAgeDays
            let tag = isCold ? String(format: "已 %d 天未动".localized, days) : "近期活跃".localized
            let item = CleanerItem(
                url: job.url,
                name: job.title,
                explanation: job.spec.explanation.localized,
                size: size,
                modified: lastActive,
                category: .devJunk,
                isDirectory: true,
                safetyLevel: .rebuildable,
                detailTag: tag,
                appBundlePath: job.appPath,
                isOrphanedApp: false,
                isActiveHotCache: !isCold,
                treeGroupID: job.spec.treeGroupID,
                treeGroupTitle: job.spec.treeGroupTitle.localized,
                treeGroupSymbol: job.spec.treeGroupSymbol,
                treeGroupSortOrder: job.spec.treeOrder,
                subGroupTitle: nil,
                duplicateGroupID: nil,
                isKeepRecommended: false,
                duplicatePeers: [],
                isSelected: false
            )
            lock.lock()
            items.append(item)
            lock.unlock()
        }

        return (items, claimed)
    }

    func finalizeProjectDevDirs(globalItems: [CleanerItem],
                                        globalClaimed: Set<String>,
                                        projectDirs: [(url: URL, name: String)],
                                        token: CleanerCancellationToken,
                                        reportPath: @escaping (String) -> Void) -> CleanerCategoryResult {
        let now = Date()
        var items = globalItems
        let filtered = projectDirs.filter { !globalClaimed.contains($0.url.standardizedFileURL.path) }
        let lock = NSLock()

        runBoundedConcurrent(filtered, token: token) { entry in
            reportPath(entry.url.path)
            let size = self.directorySize(at: entry.url, token: token) ?? 0
            guard size >= 1024 * 1024 else { return }
            let localFM = FileManager()
            let lastActive = self.latestActivityDate(for: entry.url, isDirectory: true, fm: localFM)
            let days = self.idleDays(since: lastActive, now: now)
            let isCold = Double(days) >= Self.coldCacheMinAgeDays
            let parentName = entry.url.deletingLastPathComponent().lastPathComponent
            let rec = CleanerRecognizer.shared.recognizeProjectDevDir(dirName: entry.name, parentName: parentName)
            let item = CleanerItem(
                url: entry.url,
                name: rec.displayName,
                explanation: rec.explanation,
                size: size,
                modified: lastActive,
                category: .devJunk,
                isDirectory: true,
                safetyLevel: .rebuildable,
                detailTag: isCold ? String(format: "已 %d 天未动".localized, days) : "近期活跃".localized,
                appBundlePath: nil,
                isOrphanedApp: false,
                isActiveHotCache: !isCold,
                treeGroupID: CleanerSubGroupID.devProjects,
                treeGroupTitle: "项目构建产物".localized,
                treeGroupSymbol: "wrench.and.screwdriver",
                treeGroupSortOrder: 6,
                subGroupTitle: nil,
                duplicateGroupID: nil,
                isKeepRecommended: false,
                duplicatePeers: [],
                isSelected: false
            )
            lock.lock()
            items.append(item)
            lock.unlock()
        }

        items.sort { $0.size > $1.size }
        return CleanerCategoryResult(category: .devJunk, items: items, permissionHint: nil)
    }

    // MARK: 5. 安装包、备份与下载（未完成下载碎片默认勾选；其余默认不勾选）

    private func scanPackagesAndBackups(isFolderOnlyScope: Bool,
                                        in roots: [URL],
                                        token: CleanerCancellationToken,
                                        reportPath: (String) -> Void) -> CleanerCategoryResult {
        let fm = FileManager()
        let home = fm.homeDirectoryForCurrentUser
        var items: [CleanerItem] = []
        let now = Date()
        let installerCutoff = now.addingTimeInterval(-Self.oldInstallerMinAgeDays * 86400)
        let archiveCutoff = now.addingTimeInterval(-Self.oldArchiveMinAgeDays * 86400)
        let incompleteCutoff = now.addingTimeInterval(-86400)

        let quickDirs: [(URL, String)] = isFolderOnlyScope
            ? roots.map { ($0, $0.lastPathComponent) }
            : [
                (home.appendingPathComponent("Downloads"), "下载".localized),
                (home.appendingPathComponent("Desktop"), "桌面".localized)
            ]
        var seenPaths = Set<String>()
        for (dir, label) in quickDirs {
            guard !token.isCancelled else { break }
            reportPath(dir.path)
            guard let children = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for child in children {
                if token.isCancelled { break }
                guard CleanerSafetyGuard.isSafeToDelete(child) else { continue }
                let ext = child.pathExtension.lowercased()
                let vals = try? child.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
                let isDir = vals?.isDirectory ?? false
                let mod = vals?.contentModificationDate ?? now
                let days = max(1, idleDays(since: mod, now: now))

                if Self.incompleteDownloadExtensions.contains(ext) && mod <= incompleteCutoff {
                    let size: Int64 = isDir ? (directorySize(at: child, token: token) ?? 0) : Int64(vals?.fileSize ?? 0)
                    guard seenPaths.insert(child.standardizedFileURL.path).inserted else { continue }
                    items.append(CleanerItem(
                        url: child,
                        name: child.lastPathComponent,
                        explanation: "浏览器或下载器中断遗留的未完成临时文件（超过 24 小时未更新）".localized,
                        size: size,
                        modified: mod,
                        category: .packagesAndBackups,
                        isDirectory: isDir,
                        safetyLevel: .safe,
                        detailTag: String(format: "%@ · %d 天前".localized, label, days),
                        appBundlePath: nil,
                        isOrphanedApp: false,
                        isActiveHotCache: false,
                        treeGroupID: CleanerSubGroupID.pkgIncomplete,
                        treeGroupTitle: "未完成下载碎片".localized,
                        treeGroupSymbol: "arrow.down.circle",
                        treeGroupSortOrder: 1,
                        subGroupTitle: nil,
                        duplicateGroupID: nil,
                        isKeepRecommended: false,
                        duplicatePeers: [],
                        isSelected: true
                    ))
                    continue
                }

                guard vals?.isRegularFile == true else { continue }
                let size = Int64(vals?.fileSize ?? 0)
                guard size > 0 else { continue }

                if Self.oldInstallerExtensions.contains(ext) && mod <= installerCutoff {
                    guard seenPaths.insert(child.standardizedFileURL.path).inserted else { continue }
                    let explain = CleanerRecognizer.shared.fileTypeExplanation(for: child, isDirectory: false)
                    items.append(CleanerItem(
                        url: child,
                        name: child.lastPathComponent,
                        explanation: explain,
                        size: size,
                        modified: mod,
                        category: .packagesAndBackups,
                        isDirectory: false,
                        safetyLevel: .review,
                        detailTag: String(format: "%@ · %d 天前".localized, label, days),
                        appBundlePath: nil,
                        isOrphanedApp: false,
                        isActiveHotCache: false,
                        treeGroupID: CleanerSubGroupID.pkgInstallers,
                        treeGroupTitle: "旧安装包镜像".localized,
                        treeGroupSymbol: "opticaldisc",
                        treeGroupSortOrder: 2,
                        subGroupTitle: nil,
                        duplicateGroupID: nil,
                        isKeepRecommended: false,
                        duplicatePeers: [],
                        isSelected: false
                    ))
                } else if Self.oldArchiveExtensions.contains(ext) && mod <= archiveCutoff && size >= Self.oldArchiveMinBytes {
                    guard seenPaths.insert(child.standardizedFileURL.path).inserted else { continue }
                    let explain = CleanerRecognizer.shared.fileTypeExplanation(for: child, isDirectory: false)
                    items.append(CleanerItem(
                        url: child,
                        name: child.lastPathComponent,
                        explanation: String(format: "%@（已静置超过 30 天，若已解压可移除）".localized, explain),
                        size: size,
                        modified: mod,
                        category: .packagesAndBackups,
                        isDirectory: false,
                        safetyLevel: .review,
                        detailTag: String(format: "%@ · %d 天前".localized, label, days),
                        appBundlePath: nil,
                        isOrphanedApp: false,
                        isActiveHotCache: false,
                        treeGroupID: CleanerSubGroupID.pkgArchives,
                        treeGroupTitle: "历史过期压缩包".localized,
                        treeGroupSymbol: "doc.zipper",
                        treeGroupSortOrder: 3,
                        subGroupTitle: nil,
                        duplicateGroupID: nil,
                        isKeepRecommended: false,
                        duplicatePeers: [],
                        isSelected: false
                    ))
                }
            }
        }

        let backupSpecs: [(rel: String, label: String, explain: String, bundleID: String?)] = isFolderOnlyScope ? [] : [
            ("Library/Application Support/MobileSync/Backup", "iPhone / iPad 本地备份", "通过访达留下的设备整机备份（删除前请确认已有 iCloud 或新备份）", nil),
            ("Library/iTunes/iPhone Software Updates", "iPhone 固件安装包", "历史下载的 iOS 系统升级固件 (.ipsw)", nil),
            ("Library/iTunes/iPad Software Updates", "iPad 固件安装包", "历史下载的 iPadOS 系统升级固件 (.ipsw)", nil),
            ("Library/Developer/Xcode/Archives", "Xcode 历史打包归档", "历史打包导出的 .xcarchive 归档记录（体积较大）", "com.apple.dt.Xcode")
        ]
        for spec in backupSpecs {
            if token.isCancelled { break }
            let dir = home.appendingPathComponent(spec.rel)
            guard let children = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            let appInfo = spec.bundleID.flatMap { CleanerRecognizer.shared.lookupInstalledApp(bundleID: $0) }
            for child in children {
                if token.isCancelled { break }
                guard CleanerSafetyGuard.isSafeToDelete(child) else { continue }
                reportPath(child.path)
                let vals = try? child.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
                let isDir = vals?.isDirectory ?? true
                let size: Int64 = isDir ? (directorySize(at: child, token: token) ?? 0) : Int64(vals?.fileSize ?? 0)
                guard size >= 1024 * 1024 else { continue }
                let mod = vals?.contentModificationDate ?? .distantPast
                let days = idleDays(since: mod, now: now)
                items.append(CleanerItem(
                    url: child,
                    name: "\(spec.label.localized) · \(child.lastPathComponent)",
                    explanation: spec.explain.localized,
                    size: size,
                    modified: mod,
                    category: .packagesAndBackups,
                    isDirectory: isDir,
                    safetyLevel: .review,
                    detailTag: days >= 30 ? String(format: "%d 天未动".localized, days) : CleanerSafetyLevel.review.badgeTitle,
                    appBundlePath: appInfo?.path,
                    isOrphanedApp: false,
                    isActiveHotCache: false,
                    treeGroupID: CleanerSubGroupID.pkgBackups,
                    treeGroupTitle: "移动设备与归档备份".localized,
                    treeGroupSymbol: "iphone",
                    treeGroupSortOrder: 4,
                    subGroupTitle: nil,
                    duplicateGroupID: nil,
                    isKeepRecommended: false,
                    duplicatePeers: [],
                    isSelected: false
                ))
            }
        }

        // 若扫描的是其他当前目录，也检测其顶层的未完成下载碎片
        for root in roots where root.path != home.path {
            if token.isCancelled { break }
            guard let children = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for child in children {
                if token.isCancelled { break }
                let ext = child.pathExtension.lowercased()
                guard Self.incompleteDownloadExtensions.contains(ext),
                      CleanerSafetyGuard.isSafeToDelete(child),
                      seenPaths.insert(child.standardizedFileURL.path).inserted else { continue }
                let vals = try? child.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
                let mod = vals?.contentModificationDate ?? now
                guard mod <= incompleteCutoff else { continue }
                let isDir = vals?.isDirectory ?? false
                let size: Int64 = isDir ? (directorySize(at: child, token: token) ?? 0) : Int64(vals?.fileSize ?? 0)
                let days = max(1, idleDays(since: mod, now: now))
                items.append(CleanerItem(
                    url: child,
                    name: child.lastPathComponent,
                    explanation: "中断遗留的未完成下载临时文件（超过 24 小时未更新）".localized,
                    size: size,
                    modified: mod,
                    category: .packagesAndBackups,
                    isDirectory: isDir,
                    safetyLevel: .safe,
                    detailTag: String(format: "%d 天未动".localized, days),
                    appBundlePath: nil,
                    isOrphanedApp: false,
                    isActiveHotCache: false,
                    treeGroupID: CleanerSubGroupID.pkgIncomplete,
                    treeGroupTitle: "未完成下载碎片".localized,
                    treeGroupSymbol: "arrow.down.circle",
                    treeGroupSortOrder: 1,
                    subGroupTitle: nil,
                    duplicateGroupID: nil,
                    isKeepRecommended: false,
                    duplicatePeers: [],
                    isSelected: true
                ))
            }
        }

        items.sort { $0.size > $1.size }
        return CleanerCategoryResult(category: .packagesAndBackups, items: items, permissionHint: nil)
    }

    // MARK: 6. 陈年大文件与多级并发查重（Stage 1 大小 → Stage 2 三点 F_NOCACHE 抽样 → Stage 3 持久化缓存 + 并发 SHA-256）

    func finalizeLargeAndDuplicates(unified: UnifiedRootScanOutput,
                                            hashCache: CleanerScanCache,
                                            token: CleanerCancellationToken,
                                            reportPath: @escaping (String) -> Void) -> CleanerCategoryResult {
        if token.isCancelled {
            return CleanerCategoryResult(category: .largeAndDuplicates, items: [], permissionHint: nil)
        }
        let now = Date()
        var items: [CleanerItem] = []

        // 6.1 陈年大文件排首位（≥ 20 MB 且超过 180 天未动，Top 50）
        let staleCandidates = unified.staleCandidates.sorted { $0.1 > $1.1 }
        var stalePaths = Set<String>()
        for (url, size, mod) in staleCandidates.prefix(50) {
            stalePaths.insert(url.standardizedFileURL.path)
            let days = max(180, idleDays(since: mod, now: now))
            let ageTag = String(format: "%d 天未动".localized, days)
            let assessment = CleanerRecognizer.shared.assessLargeFile(url: url, ageTag: ageTag)
            items.append(CleanerItem(
                url: url,
                name: url.lastPathComponent,
                explanation: assessment.explanation,
                size: size,
                modified: mod,
                category: .largeAndDuplicates,
                isDirectory: false,
                safetyLevel: assessment.safety,
                detailTag: assessment.badge,
                appBundlePath: nil,
                isOrphanedApp: false,
                isActiveHotCache: false,
                treeGroupID: CleanerSubGroupID.ldStale,
                treeGroupTitle: "陈年大文件 (超半年未动)".localized,
                treeGroupSymbol: "clock.arrow.circlepath",
                treeGroupSortOrder: 1,
                subGroupTitle: nil,
                duplicateGroupID: nil,
                isKeepRecommended: false,
                duplicatePeers: [],
                isSelected: false
            ))
        }

        // 6.2 大文件雷达（Top 60，自动剔除已在「陈年大文件」中展示的文件避免双重统计）
        let largeCandidates = unified.largeCandidates
            .filter { !stalePaths.contains($0.0.standardizedFileURL.path) }
            .sorted { $0.1 > $1.1 }
        for (url, size, mod) in largeCandidates.prefix(60) {
            let days = idleDays(since: mod, now: now)
            let ageTag = days == 0 ? "今天修改".localized : String(format: "%d 天未动".localized, days)
            let assessment = CleanerRecognizer.shared.assessLargeFile(url: url, ageTag: ageTag)
            items.append(CleanerItem(
                url: url,
                name: url.lastPathComponent,
                explanation: assessment.explanation,
                size: size,
                modified: mod,
                category: .largeAndDuplicates,
                isDirectory: false,
                safetyLevel: assessment.safety,
                detailTag: assessment.badge,
                appBundlePath: nil,
                isOrphanedApp: false,
                isActiveHotCache: false,
                treeGroupID: CleanerSubGroupID.ldLarge,
                treeGroupTitle: "大文件雷达 (≥50 MB)".localized,
                treeGroupSymbol: "externaldrive.badge.exclamationmark",
                treeGroupSortOrder: 2,
                subGroupTitle: nil,
                duplicateGroupID: nil,
                isKeepRecommended: false,
                duplicatePeers: [],
                isSelected: false
            ))
        }

        // 6.3 Stage 1：筛选同大小候选桶
        let candidateSizes = unified.sizeBuckets.filter { $0.value.count >= 2 }.sorted { $0.key > $1.key }

        // Stage 2：多核并发三点快速抽样哈希（头 4KB + 中 4KB + 尾 4KB，绕过页缓存污染）
        var quickJobs: [(size: Int64, url: URL, mod: Date)] = []
        for (size, files) in candidateSizes {
            for (url, mod) in files {
                quickJobs.append((size, url, mod))
            }
        }
        let qLock = NSLock()
        var quickBucketsBySize: [Int64: [String: [(URL, Date)]]] = [:]
        runBoundedConcurrent(quickJobs, token: token) { job in
            if let qHash = self.quickSampleHash(url: job.url, fileSize: job.size) {
                qLock.lock()
                quickBucketsBySize[job.size, default: [:]][qHash, default: []].append((job.url, job.mod))
                qLock.unlock()
            }
        }

        // Stage 3：命中三点抽样的文件并发执行完整 SHA-256（优先命中 CleanerScanCache）
        var fullJobs: [(size: Int64, qHash: String, url: URL, mod: Date)] = []
        for (size, _) in candidateSizes {
            guard let qMap = quickBucketsBySize[size] else { continue }
            for (qHash, qFiles) in qMap where qFiles.count >= 2 {
                for (url, mod) in qFiles {
                    fullJobs.append((size, qHash, url, mod))
                }
            }
        }

        let fLock = NSLock()
        var fullBucketsBySize: [Int64: [String: [(URL, Date)]]] = [:]
        runBoundedConcurrent(fullJobs, token: token) { job in
            let stdPath = job.url.standardizedFileURL.path
            let digest: String?
            if let cached = hashCache.cachedHash(path: stdPath, size: job.size, mtime: job.mod) {
                digest = cached
            } else {
                reportPath(stdPath)
                let computed = self.fullSHA256Fast(url: job.url, token: token)
                if let computed {
                    hashCache.storeHash(computed, path: stdPath, size: job.size, mtime: job.mod)
                }
                digest = computed
            }
            if let digest {
                let bucketKey = "\(job.qHash)|\(digest)"
                fLock.lock()
                fullBucketsBySize[job.size, default: [:]][bucketKey, default: []].append((job.url, job.mod))
                fLock.unlock()
            }
        }

        var duplicateGroups: [(size: Int64, files: [(URL, Date)])] = []
        for (size, _) in candidateSizes {
            guard let fMap = fullBucketsBySize[size] else { continue }
            for (_, matched) in fMap where matched.count >= 2 {
                let ordered = matched.sorted { $0.1 > $1.1 }
                duplicateGroups.append((size: size, files: ordered))
                if duplicateGroups.count >= 40 { break }
            }
            if duplicateGroups.count >= 40 { break }
        }

        for (idx, group) in duplicateGroups.enumerated() {
            let groupNo = idx + 1
            let allPaths = group.files.map { ($0.0.path as NSString).abbreviatingWithTildeInPath }
            let isCautionGroup = group.files.contains {
                CleanerRecognizer.shared.assessLargeFile(url: $0.0, ageTag: "").safety == .caution
            }
            for (pos, entry) in group.files.enumerated() {
                let isKeep = (pos == 0)
                let peers = allPaths.enumerated().compactMap { $0.offset == pos ? nil : $0.element }
                let firstPeer = peers.first ?? ""
                let baseExplain: String
                if peers.count == 1 {
                    baseExplain = String(format: "与 %@ 完全相同".localized, firstPeer)
                } else {
                    baseExplain = String(format: "与 %@ 等 %d 处完全相同".localized, firstPeer, peers.count)
                }
                let explain = isCautionGroup
                    ? String(format: "%@（含代码仓库/数据库/虚拟机文件，慎删）".localized, baseExplain)
                    : baseExplain
                let safety: CleanerSafetyLevel = isCautionGroup ? .caution : .review
                let tag: String
                if isCautionGroup {
                    tag = isKeep ? "推荐保留 · 慎删".localized : "多余副本 · 慎删".localized
                } else {
                    tag = isKeep ? "推荐保留".localized : "多余副本".localized
                }
                items.append(CleanerItem(
                    url: entry.0,
                    name: entry.0.lastPathComponent,
                    explanation: explain,
                    size: group.size,
                    modified: entry.1,
                    category: .largeAndDuplicates,
                    isDirectory: false,
                    safetyLevel: safety,
                    detailTag: tag,
                    appBundlePath: nil,
                    isOrphanedApp: false,
                    isActiveHotCache: false,
                    treeGroupID: CleanerSubGroupID.ldDuplicates,
                    treeGroupTitle: "完全重复文件".localized,
                    treeGroupSymbol: "doc.on.doc",
                    treeGroupSortOrder: 3,
                    subGroupTitle: nil,
                    duplicateGroupID: groupNo,
                    isKeepRecommended: isKeep,
                    duplicatePeers: peers,
                    isSelected: false
                ))
            }
        }

        return CleanerCategoryResult(category: .largeAndDuplicates, items: items, permissionHint: nil)
    }

    // MARK: 7. 废纸篓

    private func scanTrash(token: CleanerCancellationToken,
                           reportPath: (String) -> Void) -> CleanerCategoryResult {
        let fm = FileManager()
        let trashURL = fm.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        reportPath(trashURL.path)
        do {
            let children = try fm.contentsOfDirectory(
                at: trashURL,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                options: []
            )
            var items: [CleanerItem] = []
            for child in children {
                if token.isCancelled { break }
                if child.lastPathComponent == ".DS_Store" { continue }
                guard CleanerSafetyGuard.isSafeToDelete(child) else { continue }
                let vals = try? child.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
                let isDir = vals?.isDirectory ?? false
                let modified = vals?.contentModificationDate ?? .distantPast
                let size: Int64 = isDir ? (directorySize(at: child, token: token) ?? 0) : Int64(vals?.fileSize ?? 0)
                let explain = CleanerRecognizer.shared.fileTypeExplanation(for: child, isDirectory: isDir)
                items.append(CleanerItem(
                    url: child,
                    name: child.lastPathComponent,
                    explanation: explain,
                    size: size,
                    modified: modified,
                    category: .trash,
                    isDirectory: isDir,
                    safetyLevel: .review,
                    detailTag: "废纸篓".localized,
                    appBundlePath: nil,
                    isOrphanedApp: false,
                    isActiveHotCache: false,
                    treeGroupID: nil,
                    treeGroupTitle: nil,
                    treeGroupSymbol: nil,
                    treeGroupSortOrder: 0,
                    subGroupTitle: nil,
                    duplicateGroupID: nil,
                    isKeepRecommended: false,
                    duplicatePeers: [],
                    isSelected: false
                ))
            }
            items.sort { $0.size > $1.size }
            return CleanerCategoryResult(category: .trash, items: items, permissionHint: nil)
        } catch {
            return CleanerCategoryResult(
                category: .trash,
                items: [],
                permissionHint: "读取废纸篓需要「完全磁盘访问权限」，可在「系统设置 → 隐私与安全性」授予 Maple 权限。".localized
            )
        }
    }

    // MARK: - 清理执行

    func executeClean(items: [CleanerItem],
                      mode: CleanerDeleteMode,
                      onProgress: @escaping (Double, String) -> Void,
                      onComplete: @escaping (CleanerExecutionSummary) -> Void) {
        workQueue.async {
            let fm = FileManager()
            var uniqueByPath: [String: CleanerItem] = [:]
            for item in items {
                let path = item.url.standardizedFileURL.path
                if let existing = uniqueByPath[path] {
                    if item.category == .trash && existing.category != .trash {
                        uniqueByPath[path] = item
                    }
                } else {
                    uniqueByPath[path] = item
                }
            }
            let sortedPaths = uniqueByPath.keys.sorted { $0.count < $1.count }
            var selectedDirPrefixes: [String] = []
            var dedupedItems: [CleanerItem] = []
            dedupedItems.reserveCapacity(sortedPaths.count)
            for path in sortedPaths {
                guard let item = uniqueByPath[path] else { continue }
                if selectedDirPrefixes.contains(where: { path.hasPrefix($0) }) {
                    continue
                }
                dedupedItems.append(item)
                if item.isDirectory {
                    selectedDirPrefixes.append(path.hasSuffix("/") ? path : path + "/")
                }
            }

            let total = max(1, dedupedItems.count)
            var deleted = 0
            var failed = 0
            var freed: Int64 = 0
            var failedSamples: [String] = []

            for (idx, item) in dedupedItems.enumerated() {
                let frac = Double(idx) / Double(total)
                DispatchQueue.main.async { onProgress(frac, item.name) }

                guard CleanerSafetyGuard.isSafeToDelete(item.url) else {
                    failed += 1
                    if failedSamples.count < 5 { failedSamples.append(item.name) }
                    continue
                }
                guard fm.fileExists(atPath: item.url.path) else { continue }

                do {
                    if mode == .permanent || item.category == .trash {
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

    // MARK: - 内部哈希与体积工具

    private func directorySize(at url: URL, token: CleanerCancellationToken) -> Int64? {
        BundleSizeCache.calculateCancellableDirectorySize(at: url) { token.isCancelled }
    }

    /// 三点快速抽样哈希（头 4KB + 中 4KB + 尾 4KB），使用 POSIX `pread` + `F_NOCACHE` 避免污染系统页缓存
    private func quickSampleHash(url: URL, fileSize: Int64) -> String? {
        let fd = Darwin.open(url.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)

        var hasher = SHA256()
        var buf = [UInt8](repeating: 0, count: 4096)
        let offsets: [off_t]
        if fileSize > 16384 {
            offsets = [0, off_t((fileSize - 4096) / 2), off_t(fileSize - 4096)]
        } else if fileSize > 8192 {
            offsets = [0, off_t(fileSize - 4096)]
        } else {
            offsets = [0]
        }

        var readAny = false
        for offset in offsets {
            let n = buf.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return pread(fd, base, 4096, offset)
            }
            if n > 0 {
                readAny = true
                buf.withUnsafeBytes { raw in
                    if let base = raw.baseAddress {
                        hasher.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: n))
                    }
                }
            } else if n < 0 {
                return nil
            }
        }
        guard readAny else { return nil }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 流式完整 SHA-256（POSIX `read` + `F_NOCACHE` + 256KB 复用缓冲区）
    private func fullSHA256Fast(url: URL, token: CleanerCancellationToken) -> String? {
        let fd = Darwin.open(url.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)

        var hasher = SHA256()
        let chunkSize = 256 * 1024
        var buf = [UInt8](repeating: 0, count: chunkSize)
        while true {
            if token.isCancelled { return nil }
            let n = buf.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(fd, base, chunkSize)
            }
            if n == 0 { break }
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            buf.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    hasher.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: n))
                }
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
