import AppKit

enum AppAppearance: String, CaseIterable {
    case system = "system"
    case dark   = "dark"
    case light  = "light"

    var title: String {
        switch self {
        case .system: return "跟随系统".localized
        case .dark:   return "深色".localized
        case .light:  return "浅色".localized
        }
    }
}

enum SidebarIconSize: String, CaseIterable {
    case small  = "small"
    case medium = "medium"
    case large  = "large"

    var title: String {
        switch self {
        case .small:  return "小".localized
        case .medium: return "中".localized
        case .large:  return "大".localized
        }
    }

    var dimension: CGFloat {
        switch self {
        case .small:  return 15
        case .medium: return 18
        case .large:  return 22
        }
    }
}

enum SidebarIconStyle: String, CaseIterable {
    case colorful   = "colorful"
    case category   = "category"
    case minimalist = "minimalist"

    var title: String {
        switch self {
        case .colorful:   return "彩色图标".localized
        case .category:   return "分区彩色".localized
        case .minimalist: return "简约图标".localized
        }
    }
}

enum ViewMode: String, CaseIterable {
    case list    = "list"
    case icons   = "icons"
    case columns = "columns"
    case gallery = "gallery"

    var title: String {
        switch self {
        case .list: return "列表".localized
        case .icons: return "图标".localized
        case .columns: return "分栏".localized
        case .gallery: return "画廊".localized
        }
    }
 
    var symbolName: String {
        switch self {
        case .list: return "list.bullet"
        case .icons: return "square.grid.2x2"
        case .columns: return "rectangle.split.3x1"
        case .gallery: return "squares.below.rectangle"
        }
    }
}

/// 侧栏可展示的分类枚举。
enum SidebarCategory: String, CaseIterable {
    case favorites = "favorites"
    case icloud    = "icloud"
    case locations = "locations"
    case servers   = "servers"
    case tags      = "tags"

    var title: String {
        switch self {
        case .favorites: return "个人收藏".localized
        case .icloud:    return "iCloud"
        case .locations: return "位置".localized
        case .servers:   return "服务器".localized
        case .tags:      return "标签".localized
        }
    }

    /// 分区彩色图标风格下，每个大模块对应的专属图标着色（像素级对齐系统访达，自动适配浅/深色模式）
    var iconTintColor: NSColor {
        switch self {
        case .favorites:
            // 访达浅色实测 #005EF0，深色自动回落系统蓝
            return NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                return isDark ? .systemBlue : NSColor(srgbRed: 0x00 / 255.0, green: 0x5E / 255.0, blue: 0xF0 / 255.0, alpha: 1.0)
            }
        case .icloud:
            // 访达浅色实测 #0093AA，深色提亮为 #2BB7CE
            return NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                return isDark
                    ? NSColor(srgbRed: 0x2B / 255.0, green: 0xB7 / 255.0, blue: 0xCE / 255.0, alpha: 1.0)
                    : NSColor(srgbRed: 0x00 / 255.0, green: 0x93 / 255.0, blue: 0xAA / 255.0, alpha: 1.0)
            }
        case .locations:
            return .systemIndigo
        case .servers:
            return .systemOrange
        case .tags:
            return .secondaryLabelColor
        }
    }
}

/// 用户保存的远程服务器条目（如 SMB / AFP / NFS / FTP / WebDAV / VNC）。
struct ServerEntry: Codable, Equatable {
    var id: String
    var name: String
    var urlString: String

    init(id: String = UUID().uuidString, name: String, urlString: String) {
        self.id = id
        self.name = name
        self.urlString = urlString
    }

    /// 归一化后的 URL（若未写协议头则默认补全 smb://）。
    var normalizedURLString: String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("://") { return trimmed }
        return "smb://\(trimmed)"
    }

    var url: URL? {
        let raw = normalizedURLString
        if let u = URL(string: raw), u.host != nil {
            return u
        }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.insert(charactersIn: "/:#[]@!$&'()*+,;=%")
        if let encoded = raw.addingPercentEncoding(withAllowedCharacters: allowed),
           let u = URL(string: encoded), u.host != nil {
            return u
        }
        return nil
    }

    var hostDisplay: String {
        if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        if let u = url, let host = u.host, !host.isEmpty {
            if !u.path.isEmpty && u.path != "/" {
                return "\(host)\(u.path)"
            }
            return host
        }
        return urlString
    }
}

