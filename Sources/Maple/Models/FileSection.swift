import AppKit
import UniformTypeIdentifiers

/// 列表视图可显示的列（名称列恒显，不在这里）。
/// 顺序与系统列表表头菜单保持一致。
enum ListColumn: String, CaseIterable {
    case modified
    case created
    case lastOpened
    case dateAdded
    case size
    case kind
    case lastModifiedBy
    case sharedBy
    case version
    case comments
    case tags

    /// 内置默认列（修改日期 / 大小 / 种类）。
    static let builtInDefaults = ["modified", "size", "kind"]

    /// 是否仅在共享目录中可用（普通本地目录中在表头右键菜单里置灰）。
    var isSharedOnly: Bool {
        switch self {
        case .lastModifiedBy, .sharedBy:
            return true
        default:
            return false
        }
    }

    var title: String {
        switch self {
        case .modified: return "修改日期".localized
        case .created: return "创建日期".localized
        case .lastOpened: return "上次打开日期".localized
        case .dateAdded: return "添加日期".localized
        case .size: return "大小".localized
        case .kind: return "种类".localized
        case .lastModifiedBy: return "上次修改者".localized
        case .sharedBy: return "共享者".localized
        case .version: return "版本".localized
        case .comments: return "注释".localized
        case .tags: return "标签".localized
        }
    }

    /// 表头与列表单元格的统一列宽（可被用户拖拽覆盖，持久化在 AppSettings.columnWidths）。
    var width: CGFloat {
        if let custom = AppSettings.columnWidths[rawValue] {
            return CGFloat(custom)
        }
        return defaultWidth
    }

    /// 内置默认列宽。
    var defaultWidth: CGFloat {
        switch self {
        case .modified, .created, .lastOpened, .dateAdded: return 132
        case .size: return 72
        case .kind: return 84
        case .lastModifiedBy, .sharedBy: return 110
        case .version: return 80
        case .comments: return 140
        case .tags: return 110
        }
    }

    /// 拖拽改宽时该列允许的最小宽度：再窄内容就看不完整了。
    var minWidth: CGFloat {
        switch self {
        case .modified, .created, .lastOpened, .dateAdded: return 104
        case .size: return 56
        case .kind: return 68
        case .lastModifiedBy, .sharedBy: return 84
        case .version: return 64
        case .comments: return 84
        case .tags: return 72
        }
    }

    /// 拖拽改宽不设硬上限（只保留最小宽度防压扁）。
    var maxWidth: CGFloat { 10000 }

    /// 自动适配列宽时的软上限：仅对用户自由输入的「注释」防撑爆，其余列完整显示最长内容绝不截断。
    var autoFitMaxWidth: CGFloat? {
        switch self {
        case .comments: return 480
        default: return nil
        }
    }

    /// 该列对应的排序字段（没有对应关系时返回 nil）。
    var sortField: SortField? {
        switch self {
        case .modified: return .modified
        case .created: return .created
        case .lastOpened: return .lastOpened
        case .dateAdded: return .dateAdded
        case .size: return .size
        case .kind: return .kind
        case .version: return .version
        case .comments: return .comments
        case .tags: return .tags
        case .lastModifiedBy, .sharedBy: return nil
        }
    }

    /// 取出这一列在某个文件上的值。
    func value(for item: FileItem) -> String {
        switch self {
        case .modified: return Format.date(item.modified)
        case .created: return Format.date(item.created)
        case .lastOpened: return item.lastOpened.map { Format.date($0) } ?? "--"
        case .dateAdded: return item.dateAdded.map { Format.date($0) } ?? "--"
        case .size:
            if item.isNavigable {
                if AppSettings.calculateFolderSizes, let s = BundleSizeCache.shared.size(for: item.url) {
                    return Format.bytes(s)
                }
                return "--"
            }
            if item.isPackage {
                if let s = BundleSizeCache.shared.size(for: item.url) {
                    return Format.bytes(s)
                }
                if item.size > 0 {
                    return Format.bytes(item.size)
                }
                return "--"
            }
            return Format.bytes(item.size)
        case .kind: return item.kind
        case .lastModifiedBy, .sharedBy: return "--"
        case .version:
            let v = FileDetails.version(of: item.url, isPackage: item.isPackage)
            return v.isEmpty ? "--" : v
        case .comments:
            let c = FileDetails.finderComment(of: item.url)
            return c.isEmpty ? "--" : c
        case .tags:
            return item.tags.isEmpty ? "--" : item.tags.joined(separator: "、")
        }
    }
}

