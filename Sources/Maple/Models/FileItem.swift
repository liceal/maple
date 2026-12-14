import AppKit
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// 单个文件/目录的不可变快照。一次性取出全部资源属性，避免在排序/绘制时反复访问磁盘。
struct FileItem: Hashable {
    let url: URL
    let name: String
    let isDirectory: Bool
    let isPackage: Bool
    let isSymbolicLink: Bool
    let isHidden: Bool
    let size: Int64
    let modified: Date
    let created: Date
    let lastOpened: Date?
    let dateAdded: Date?
    let contentType: UTType?
    let kind: String
    let tags: [String]

    var tagColors: [NSColor] {
        tags.map { Tags.color(named: $0, on: url) }
    }

    /// 目录（且不是包）才可进入。包（.app 等）按 Finder 习惯当作文件打开。
    var isNavigable: Bool { isDirectory && !isPackage }

    static let resourceKeys: [URLResourceKey] = [
        .nameKey,
        .isDirectoryKey,
        .isPackageKey,
        .isSymbolicLinkKey,
        .isHiddenKey,
        .fileSizeKey,
        .contentModificationDateKey,
        .creationDateKey,
        .contentAccessDateKey,
        .addedToDirectoryDateKey,
        .contentTypeKey,
        .localizedTypeDescriptionKey
    ]
    static let resourceKeySet: Set<URLResourceKey> = Set(resourceKeys)

    init?(url: URL) {
        guard let values = try? url.resourceValues(forKeys: Self.resourceKeySet) else { return nil }
        self.url = url
        self.name = values.name ?? url.lastPathComponent
        self.isDirectory = values.isDirectory ?? false
        self.isPackage = values.isPackage ?? false
        self.isSymbolicLink = values.isSymbolicLink ?? false
        self.isHidden = values.isHidden ?? false
        if self.isPackage {
            if let cached = BundleSizeCache.shared.size(for: url) {
                self.size = cached
            } else {
                self.size = -1
            }
        } else if self.isDirectory {
            self.size = 0
        } else {
            self.size = Int64(values.fileSize ?? 0)
        }
        self.modified = values.contentModificationDate ?? .distantPast
        self.created = values.creationDate ?? .distantPast
        self.lastOpened = values.contentAccessDate
        self.dateAdded = values.addedToDirectoryDate
        self.contentType = values.contentType
        self.kind = values.localizedTypeDescription ?? ""
        let resolvedTags = Tags.tags(for: url)
        self.tags = resolvedTags
        if !resolvedTags.isEmpty {
            Tags.recordTrackedURL(url, hasTags: true, persist: false)
        }
    }

    /// 零磁盘 I/O 快速构造（供高性能搜索引擎直接从内存索引/stat 快照生成 FileItem）。
    init(fastURL url: URL,
         name: String,
         isDirectory: Bool,
         isPackage: Bool,
         isSymbolicLink: Bool = false,
         size: Int64 = 0,
         modified: Date,
         created: Date? = nil,
         tags: [String] = []) {
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
        self.isPackage = isPackage
        self.isSymbolicLink = isSymbolicLink
        self.isHidden = name.hasPrefix(".")
        self.size = size
        self.modified = modified
        self.created = created ?? modified
        self.lastOpened = nil
        self.dateAdded = nil
        self.contentType = isDirectory ? (isPackage ? .package : .folder) : UTType(filenameExtension: url.pathExtension)
        self.kind = IconCache.shared.kindDescription(forName: name, isDirectory: isDirectory, isPackage: isPackage)
        self.tags = tags
    }

    /// 判断是否是废纸篓路径
    static func isTrash(url: URL) -> Bool {
        if url.lastPathComponent == ".Trash" || url.path.hasSuffix("/.Trash") {
            return true
        }
        let homeTrash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        return url.standardizedFileURL.path == homeTrash.standardizedFileURL.path
    }

    /// 判断是否拥有控制 Finder 的自动化权限（不主动弹窗）
    static func hasFinderAutomationPermission() -> Bool {
        var aeDesc = AEDesc()
        let bundleID = "com.apple.finder"
        let status = bundleID.withCString { cStr in
            AECreateDesc(typeApplicationBundleID, cStr, strlen(cStr), &aeDesc)
        }
        defer { AEDisposeDesc(&aeDesc) }
        guard status == noErr else { return false }
        let permStatus = AEDeterminePermissionToAutomateTarget(&aeDesc, typeWildCard, typeWildCard, false)
        return permStatus == noErr
    }