/// 轻量偏好存储。全部落在 UserDefaults，启动时恢复上次状态。
enum AppSettings {
    private static let store: UserDefaults = UserDefaults.standard

    private static var _appearance: AppAppearance = {
        guard let val = store.string(forKey: "appAppearance"),
              let mode = AppAppearance(rawValue: val) else {
            return .system
        }
        return mode
    }()

    /// 外观模式（跟随系统 / 黑色 / 亮色）
    static var appearance: AppAppearance {
        get { _appearance }
        set {
            _appearance = newValue
            store.set(newValue.rawValue, forKey: "appAppearance")
            applyAppearance()
            NotificationCenter.default.post(name: .appearanceDidChange, object: nil)
        }
    }

    private static var _language: AppLanguage = {
        guard let val = store.string(forKey: "appLanguage"),
              let lang = AppLanguage(rawValue: val) else {
            return .system
        }
        return lang
    }()

    /// 界面语言设置（跟随系统 / 简体中文 / English / 繁體中文 / 日本語）
    static var language: AppLanguage {
        get { _language }
        set {
            _language = newValue
            store.set(newValue.rawValue, forKey: "appLanguage")
            NotificationCenter.default.post(name: .languageDidChange, object: nil)
        }
    }

    /// 将当前设置的外观模式应用到全局及所有已打开窗口
    static func applyAppearance() {
        let appearanceObject: NSAppearance?
        switch appearance {
        case .system:
            appearanceObject = nil
        case .dark:
            appearanceObject = NSAppearance(named: .darkAqua)
        case .light:
            appearanceObject = NSAppearance(named: .aqua)
        }

        NSApp?.appearance = appearanceObject
        for window in NSApp?.windows ?? [] {
            window.appearance = appearanceObject
            window.contentView?.needsDisplay = true
            window.contentView?.layoutSubtreeIfNeeded()
        }
    }

    static var showHidden: Bool {
        get { store.bool(forKey: "showHidden") }
        set {
            store.set(newValue, forKey: "showHidden")
            NotificationCenter.default.post(name: .showHiddenFilesDidChange, object: nil)
        }
    }

    /// 是否在列表视图中显示斑马线交替底色（默认关闭，整行显示纯净底色）
    private static var _showZebraStripes: Bool = (store.object(forKey: "showZebraStripes") as? Bool) ?? false
    static var showZebraStripes: Bool {
        get { _showZebraStripes }
        set {
            _showZebraStripes = newValue
            store.set(newValue, forKey: "showZebraStripes")
            NotificationCenter.default.post(name: .zebraStripesDidChange, object: nil)
        }
    }

    /// 边栏图标尺寸（小 / 中 / 大）
    private static var _sidebarIconSize: SidebarIconSize = {
        guard let val = store.string(forKey: "sidebarIconSize"),
              let size = SidebarIconSize(rawValue: val) else {
            return .medium
        }
        return size
    }()
    static var sidebarIconSize: SidebarIconSize {
        get { _sidebarIconSize }
        set {
            _sidebarIconSize = newValue
            store.set(newValue.rawValue, forKey: "sidebarIconSize")
            NotificationCenter.default.post(name: .sidebarIconSizeDidChange, object: nil)
        }
    }

    /// 边栏图标风格（彩色图标 / 分区彩色 / 简约图标）
    private static var _sidebarIconStyle: SidebarIconStyle = {
        let migrationKey = "__migrated_sidebar_category_style_v1"
        if !store.bool(forKey: migrationKey) {
            store.set(true, forKey: migrationKey)
            store.set(SidebarIconStyle.category.rawValue, forKey: "sidebarIconStyle")
            return .category
        }
        guard let val = store.string(forKey: "sidebarIconStyle"),
              let style = SidebarIconStyle(rawValue: val) else {
            return .category
        }
        return style
    }()
    static var sidebarIconStyle: SidebarIconStyle {
        get { _sidebarIconStyle }
        set {
            _sidebarIconStyle = newValue
            store.set(newValue.rawValue, forKey: "sidebarIconStyle")
            NotificationCenter.default.post(name: .sidebarIconStyleDidChange, object: nil)
        }
    }