enum SortField: String, CaseIterable {
    case name, kind, size, modified, created, lastOpened, dateAdded, version, comments, tags

    var title: String {
        switch self {
        case .name: return "名称".localized
        case .kind: return "种类".localized
        case .size: return "大小".localized
        case .modified: return "修改日期".localized
        case .created: return "创建日期".localized
        case .lastOpened: return "上次打开日期".localized
        case .dateAdded: return "添加日期".localized
        case .version: return "版本".localized
        case .comments: return "注释".localized
        case .tags: return "标签".localized
        }
    }
}

/// 分组方式（1:1 对标 macOS 访达右上角分组菜单顺序与文案）。
enum GroupMode: String, CaseIterable {
    case none
    case name
    case kind
    case application
    case lastOpened
    case dateAdded
    case modified
    case created
    case size
    case tags

    /// 兼容旧版本存储的 `"nameInitial"`
    static func fromStored(_ raw: String) -> GroupMode {
        if raw == "nameInitial" { return .name }
        return GroupMode(rawValue: raw) ?? .none
    }

    var title: String {
        switch self {
        case .none: return "无".localized
        case .name: return "名称".localized
        case .kind: return "种类".localized
        case .application: return "应用程序".localized
        case .lastOpened: return "上次打开日期".localized
        case .dateAdded: return "添加日期".localized
        case .modified: return "修改日期".localized
        case .created: return "创建日期".localized
        case .size: return "大小".localized
        case .tags: return "标签".localized
        }
    }
}

/// 一个分组（分组标题 + 该组内的条目，已按当前排序规则排好）。
struct FileSection {
    let title: String
    let rank: Int
    let items: [FileItem]
}

enum FileOrganizer {

    /// 默认打开方式缓存（按 UTType / 扩展名缓存，避免大目录下重复查询 LaunchServices）。
    private static var defaultAppCache: [String: String] = [:]
    private static let cacheLock = NSLock()