    /// 检查废纸篓读取权限：
    /// 1. 若拥有完全磁盘访问权限（可直接读取 ~/.Trash），返回 true；
    /// 2. 若拥有访达自动化权限（可通过 AppleScript 读取废纸篓），返回 true。
    static func checkTrashPermission() -> Bool {
        let homeTrash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        if (try? FileManager.default.contentsOfDirectory(at: homeTrash, includingPropertiesForKeys: nil, options: [])) != nil {
            return true
        }
        return hasFinderAutomationPermission()
    }

    /// 请求自动化控制 Finder 权限（弹出系统级授权弹窗）
    static func requestFinderAutomationPermission() {
        var aeDesc = AEDesc()
        let bundleID = "com.apple.finder"
        let status = bundleID.withCString { cStr in
            AECreateDesc(typeApplicationBundleID, cStr, strlen(cStr), &aeDesc)
        }
        defer { AEDisposeDesc(&aeDesc) }
        if status == noErr {
            _ = AEDeterminePermissionToAutomateTarget(&aeDesc, typeWildCard, typeWildCard, true)
        }
    }

    /// 通过 Finder AppleScript 实时读取系统废纸篓（兼顾本地 ~/.Trash 与 iCloud Trash，并穿透 macOS TCC 限制）
    static func trashURLsFromFinder(showHidden: Bool = false) -> [URL] {
        if !hasFinderAutomationPermission() {
            requestFinderAutomationPermission()
        }
        let script = "tell application \"Finder\" to get URL of every item of trash"
        guard let appleScript = NSAppleScript(source: script) else { return [] }
        var error: NSDictionary?
        let descriptor = appleScript.executeAndReturnError(&error)
        if let error {
            NSLog("Maple: trashURLsFromFinder error: %@", error)
            return []
        }
        var urls: [URL] = []
        let count = descriptor.numberOfItems
        if count > 0 {
            for i in 1...count {
                if let itemDesc = descriptor.atIndex(i),
                   let urlString = itemDesc.stringValue,
                   let url = URL(string: urlString) {
                    if showHidden || !url.lastPathComponent.hasPrefix(".") {
                        urls.append(url)
                    }
                }
            }
        }
        return urls
    }

    /// 读取目录内容（不递归）。
    static func contents(of directory: URL, showHidden: Bool) -> [FileItem] {
        var options: FileManager.DirectoryEnumerationOptions = []
        if !showHidden { options.insert(.skipsHiddenFiles) }

        // 1. 如果是废纸篓
        if isTrash(url: directory) {
            // 优先尝试 FileManager 直接读取
            do {
                let urls = try FileManager.default.contentsOfDirectory(
                    at: directory,
                    includingPropertiesForKeys: resourceKeys,
                    options: options
                )
                // 只要直接读取成功（哪怕废纸篓为空），即可直接返回
                return urls.compactMap(FileItem.init(url:))
            } catch {
                // 直接读取受限（macOS TCC 隐私保护未授权完全磁盘），回退到通过 Finder 读取
                let trashURLs = trashURLsFromFinder(showHidden: showHidden)
                return trashURLs.compactMap(FileItem.init(url:))
            }
        }

        // 2. 常规目录读取
        if let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: resourceKeys,
            options: options
        ) {
            return urls.compactMap(FileItem.init(url:))
        }

        return []
    }

    static func == (lhs: FileItem, rhs: FileItem) -> Bool { lhs.url == rhs.url }
    func hash(into hasher: inout Hasher) { hasher.combine(url) }
}


// MARK: - 附加信息

/// 「所有者」「群组」这类列的取值。
///
/// 文件的扩展元数据查询（包版本号、系统注释），内部均走 NSCache，列表滚动/排序时不会反复读磁盘。
enum FileDetails {