    /// 窗格圆角与焦点设计方案
    public enum CornerScheme: Int, CaseIterable, Codable {
        /// 方案 1：顶栏高亮（顶栏微底色 + 顶栏分隔线高亮，取消全包围外圈，零外切）
        case native = 1
        /// 方案 2：间距分块（6px呼吸边距 + R10独立分块 + 悬浮外框）
        case cards = 2
        /// 方案 3：无缝贴边（满铺贴合 + 右下角 R10.5 同心大圆角 + 预览按钮避让）
        case smart = 3

        public var title: String {
            switch self {
            case .native: return "顶栏高亮".localized
            case .cards:  return "间距分块".localized
            case .smart:  return "无缝贴边".localized
            }
        }
    }

    private static var _cornerScheme: CornerScheme = {
        if let env = ProcessInfo.processInfo.environment["MAPLE_CORNER_SCHEME"], let val = Int(env), let s = CornerScheme(rawValue: val) {
            return s
        }
        if let plistVal = Bundle.main.object(forInfoDictionaryKey: "MapleCornerScheme") as? Int, let s = CornerScheme(rawValue: plistVal) {
            return s
        }
        if let raw = store.object(forKey: "cornerScheme") as? Int, let s = CornerScheme(rawValue: raw) {
            return s
        }
        return .native
    }()
    public static var cornerScheme: CornerScheme {
        get { _cornerScheme }
        set {
            _cornerScheme = newValue
            store.set(newValue.rawValue, forKey: "cornerScheme")
            NotificationCenter.default.post(name: .paneAppearanceDidChange, object: nil)
        }
    }

    /// 当前激活窗格是否显示边框
    private static var _showPaneBorder: Bool = (store.object(forKey: "showPaneBorder") as? Bool) ?? true
    static var showPaneBorder: Bool {
        get { _showPaneBorder }
        set {
            _showPaneBorder = newValue
            store.set(newValue, forKey: "showPaneBorder")
            NotificationCenter.default.post(name: .paneAppearanceDidChange, object: nil)
        }
    }

    /// 当前激活窗格是否高亮地址栏
    private static var _highlightPaneAddressBar: Bool = (store.object(forKey: "highlightPaneAddressBar") as? Bool) ?? true
    static var highlightPaneAddressBar: Bool {
        get { _highlightPaneAddressBar }
        set {
            _highlightPaneAddressBar = newValue
            store.set(newValue, forKey: "highlightPaneAddressBar")
            NotificationCenter.default.post(name: .paneAppearanceDidChange, object: nil)
        }
    }

    /// 当前窗格是否保持圆角
    private static var _keepPaneCornerRadius: Bool = (store.object(forKey: "keepPaneCornerRadius") as? Bool) ?? true
    static var keepPaneCornerRadius: Bool {
        get { _keepPaneCornerRadius }
        set {
            _keepPaneCornerRadius = newValue
            store.set(newValue, forKey: "keepPaneCornerRadius")
            NotificationCenter.default.post(name: .paneAppearanceDidChange, object: nil)
        }
    }

    /// 侧边预览 / 是否显示项目详细信息
    private static var _showItemInfo: Bool = (store.object(forKey: "showItemInfo") as? Bool) ?? true
    static var showItemInfo: Bool {
        get { _showItemInfo }
        set {
            _showItemInfo = newValue
            store.set(newValue, forKey: "showItemInfo")
            NotificationCenter.default.post(name: .itemInfoDidChange, object: nil)
        }
    }

    /// 底部状态栏是否默认隐藏
    private static var _hideBottomStatusBar: Bool = (store.object(forKey: "hideBottomStatusBar") as? Bool) ?? false
    static var hideBottomStatusBar: Bool {
        get { _hideBottomStatusBar }
        set {
            _hideBottomStatusBar = newValue
            store.set(newValue, forKey: "hideBottomStatusBar")
            NotificationCenter.default.post(name: .bottomStatusBarDidChange, object: nil)
        }
    }

    /// 计算所有文件夹大小
    private static var _calculateFolderSizes: Bool = (store.object(forKey: "calculateFolderSizes") as? Bool) ?? false
    static var calculateFolderSizes: Bool {
        get { _calculateFolderSizes }
        set {
            _calculateFolderSizes = newValue
            store.set(newValue, forKey: "calculateFolderSizes")
        }
    }