    static func sections(items: [FileItem],
                         sort: SortField,
                         ascending: Bool,
                         group: GroupMode) -> [FileSection] {
        let sorted = items.sorted { lhs, rhs in
            let primary = comparePrimary(lhs, rhs, by: sort)
            if primary != .orderedSame {
                return ascending ? (primary == .orderedAscending) : (primary == .orderedDescending)
            }
            let nameCmp = lhs.name.localizedStandardCompare(rhs.name)
            if nameCmp != .orderedSame {
                return nameCmp == .orderedAscending
            }
            return lhs.url.path < rhs.url.path
        }

        guard group != .none else {
            return [FileSection(title: "", rank: 0, items: sorted)]
        }

        let dateContext: DateBucketContext? = {
            switch group {
            case .lastOpened, .dateAdded, .modified, .created:
                return DateBucketContext()
            default:
                return nil
            }
        }()

        var buckets: [String: (rank: Int, items: [FileItem])] = [:]
        for item in sorted {
            let key = bucketKey(for: item, group: group, dateContext: dateContext)
            if buckets[key.title] == nil {
                buckets[key.title] = (key.rank, [])
            }
            buckets[key.title]?.items.append(item)
        }

        return buckets
            .map { FileSection(title: $0.key, rank: $0.value.rank, items: $0.value.items) }
            .sorted { lhs, rhs in
                if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
    }

    // MARK: - 比较

    private static func comparePrimary(_ lhs: FileItem, _ rhs: FileItem, by field: SortField) -> ComparisonResult {
        switch field {
        case .name:
            return lhs.name.localizedStandardCompare(rhs.name)
        case .kind:
            return lhs.kind.localizedStandardCompare(rhs.kind)
        case .size:
            if lhs.size < rhs.size { return .orderedAscending }
            if lhs.size > rhs.size { return .orderedDescending }
            return .orderedSame
        case .modified:
            if lhs.modified < rhs.modified { return .orderedAscending }
            if lhs.modified > rhs.modified { return .orderedDescending }
            return .orderedSame
        case .created:
            if lhs.created < rhs.created { return .orderedAscending }
            if lhs.created > rhs.created { return .orderedDescending }
            return .orderedSame
        case .lastOpened:
            let l = lhs.lastOpened ?? .distantPast
            let r = rhs.lastOpened ?? .distantPast
            if l < r { return .orderedAscending }
            if l > r { return .orderedDescending }
            return .orderedSame
        case .dateAdded:
            let l = lhs.dateAdded ?? .distantPast
            let r = rhs.dateAdded ?? .distantPast
            if l < r { return .orderedAscending }
            if l > r { return .orderedDescending }
            return .orderedSame
        case .version:
            let l = FileDetails.version(of: lhs.url, isPackage: lhs.isPackage)
            let r = FileDetails.version(of: rhs.url, isPackage: rhs.isPackage)
            return l.localizedStandardCompare(r)
        case .comments:
            let l = FileDetails.finderComment(of: lhs.url)
            let r = FileDetails.finderComment(of: rhs.url)
            return l.localizedStandardCompare(r)
        case .tags:
            let l = lhs.tags.joined(separator: "、")
            let r = rhs.tags.joined(separator: "、")
            return l.localizedStandardCompare(r)
        }
    }

    // MARK: - 分组

    /// 单次分组共享的日期边界快照，避免对每个文件重复计算 Calendar。
    private struct DateBucketContext {
        let calendar: Calendar
        let startOfToday: Date
        let startOfYesterday: Date
        let sevenDaysAgo: Date
        let thirtyDaysAgo: Date
        let currentYear: Int

        init() {
            let cal = Calendar.current
            let now = Date()
            self.calendar = cal
            self.startOfToday = cal.startOfDay(for: now)
            self.startOfYesterday = cal.date(byAdding: .day, value: -1, to: startOfToday) ?? startOfToday
            self.sevenDaysAgo = cal.date(byAdding: .day, value: -7, to: now) ?? startOfToday
            self.thirtyDaysAgo = cal.date(byAdding: .day, value: -30, to: now) ?? startOfToday
            self.currentYear = cal.component(.year, from: now)
        }
    }

    private static func bucketKey(for item: FileItem,
                                  group: GroupMode,
                                  dateContext: DateBucketContext?) -> (title: String, rank: Int) {
        switch group {
        case .none:
            return ("", 0)

        case .name:
            guard let scalar = item.name.unicodeScalars.first else { return ("#", 99_999) }
            let v = scalar.value
            if (v >= 65 && v <= 90) || (v >= 97 && v <= 122) {
                let upper = v >= 97 ? v - 32 : v
                return (String(UnicodeScalar(upper)!), Int(upper))
            }
            if v >= 0x4E00 && v <= 0x9FFF {
                return ("中文".localized, 9000)
            }
            if v >= 48 && v <= 57 {
                return ("0-9", 100)
            }
            return ("#", 99_999)

        case .kind:
            return kindBucket(for: item)

        case .application:
            if item.isNavigable { return ("文件夹".localized, 0) }
            if let ut = item.contentType, ut.conforms(to: .application) {
                return ("应用程序".localized, 5)
            }
            if let appName = defaultAppName(for: item), !appName.isEmpty {
                return (appName, 10)
            }
            return ("其他".localized, 9000)

        case .lastOpened:
            return dateBucket(item.lastOpened, context: dateContext ?? DateBucketContext())

        case .dateAdded:
            return dateBucket(item.dateAdded ?? item.created, context: dateContext ?? DateBucketContext())

        case .modified:
            return dateBucket(item.modified, context: dateContext ?? DateBucketContext())

        case .created:
            return dateBucket(item.created, context: dateContext ?? DateBucketContext())

        case .size:
            guard !item.isNavigable else { return ("文件夹".localized, 0) }
            return sizeBucket(item.size)

        case .tags:
            if let firstTag = item.tags.first, !firstTag.isEmpty {
                return (firstTag, 10)
            }
            return ("无标签".localized, 99_999)
        }
    }

    /// 1:1 参考 macOS 访达 GroupByKind.plist 的 UTI 大类归并规则。
    private static func kindBucket(for item: FileItem) -> (title: String, rank: Int) {
        if item.isNavigable { return ("文件夹".localized, 0) }
        guard let ut = item.contentType else {
            let fallback = item.kind.isEmpty ? "其他".localized : item.kind
            return (fallback, 200)
        }
        if ut.conforms(to: .application) || ut.conforms(to: .applicationBundle) {
            return ("应用程序".localized, 10)
        }
        if ut.conforms(to: .image) {
            return ("图像".localized, 20)
        }
        if ut.conforms(to: .movie) || ut.conforms(to: .video) {
            return ("影片".localized, 30)
        }
        if ut.conforms(to: .audio) {
            return ("音乐".localized, 40)
        }
        if ut.conforms(to: .pdf) {
            return ("PDF 文稿".localized, 50)
        }
        if ut.conforms(to: .presentation) {
            return ("演示文稿".localized, 60)
        }
        if ut.conforms(to: .spreadsheet) {
            return ("电子表格".localized, 70)
        }
        if ut.conforms(to: .sourceCode) || ut.conforms(to: .html) || ut.conforms(to: .json) || ut.conforms(to: .xml) || ut.conforms(to: .yaml) || ut.conforms(to: .script) {
            return ("源代码".localized, 80)
        }
        if ut.conforms(to: .text) || ut.conforms(to: .rtf) || ut.conforms(to: .rtfd) || ut.conforms(to: .plainText) {
            return ("文稿".localized, 90)
        }
        if ut.conforms(to: .archive) || ut.conforms(to: .zip) || ut.conforms(to: .gzip) || ut.conforms(to: .diskImage) {
            return ("压缩包".localized, 100)
        }
        if ut.conforms(to: .font) {
            return ("字体".localized, 110)
        }
        if ut.conforms(to: .emailMessage) {
            return ("邮件信息".localized, 120)
        }
        if ut.conforms(to: .contact) {
            return ("通讯录".localized, 130)
        }
        if ut.conforms(to: .content) {
            return ("其他文稿".localized, 140)
        }
        return ("其他".localized, 200)
    }

    private static func defaultAppName(for item: FileItem) -> String? {
        let key = item.contentType?.identifier ?? item.url.pathExtension.lowercased()
        if !key.isEmpty {
            cacheLock.lock()
            let cached = defaultAppCache[key]
            cacheLock.unlock()
            if let cached { return cached.isEmpty ? nil : cached }
        }

        let appURL = NSWorkspace.shared.urlForApplication(toOpen: item.url)
        var resolved = ""
        if let appURL {
            let display = FileManager.default.displayName(atPath: appURL.path)
            resolved = display.hasSuffix(".app") ? String(display.dropLast(4)) : display
        }

        if !key.isEmpty {
            cacheLock.lock()
            defaultAppCache[key] = resolved
            cacheLock.unlock()
        }
        return resolved.isEmpty ? nil : resolved
    }

    private static func sizeBucket(_ bytes: Int64) -> (title: String, rank: Int) {
        let mb: Int64 = 1024 * 1024
        let gb: Int64 = 1024 * mb
        switch bytes {
        case ...0: return ("零字节".localized, 1)
        case ..<mb: return ("小于 1 MB".localized, 2)
        case ..<(10 * mb): return ("1 – 10 MB".localized, 3)
        case ..<(100 * mb): return ("10 – 100 MB".localized, 4)
        case ..<gb: return ("100 MB – 1 GB".localized, 5)
        default: return ("大于 1 GB".localized, 6)
        }
    }

    private static func dateBucket(_ date: Date?, context: DateBucketContext) -> (title: String, rank: Int) {
        guard let date, date != .distantPast else {
            return ("无日期".localized, 99_999)
        }
        if date >= context.startOfToday { return ("今天".localized, 1) }
        if date >= context.startOfYesterday { return ("昨天".localized, 2) }
        if date >= context.sevenDaysAgo { return ("过去 7 天".localized, 3) }
        if date >= context.thirtyDaysAgo { return ("过去 30 天".localized, 4) }
        let year = context.calendar.component(.year, from: date)
        if year == context.currentYear { return ("今年".localized, 5) }
        // 年份按从近到远排列（如 2026 排在 2025 前）
        return ("\(year) 年", max(10, 10_000 - year))
    }
}