    private static let versionCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 4000
        return cache
    }()

    private static let commentCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 4000
        return cache
    }()

    /// 读取包/应用的版本号（CFBundleShortVersionString / CFBundleVersion）。
    static func version(of url: URL, isPackage: Bool) -> String {
        guard isPackage else { return "" }
        let key = url.path as NSString
        if let cached = versionCache.object(forKey: key) {
            return cached as String
        }
        var result = ""
        if let info = Bundle(url: url)?.infoDictionary {
            if let short = info["CFBundleShortVersionString"] as? String, !short.isEmpty {
                result = short
            } else if let build = info["CFBundleVersion"] as? String, !build.isEmpty {
                result = build
            }
        }
        versionCache.setObject(result as NSString, forKey: key)
        return result
    }

    /// 读取文件的系统注释（com.apple.metadata:kMDItemFinderComment 扩展属性）。
    static func finderComment(of url: URL) -> String {
        let key = url.path as NSString
        if let cached = commentCache.object(forKey: key) {
            return cached as String
        }
        let attrName = "com.apple.metadata:kMDItemFinderComment"
        var result = ""
        let length = getxattr(url.path, attrName, nil, 0, 0, 0)
        if length > 0 {
            var data = Data(count: length)
            let readLen = data.withUnsafeMutableBytes { buf in
                getxattr(url.path, attrName, buf.baseAddress, length, 0, 0)
            }
            if readLen > 0 {
                if let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? String {
                    result = plist.trimmingCharacters(in: .whitespacesAndNewlines)
                } else if let str = String(data: data, encoding: .utf8) {
                    result = str.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        commentCache.setObject(result as NSString, forKey: key)
        return result
    }

    /// 写入文件的系统注释（com.apple.metadata:kMDItemFinderComment，与系统完全兼容）。
    @discardableResult
    static func setFinderComment(_ comment: String, for url: URL) -> Bool {
        let attrName = "com.apple.metadata:kMDItemFinderComment"
        let trimmed = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = url.path as NSString

        if trimmed.isEmpty {
            let res = removexattr(url.path, attrName, 0)
            commentCache.setObject("" as NSString, forKey: key)
            return res == 0 || errno == ENOATTR
        }

        guard let data = try? PropertyListSerialization.data(
            fromPropertyList: trimmed,
            format: .binary,
            options: 0
        ) else {
            return false
        }

        let res = data.withUnsafeBytes { buf in
            setxattr(url.path, attrName, buf.baseAddress, data.count, 0, 0)
        }
        if res == 0 {
            commentCache.setObject(trimmed as NSString, forKey: key)
            return true
        }
        return false
    }
}

// MARK: - 图标缓存

/// 图标按「类型 / 扩展名」缓存（NSCache），同扩展名只取一次 NSWorkspace 图标；
/// 仅 .app 等包和特殊无扩展名文件按路径缓存。避免在表格滚动或网格渲染时反复阻塞主线程读磁盘。
final class IconCache {
    static let shared = IconCache()

    private let cache = NSCache<NSString, NSImage>()
    private let kindCache = NSCache<NSString, NSString>()
    private let mediaThumbCache = NSCache<NSString, NSImage>()
    private var pendingThumbCallbacks: [String: [(NSImage?) -> Void]] = [:]
    private let thumbLock = NSLock()
    private let folderIcon = NSWorkspace.shared.icon(for: .folder)
    private let fileIcon = NSWorkspace.shared.icon(for: .data)

    private static let mediaExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff", "avif",
        "mp4", "mov", "m4v", "mkv", "avi", "webm", "flv", "wmv", "ts", "mts"
    ]

    init() {
        cache.countLimit = 2000
        kindCache.countLimit = 2000
        mediaThumbCache.countLimit = 800
    }

    static func isMediaThumbnailCandidate(_ item: FileItem) -> Bool {
        guard !item.isDirectory && !item.isPackage else { return false }
        if let ct = item.contentType,
           (ct.conforms(to: .image) || ct.conforms(to: .movie) || ct.conforms(to: .video)) {
            return true
        }
        return mediaExtensions.contains(item.url.pathExtension.lowercased())
    }

    private func mediaCacheKey(for item: FileItem, maxDimension: CGFloat) -> String {
        let bucket = maxDimension <= 36 ? "s" : "l"
        return "\(bucket):\(item.url.path):\(Int(item.modified.timeIntervalSince1970))"
    }

    func cachedMediaThumbnail(for item: FileItem, maxDimension: CGFloat) -> NSImage? {
        guard Self.isMediaThumbnailCandidate(item) else { return nil }
        let key = mediaCacheKey(for: item, maxDimension: maxDimension) as NSString
        return mediaThumbCache.object(forKey: key)
    }

    /// 异步生成图片缩略图或视频第一帧缩略图（带缓存与并发去重，滚动流畅不卡顿）。
    func requestMediaThumbnail(for item: FileItem,
                               maxDimension: CGFloat,
                               scale: CGFloat = NSScreen.main?.backingScaleFactor ?? 2.0,
                               completion: @escaping (NSImage?) -> Void) {
        guard Self.isMediaThumbnailCandidate(item) else { return }
        let key = mediaCacheKey(for: item, maxDimension: maxDimension)
        if let hit = mediaThumbCache.object(forKey: key as NSString) {
            completion(hit)
            return
        }

        thumbLock.lock()
        if var list = pendingThumbCallbacks[key] {
            list.append(completion)
            pendingThumbCallbacks[key] = list
            thumbLock.unlock()
            return
        }
        pendingThumbCallbacks[key] = [completion]
        thumbLock.unlock()

        let dim = maxDimension <= 36 ? CGFloat(48) : min(256, max(128, maxDimension * 1.5))
        let req = QLThumbnailGenerator.Request(
            fileAt: item.url,
            size: CGSize(width: dim, height: dim),
            scale: max(1, scale),
            representationTypes: .thumbnail
        )
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { [weak self] rep, _ in
            guard let self else { return }
            let img = rep?.nsImage
            if let img {
                self.mediaThumbCache.setObject(img, forKey: key as NSString)
            }
            self.thumbLock.lock()
            let callbacks = self.pendingThumbCallbacks.removeValue(forKey: key) ?? []
            self.thumbLock.unlock()
            DispatchQueue.main.async {
                for cb in callbacks {
                    cb(img)
                }
            }
        }
    }

    /// 统一为任意视图（列表/图标/分栏）设置文件图标，并在命中媒体文件时异步替换为图片缩略图或视频首帧（内置防单元格复用错位校验）。
    func applyIconOrThumbnail(for item: FileItem,
                              maxDimension: CGFloat,
                              to imageView: NSImageView,
                              currentURL: @escaping () -> URL?) {
        if let cachedThumb = cachedMediaThumbnail(for: item, maxDimension: maxDimension) {
            imageView.image = cachedThumb
            return
        }
        imageView.image = icon(for: item)
        guard Self.isMediaThumbnailCandidate(item) else { return }
        let targetURL = item.url
        let scale = imageView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        requestMediaThumbnail(for: item, maxDimension: maxDimension, scale: scale) { [weak imageView] img in
            guard let imageView, let img, currentURL() == targetURL else { return }
            imageView.image = img
        }
    }

    /// 内存级快速类型描述（避免搜索结果列表为成百上千个结果逐个发起磁盘 resourceValues 查询）。
    func kindDescription(forName name: String, isDirectory: Bool, isPackage: Bool) -> String {
        if isDirectory && !isPackage {
            return "文件夹"
        }
        let ext = (name as NSString).pathExtension.lowercased()
        if isPackage {
            if ext == "app" { return "应用程序" }
            if ext.isEmpty { return "包" }
        }
        guard !ext.isEmpty else { return "文稿" }
        let key = ext as NSString
        if let cached = kindCache.object(forKey: key) {
            return cached as String
        }
        let desc = UTType(filenameExtension: ext)?.localizedDescription ?? "\(ext.uppercased()) 文件"
        kindCache.setObject(desc as NSString, forKey: key)
        return desc
    }

    /// 过滤掉第三方应用 .icns 中可能损坏的低清 @1x 图层（例如将 16x16 误塞入 128pt @1x 槽位），仅保留高清 @2x Retina 图层
    static func preferRetinaRepresentations(_ icon: NSImage) -> NSImage {
        let hiRes = icon.representations.filter { $0.pixelsWide >= Int($0.size.width * 2) }
        guard !hiRes.isEmpty, hiRes.count < icon.representations.count else { return icon }
        let clean = NSImage(size: icon.size)
        for rep in hiRes {
            clean.addRepresentation(rep)
        }
        return clean
    }

    func icon(for item: FileItem) -> NSImage {
        if item.isPackage {
            let key = item.url.path as NSString
            if let hit = cache.object(forKey: key) { return hit }
            let icon = Self.preferRetinaRepresentations(NSWorkspace.shared.icon(forFile: item.url.path))
            cache.setObject(icon, forKey: key)
            return icon
        }

        if item.isDirectory {
            return folderIcon
        }

        let ext = (item.name as NSString).pathExtension.lowercased()
        let key = (ext.isEmpty ? item.name.lowercased() : ext) as NSString
        if let hit = cache.object(forKey: key) { return hit }

        let rawIcon: NSImage
        if !ext.isEmpty, let type = UTType(filenameExtension: ext) {
            rawIcon = NSWorkspace.shared.icon(for: type)
        } else {
            rawIcon = NSWorkspace.shared.icon(forFile: item.url.path)
        }
        let icon = Self.preferRetinaRepresentations(rawIcon)
        cache.setObject(icon, forKey: key)
        return icon
    }
}