    static var layout: String {
        get { store.string(forKey: "layout") ?? "single" }
        set { store.set(newValue, forKey: "layout") }
    }

    static var viewMode: String {
        get { store.string(forKey: "viewMode") ?? ViewMode.icons.rawValue }
        set { store.set(newValue, forKey: "viewMode") }
    }

    // MARK: - 预览窗格设置

    /// 各种显示模式下是否开启右侧预览栏
    /// 分栏模式默认开启 (true)，列表模式和图标模式默认关闭 (false)
    static func isPreviewPaneVisible(for mode: ViewMode) -> Bool {
        let key = "previewPane.\(mode.rawValue)"
        if let val = store.object(forKey: key) as? Bool {
            return val
        }
        return mode == .columns
    }

    static func setPreviewPaneVisible(_ visible: Bool, for mode: ViewMode) {
        store.set(visible, forKey: "previewPane.\(mode.rawValue)")
    }

    /// 列表/图标模式下右侧预览栏的宽度（默认 260，最小 180，最大 600）
    static var previewPaneWidth: CGFloat {
        get {
            let val = store.double(forKey: "previewPaneWidth")
            return val >= 180 ? CGFloat(val) : 260
        }
        set {
            store.set(Double(newValue), forKey: "previewPaneWidth")
        }
    }

    static var sortField: String {
        get { store.string(forKey: "sortField") ?? SortField.name.rawValue }
        set { store.set(newValue, forKey: "sortField") }
    }

    static var sortAscending: Bool {
        get { store.object(forKey: "sortAscending") as? Bool ?? true }
        set { store.set(newValue, forKey: "sortAscending") }
    }

    static var groupMode: String {
        get { store.string(forKey: "groupMode") ?? GroupMode.none.rawValue }
        set { store.set(newValue, forKey: "groupMode") }
    }

    /// 按文件夹/虚拟视图（路径或特殊键）独立记忆分组方式；未设置过的目录默认为 `.none`（最近使用默认按修改日期）。
    private static var _folderGroupModes: [String: String] = store.dictionary(forKey: "folderGroupModes") as? [String: String] ?? [:]

    static func groupMode(forKey key: String, default fallback: GroupMode = .none) -> GroupMode {
        if let raw = _folderGroupModes[key] {
            return GroupMode.fromStored(raw)
        }
        return fallback
    }

    static func setGroupMode(_ mode: GroupMode, forKey key: String) {
        _folderGroupModes[key] = mode.rawValue
        store.set(_folderGroupModes, forKey: "folderGroupModes")
    }

    /// 各窗格上次所在目录（按窗格序号）。
    static var panePaths: [String] {
        get { store.stringArray(forKey: "panePaths") ?? [] }
        set { store.set(newValue, forKey: "panePaths") }
    }

    /// 各窗格上次的显示方式（list / icons / columns），按窗格序号。
    static var paneViewModes: [String] {
        get { store.stringArray(forKey: "paneViewModes") ?? [] }
        set { store.set(newValue, forKey: "paneViewModes") }
    }

    /// 焦点窗格序号（下次启动时恢复）。
    static var focusedPaneIndex: Int {
        get { store.integer(forKey: "focusedPaneIndex") }
        set { store.set(newValue, forKey: "focusedPaneIndex") }
    }

    /// 窗口位置与大小（NSStringFromRect）。
    static var windowFrame: String? {
        get { store.string(forKey: "windowFrame") }
        set { store.set(newValue, forKey: "windowFrame") }
    }

    // MARK: - 个人收藏

    /// 个人收藏系统预设目录
    static let defaultFavoriteDirectories: [FileManager.SearchPathDirectory] = [
        .desktopDirectory,
        .documentDirectory,
        .downloadsDirectory,
        .moviesDirectory,
        .musicDirectory,
        .picturesDirectory
    ]

    private static let cachedDefaultFavoriteURLs: [URL] = {
        var urls: [URL] = []
        for dir in defaultFavoriteDirectories {
            if let u = FileManager.default.urls(for: dir, in: .userDomainMask).first {
                urls.append(u)
            }
        }
        urls.append(FileManager.default.homeDirectoryForCurrentUser)
        urls.append(URL(fileURLWithPath: "/Applications"))
        return urls
    }()

    private static let cachedDefaultFavoritePaths: Set<String> = {
        Set(cachedDefaultFavoriteURLs.map { $0.standardizedFileURL.path })
    }()

    static func defaultFavoriteURLs() -> [URL] {
        cachedDefaultFavoriteURLs
    }

    static func defaultFavoritePaths() -> Set<String> {
        cachedDefaultFavoritePaths
    }

    /// 用户显式从预设收藏中取消收藏的路径黑名单（避免取消后又被当做默认收藏）
    private static var removedDefaultFavorites: Set<String> {
        get { Set(store.stringArray(forKey: "removedDefaultFavorites") ?? []) }
        set { store.set(Array(newValue), forKey: "removedDefaultFavorites") }
    }

    /// 用户添加到「个人收藏」的路径。
    static var favorites: [String] {
        get { store.stringArray(forKey: "favorites") ?? [] }
        set {
            store.set(newValue, forKey: "favorites")
            NotificationCenter.default.post(name: .favoritesDidChange, object: nil)
        }
    }

    /// 检查指定 URL 是否在个人收藏中（包含系统默认预设收藏与用户自定义收藏）
    static func isFavorite(_ url: URL) -> Bool {
        let target = url.standardizedFileURL.path
        if favorites.contains(where: { ($0 as NSString).standardizingPath == target }) {
            return true
        }
        if removedDefaultFavorites.contains(target) {
            return false
        }
        return defaultFavoritePaths().contains(target)
    }

    /// 加入 / 移出个人收藏，返回切换后的状态（true = 已收藏）。
    @discardableResult
    static func toggleFavorite(_ url: URL) -> Bool {
        let target = url.standardizedFileURL.path
        let isDefault = defaultFavoritePaths().contains(target)
        let isCurrentlyFav = isFavorite(url)

        if isCurrentlyFav {
            // 移出收藏
            var list = favorites
            list.removeAll { ($0 as NSString).standardizingPath == target }
            favorites = list
            if isDefault {
                var removed = removedDefaultFavorites
                removed.insert(target)
                removedDefaultFavorites = removed
            }
            NotificationCenter.default.post(name: .favoritesDidChange, object: nil)
            return false
        } else {
            // 加入收藏
            if isDefault {
                var removed = removedDefaultFavorites
                removed.remove(target)
                removedDefaultFavorites = removed
            }
            var list = favorites
            if !list.contains(where: { ($0 as NSString).standardizingPath == target }) {
                list.append(target)
                favorites = list
            }
            NotificationCenter.default.post(name: .favoritesDidChange, object: nil)
            return true
        }
    }

    static func removeFavorite(_ url: URL) {
        let target = url.standardizedFileURL.path
        var list = favorites
        list.removeAll { ($0 as NSString).standardizingPath == target }
        favorites = list
        if defaultFavoritePaths().contains(target) {
            var removed = removedDefaultFavorites
            removed.insert(target)
            removedDefaultFavorites = removed
        }
        NotificationCenter.default.post(name: .favoritesDidChange, object: nil)
    }

    // MARK: - 列表列显示

    /// 当前显示的列（名称列恒显，不在其中）。
    static var visibleColumns: [String] {
        get { store.stringArray(forKey: "visibleColumns") ?? defaultColumns }
        set { store.set(newValue, forKey: "visibleColumns") }
    }

    /// 「恢复到默认」用的一套列。
    static var defaultColumns: [String] {
        get { store.stringArray(forKey: "defaultColumns") ?? ListColumn.builtInDefaults }
        set { store.set(newValue, forKey: "defaultColumns") }
    }

    /// 各列的用户自定义宽度（key 为 ListColumn.rawValue）。缺省时不写，回落到内置默认宽。
    private static var _columnWidths: [String: Double] = store.dictionary(forKey: "columnWidths") as? [String: Double] ?? [:]
    static var columnWidths: [String: Double] {
        get { _columnWidths }
        set {
            _columnWidths = newValue
            store.set(newValue, forKey: "columnWidths")
        }
    }

    /// 名称列的固定宽度（左对齐布局下名称列在左、各列向右排，最后一列自适应填满）。
    private static var _nameColumnWidth: CGFloat = {
        let value = store.double(forKey: "nameColumnWidth")
        return value >= Double(FileListView.minNameWidth) ? CGFloat(value) : 220
    }()
    static var nameColumnWidth: CGFloat {
        get { _nameColumnWidth }
        set {
            _nameColumnWidth = newValue
            store.set(Double(newValue), forKey: "nameColumnWidth")
        }
    }

    /// 分栏视图列宽（可通过拖动列分隔线实时调节并记住）。
    static var browserColumnWidth: CGFloat {
        get {
            let val = store.double(forKey: "browserColumnWidth")
            return val >= 140 ? CGFloat(val) : ViewLayoutMetrics.Column.defaultColumnWidth
        }
        set { store.set(Double(newValue), forKey: "browserColumnWidth") }
    }

    /// 恢复默认列时一并清除自定义宽度与名称列宽。
    static func resetColumnWidths() {
        _columnWidths = [:]
        _nameColumnWidth = 220
        store.removeObject(forKey: "columnWidths")
        store.removeObject(forKey: "nameColumnWidth")
    }

    static var sidebarWidth: CGFloat {
        get {
            let value = store.double(forKey: "sidebarWidth")
            return value > 100 ? value : Theme.sidebarWidth
        }
        set { store.set(Double(newValue), forKey: "sidebarWidth") }
    }

    /// 「查看显示选项」：图标视图的图标尺寸。
    static var gridIconSize: CGFloat {
        get {
            guard let val = store.object(forKey: "gridIconSize") as? Double, val >= 32 else {
                return Theme.gridIconSize
            }
            if val == 56.0 || val == 68.0 {
                return Theme.gridIconSize
            }
            return CGFloat(val)
        }
        set {
            store.set(Double(newValue), forKey: "gridIconSize")
            NotificationCenter.default.post(name: .gridIconSizeDidChange, object: nil)
        }
    }

    /// 画廊视图底部缩略图尺寸（44~96pt）。
    static var galleryIconSize: CGFloat {
        get {
            guard let val = store.object(forKey: "galleryIconSize") as? Double, val >= Double(ViewLayoutMetrics.Gallery.minThumbnailSize) else {
                return ViewLayoutMetrics.Gallery.defaultThumbnailSize
            }
            return min(ViewLayoutMetrics.Gallery.maxThumbnailSize, max(ViewLayoutMetrics.Gallery.minThumbnailSize, CGFloat(val)))
        }
        set {
            store.set(Double(min(ViewLayoutMetrics.Gallery.maxThumbnailSize, max(ViewLayoutMetrics.Gallery.minThumbnailSize, newValue))), forKey: "galleryIconSize")
        }
    }

    /// 列表/详细列表的图标尺寸（16~32pt）。
    static var listIconSize: CGFloat {
        get {
            let val = store.double(forKey: "listIconSize")
            return val >= 16 ? CGFloat(val) : 16
        }
        set {
            store.set(Double(newValue), forKey: "listIconSize")
            store.set(Double(ViewLayoutMetrics.List.rowHeight(for: newValue)), forKey: "listRowHeight")
        }
    }

    /// 「查看显示选项」：列表视图的行高。
    static var listRowHeight: CGFloat {
        get {
            let value = store.double(forKey: "listRowHeight")
            return value >= 18 ? value : Theme.rowHeight
        }
        set { store.set(Double(newValue), forKey: "listRowHeight") }
    }

    /// 窗格分隔条位置：按布局分别保存「竖向分界」「横向分界」的比例数组。
    static func splits(for mode: LayoutMode) -> (vertical: [CGFloat], horizontal: [CGFloat]) {
        let v = (store.array(forKey: "splits.v.\(mode.rawValue)") as? [Double] ?? []).map { CGFloat($0) }
        let h = (store.array(forKey: "splits.h.\(mode.rawValue)") as? [Double] ?? []).map { CGFloat($0) }
        return (v, h)
    }

    static func setSplits(vertical: [CGFloat], horizontal: [CGFloat], for mode: LayoutMode) {
        store.set(vertical.map { Double($0) }, forKey: "splits.v.\(mode.rawValue)")
        store.set(horizontal.map { Double($0) }, forKey: "splits.h.\(mode.rawValue)")
    }

    // MARK: - 侧栏分类显示控制

    /// 当前在侧栏中显示的分类（默认全部显示）。
    static var visibleSidebarCategories: [String] {
        get {
            store.stringArray(forKey: "visibleSidebarCategories")
                ?? SidebarCategory.allCases.map { $0.rawValue }
        }
        set {
            store.set(newValue, forKey: "visibleSidebarCategories")
        }
    }

    static func isSidebarCategoryVisible(_ category: SidebarCategory) -> Bool {
        visibleSidebarCategories.contains(category.rawValue)
    }

    static func toggleSidebarCategory(_ category: SidebarCategory) {
        var current = visibleSidebarCategories
        if let idx = current.firstIndex(of: category.rawValue) {
            current.remove(at: idx)
        } else {
            current.append(category.rawValue)
        }
        visibleSidebarCategories = current
        NotificationCenter.default.post(name: .sidebarItemsVisibilityDidChange, object: nil)
    }

    static func showAllSidebarCategories() {
        visibleSidebarCategories = SidebarCategory.allCases.map { $0.rawValue }
        NotificationCenter.default.post(name: .sidebarItemsVisibilityDidChange, object: nil)
    }

    // MARK: - 侧栏单项显示/隐藏控制

    private static let hiddenSidebarItemsKey = "hiddenSidebarItems"
    private static var _hiddenSidebarItems: Set<String> = Set(store.stringArray(forKey: "hiddenSidebarItems") ?? [])

    private static func sidebarItemKey(id: String, in category: SidebarCategory) -> String {
        "\(category.rawValue)::\(id)"
    }

    static func isSidebarItemVisible(id: String, in category: SidebarCategory) -> Bool {
        !_hiddenSidebarItems.contains(sidebarItemKey(id: id, in: category))
    }

    static func setSidebarItemVisible(_ visible: Bool, id: String, in category: SidebarCategory) {
        let key = sidebarItemKey(id: id, in: category)
        if visible {
            _hiddenSidebarItems.remove(key)
        } else {
            _hiddenSidebarItems.insert(key)
        }
        store.set(Array(_hiddenSidebarItems), forKey: hiddenSidebarItemsKey)
        NotificationCenter.default.post(name: .sidebarItemsVisibilityDidChange, object: nil)
    }

    static func showAllSidebarItems() {
        _hiddenSidebarItems.removeAll()
        store.removeObject(forKey: hiddenSidebarItemsKey)
        visibleSidebarCategories = SidebarCategory.allCases.map { $0.rawValue }
        NotificationCenter.default.post(name: .sidebarItemsVisibilityDidChange, object: nil)
    }

    /// 获取侧栏某个大模块内子项的自定义拖拽排序（按标识符存储）
    static func sidebarSectionOrder(for category: SidebarCategory) -> [String] {
        store.stringArray(forKey: "sidebarSectionOrder.\(category.rawValue)") ?? []
    }

    /// 保存侧栏某个大模块内子项的自定义拖拽排序
    static func setSidebarSectionOrder(_ identifiers: [String], for category: SidebarCategory) {
        store.set(identifiers, forKey: "sidebarSectionOrder.\(category.rawValue)")
    }

    // MARK: - 已保存的远程服务器

    static var savedServers: [ServerEntry] {
        get {
            guard let data = store.data(forKey: "savedServers"),
                  let entries = try? JSONDecoder().decode([ServerEntry].self, from: data) else {
                return []
            }
            return entries
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                store.set(data, forKey: "savedServers")
            }
        }
    }

    @discardableResult
    static func addOrUpdateServer(id editingId: String? = nil, name: String, urlString: String) -> ServerEntry {
        var list = savedServers
        let entry = ServerEntry(id: editingId ?? UUID().uuidString, name: name, urlString: urlString)
        let norm = entry.normalizedURLString.lowercased()

        if let editingId, let idx = list.firstIndex(where: { $0.id == editingId }) {
            list[idx].name = name
            list[idx].urlString = entry.normalizedURLString
            for i in list.indices.reversed() where i != idx && list[i].normalizedURLString.lowercased() == norm {
                list.remove(at: i)
            }
            savedServers = list
            return list.first(where: { $0.id == editingId }) ?? entry
        }

        if let idx = list.firstIndex(where: { $0.normalizedURLString.lowercased() == norm }) {
            if !name.isEmpty {
                list[idx].name = name
            }
            list[idx].urlString = entry.normalizedURLString
            savedServers = list
            return list[idx]
        }
        var newEntry = entry
        newEntry.urlString = entry.normalizedURLString
        list.append(newEntry)
        savedServers = list
        return newEntry
    }

    static func removeServer(id: String) {
        savedServers = savedServers.filter { $0.id != id }
    }

    // MARK: - 终端应用设置
    private static var _defaultTerminalBundleId: String = store.string(forKey: "defaultTerminalBundleId") ?? "auto"
    /// 默认终端应用标识（"auto" 表示智能推荐，或指定 Bundle ID / 路径）
    static var defaultTerminalBundleId: String {
        get { _defaultTerminalBundleId }
        set {
            _defaultTerminalBundleId = newValue
            store.set(newValue, forKey: "defaultTerminalBundleId")
            NotificationCenter.default.post(name: .terminalSettingsDidChange, object: nil)
        }
    }

    private static var _customTerminalAppPath: String? = store.string(forKey: "customTerminalAppPath")
    /// 自定义终端应用完整路径（.app）
    static var customTerminalAppPath: String? {
        get { _customTerminalAppPath }
        set {
            _customTerminalAppPath = newValue
            if let newValue = newValue {
                store.set(newValue, forKey: "customTerminalAppPath")
            } else {
                store.removeObject(forKey: "customTerminalAppPath")
            }
            NotificationCenter.default.post(name: .terminalSettingsDidChange, object: nil)
        }
    }

    // MARK: - 外部打开模式
    private static var _externalFolderOpenMode: String = store.string(forKey: "externalFolderOpenMode") ?? "tab"
    /// 外部应用（如微信、VS Code、浏览器）调起打开文件夹时的行为：
    /// "tab": 在当前窗口新标签/窗格打开 (默认)
    /// "window": 在新独立窗口打开
    /// 是否接收 Beta 测试版更新（开启后同时接收正式版与预发布版；若用户手动安装了 `-beta` / `-rc` 版本，首次自动开启一次）。
    static var receiveBetaUpdates: Bool {
        get {
            if let explicit = store.object(forKey: "receiveBetaUpdates") as? Bool {
                return explicit
            }
            let current = UpdateChecker.currentVersion.lowercased()
            let isRunningPreRelease = current.contains("-beta") || current.contains("-alpha") || current.contains("-rc")
            if isRunningPreRelease {
                store.set(true, forKey: "receiveBetaUpdates")
                return true
            }
            return false
        }
        set {
            store.set(newValue, forKey: "receiveBetaUpdates")
        }
    }

    static var externalFolderOpenMode: String {
        get { _externalFolderOpenMode }
        set {
            _externalFolderOpenMode = newValue
            store.set(newValue, forKey: "externalFolderOpenMode")
            NotificationCenter.default.post(name: .externalFolderOpenModeDidChange, object: nil)
        }
    }
}

extension Notification.Name {
    static let languageDidChange = Notification.Name("AppSettingsLanguageDidChange")
    static let appearanceDidChange = Notification.Name("AppSettingsAppearanceDidChange")
    static let zebraStripesDidChange = Notification.Name("AppSettingsZebraStripesDidChange")
    static let favoritesDidChange = Notification.Name("AppSettingsFavoritesDidChange")
    static let gridIconSizeDidChange = Notification.Name("AppSettingsGridIconSizeDidChange")
    static let sidebarIconSizeDidChange = Notification.Name("AppSettingsSidebarIconSizeDidChange")
    static let sidebarIconStyleDidChange = Notification.Name("AppSettingsSidebarIconStyleDidChange")
    static let sidebarItemsVisibilityDidChange = Notification.Name("AppSettingsSidebarItemsVisibilityDidChange")
    static let paneAppearanceDidChange = Notification.Name("AppSettingsPaneAppearanceDidChange")
    static let itemInfoDidChange = Notification.Name("AppSettingsItemInfoDidChange")
    static let bottomStatusBarDidChange = Notification.Name("AppSettingsBottomStatusBarDidChange")
    static let terminalSettingsDidChange = Notification.Name("AppSettingsTerminalSettingsDidChange")
    static let openTerminalSettingsRequested = Notification.Name("AppSettingsOpenTerminalSettingsRequested")
    static let externalFolderOpenModeDidChange = Notification.Name("AppSettingsExternalFolderOpenModeDidChange")
    static let defaultFileManagerDidChange = Notification.Name("AppSettingsDefaultFileManagerDidChange")
}
