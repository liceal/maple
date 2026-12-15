import AppKit

// MARK: - 磁盘文件变动全局通知

extension Notification.Name {
    /// 当有文件在磁盘上被移动、复制或删除后触发，以便各窗格与视图及时刷新
    static let filesDidChangeOnDisk = Notification.Name("MapleFilesDidChangeOnDiskNotification")
    /// 当用户切换是否显示隐藏文件设置时触发
    static let showHiddenFilesDidChange = Notification.Name("MapleShowHiddenFilesDidChangeNotification")
}

// MARK: - 跨窗格 / 跨视图文件传输核心

enum FileOperations {

    static let supportedDragTypes: [NSPasteboard.PasteboardType] = {
        var types: [NSPasteboard.PasteboardType] = [
            .fileURL,
            NSPasteboard.PasteboardType("NSFilenamesPboardType")
        ]
        for promised in NSFilePromiseReceiver.readableDraggedTypes {
            let pt = NSPasteboard.PasteboardType(promised)
            if !types.contains(pt) {
                types.append(pt)
            }
        }
        return types
    }()

    private static let filePromiseQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.maple.filePromiseReceiver"
        q.qualityOfService = .userInitiated
        return q
    }()

    /// 判断拖拽粘贴板中是否包含延迟落盘的文件承诺（微信聊天框图片/附件、Safari 拖图、照片/邮件附件等）。
    static func hasFilePromises(in info: NSDraggingInfo) -> Bool {
        info.draggingPasteboard.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil)
    }

    /// 判断拖拽粘贴板是否包含可接收的本地文件或文件承诺。
    static func canAcceptDrop(from info: NSDraggingInfo) -> Bool {
        !readURLs(from: info).isEmpty || hasFilePromises(in: info)
    }

    /// 接收微信/浏览器/邮件等外部应用拖入的文件承诺（`NSFilePromiseReceiver`），异步落盘到目标目录后刷新界面。
    @discardableResult
    static func receiveFilePromises(from info: NSDraggingInfo,
                                    into destinationDirectory: URL,
                                    onCompleted: (([URL]) -> Void)? = nil) -> Bool {
        guard let receivers = info.draggingPasteboard.readObjects(
            forClasses: [NSFilePromiseReceiver.self],
            options: nil
        ) as? [NSFilePromiseReceiver], !receivers.isEmpty else {
            return false
        }

        let group = DispatchGroup()
        let lock = NSLock()
        var receivedURLs: [URL] = []

        for receiver in receivers {
            group.enter()
            receiver.receivePromisedFiles(atDestination: destinationDirectory,
                                          options: [:],
                                          operationQueue: filePromiseQueue) { fileURL, error in
                if let error {
                    NSLog("[Maple FileOperations] File promise failed: \(error)")
                } else {
                    lock.lock()
                    receivedURLs.append(fileURL.standardizedFileURL)
                    lock.unlock()
                }
                group.leave()
            }
        }

        group.notify(queue: .main) {
            if !receivedURLs.isEmpty {
                playFileAddedSound()
                NotificationCenter.default.post(name: .filesDidChangeOnDisk, object: nil)
            }
            onCompleted?(receivedURLs)
        }
        return true
    }

    /// 判断剪贴板中是否包含可直接落盘的图片数据（截图、微信/浏览器复制图片等）。
    static func hasPasteboardImage(_ pb: NSPasteboard = .general) -> Bool {
        let imageTypes: [NSPasteboard.PasteboardType] = [
            .png,
            .tiff,
            NSPasteboard.PasteboardType("public.jpeg"),
            NSPasteboard.PasteboardType("com.compuserve.gif"),
            NSPasteboard.PasteboardType("org.webmproject.webp")
        ]
        if pb.availableType(from: imageTypes) != nil {
            return true
        }
        return pb.canReadObject(forClasses: [NSImage.self], options: nil)
    }

    /// 从剪贴板提取图片二进制数据及最合适的扩展名：
    /// 优先无损保留原始 PNG/JPEG/GIF/WebP 数据，TIFF 或通用 NSImage 转为 PNG。
    static func readPasteboardImageData(_ pb: NSPasteboard = .general) -> (data: Data, ext: String)? {
        if let png = pb.data(forType: .png), !png.isEmpty {
            return (png, "png")
        }
        let jpegType = NSPasteboard.PasteboardType("public.jpeg")
        if let jpg = pb.data(forType: jpegType), !jpg.isEmpty {
            return (jpg, "jpg")
        }
        let gifType = NSPasteboard.PasteboardType("com.compuserve.gif")
        if let gif = pb.data(forType: gifType), !gif.isEmpty {
            return (gif, "gif")
        }
        let webpType = NSPasteboard.PasteboardType("org.webmproject.webp")
        if let webp = pb.data(forType: webpType), !webp.isEmpty {
            return (webp, "webp")
        }
        if let tiff = pb.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            return (png, "png")
        }
        if let image = NSImage(pasteboard: pb),
           let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            return (png, "png")
        }
        return nil
    }

    /// 生成剪贴板粘贴图片的默认文件名（如 `图片 2026-12-09 17.30.34.png`）。
    static func defaultPastedImageName(ext: String) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let stamp = formatter.string(from: Date())
        return "\("图片".localized) \(stamp).\(ext)"
    }

    /// 从拖拽粘贴板中读取有效的本地文件 URL 列表（自动将 Finder 的 file reference URL 解析为标准路径 URL）
    static func readURLs(from info: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let nsurls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [NSURL], !nsurls.isEmpty {
            return nsurls.compactMap { ($0.filePathURL ?? ($0 as URL)) }
        }
        if let paths = info.draggingPasteboard.propertyList(forType: .init("NSFilenamesPboardType")) as? [String], !paths.isEmpty {
            return paths.map { URL(fileURLWithPath: $0) }
        }
        if let str = info.draggingPasteboard.string(forType: .fileURL), let url = URL(string: str), url.isFileURL {
            return [(url as NSURL).filePathURL ?? url]
        }
        return []
    }

    /// 根据源端允许的操作掩码与目标目录协商最终的拖拽操作（兼容访达及其他第三方应用）
    static func dragOperation(for info: NSDraggingInfo, destination: URL) -> NSDragOperation {
        let mask = info.draggingSourceOperationMask
        let wantsCopy = shouldCopy(for: info, destination: destination)
        if wantsCopy {
            if mask.contains(.copy) { return .copy }
            if mask.contains(.generic) { return .generic }
            if mask.contains(.move) { return .move }
        } else {
            if mask.contains(.move) { return .move }
            if mask.contains(.copy) { return .copy }
            if mask.contains(.generic) { return .generic }
        }
        return mask.contains(.copy) ? .copy : (mask.contains(.move) ? .move : .generic)
    }

    /// 判断拖拽放置时应当复制还是移动（与系统访达 1:1 一致）：
    /// 1. 按住 Option 键强制复制；
    /// 2. 源端仅允许复制（如微信、浏览器、照片等）时复制；
    /// 3. 按住 Command 键强制移动；
    /// 4. 同磁盘卷默认移动，跨磁盘卷（如外置硬盘/DMG）默认复制。
    static func shouldCopy(for info: NSDraggingInfo, destination: URL) -> Bool {
        let mods = NSEvent.modifierFlags
        if mods.contains(.option) {
            return true
        }
        if !info.draggingSourceOperationMask.contains(.move) {
            return true
        }
        if mods.contains(.command) {
            return false
        }
        if let first = readURLs(from: info).first {
            let srcVol = try? first.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
            let dstVol = try? destination.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
            if let srcVol, let dstVol, !srcVol.isEqual(dstVol) {
                return true
            }
        }
        return false
    }

    /// 在目标目录中生成不重名的文件 URL（若已存在则追加 " 2", " 3" 等）
    static func uniqueURL(for fileName: String, in directory: URL) -> URL {
        var candidate = directory.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: candidate.path) else { return candidate }

        let ns = fileName as NSString
        let base = ns.deletingPathExtension
        let ext = ns.pathExtension
        var idx = 2
        while true {
            let name = ext.isEmpty ? "\(base) \(idx)" : "\(base) \(idx).\(ext)"
            candidate = directory.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            idx += 1
        }
    }

    /// 执行文件移动或复制操作
    /// - Parameters:
    ///   - urls: 待移动或复制的文件 URL 列表
    ///   - destinationDirectory: 目标文件夹
    ///   - isCopy: true 为复制，false 为移动
    /// - Returns: 成功落入目标目录的文件 URL 列表
    @discardableResult
    static func transfer(urls: [URL], to destinationDirectory: URL, isCopy: Bool) -> [URL] {
        transferWithMapping(urls: urls, to: destinationDirectory, isCopy: isCopy).map(\.destination)
    }

    /// 执行文件移动或复制操作，并返回 `(source, destination)` 映射对（便于撤销栈精确还原）。
    @discardableResult
    static func transferWithMapping(urls: [URL], to destinationDirectory: URL, isCopy: Bool) -> [(source: URL, destination: URL)] {
        var movedPairs: [(source: URL, destination: URL)] = []
        let fm = FileManager.default
        let destPath = destinationDirectory.standardizedFileURL.path

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: destPath, isDirectory: &isDir), isDir.boolValue else {
            return []
        }

        for source in urls {
            let srcPath = source.standardizedFileURL.path

            // 禁止将文件夹移动/复制到自身或其子目录中
            if srcPath == destPath || destPath.hasPrefix(srcPath + "/") {
                continue
            }
            // 若为移动且已经在当前目录下，跳过
            if !isCopy && source.deletingLastPathComponent().standardizedFileURL.path == destPath {
                continue
            }

            let targetName = source.lastPathComponent
            let targetURL = uniqueURL(for: targetName, in: destinationDirectory)

            do {
                if isCopy {
                    try fm.copyItem(at: source, to: targetURL)
                } else {
                    try fm.moveItem(at: source, to: targetURL)
                }
                movedPairs.append((source: source.standardizedFileURL, destination: targetURL.standardizedFileURL))
            } catch {
                NSLog("[Maple FileOperations] Transfer failed from \(srcPath) to \(targetURL.path): \(error)")
            }
        }
        return movedPairs
    }

    /// 统一校验并执行文件重命名
    /// - Parameters:
    ///   - item: 待重命名的文件模型
    ///   - newName: 用户输入的新名称
    ///   - window: 宿主窗口（展示弹窗警报）
    ///   - onSuccess: 重命名成功后的回调（提供 oldURL 与 newURL）
    /// - Returns: 是否重命名成功
    @discardableResult
    static func performRename(item: FileItem, newName: String, window: NSWindow? = nil, onSuccess: (URL, URL) -> Void) -> Bool {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == item.name {
            return false
        }

        // 0. 长度校验（macOS APFS/HFS+ 文件系统文件名限制 255 字节，对齐访达同款提示）
        if trimmed.utf8.count > 255 {
            let alert = NSAlert()
            alert.messageText = String(format: "不能使用名称“%@”，因为它太长。".localized, trimmed)
            alert.informativeText = "请尝试使用字符较少，或不含标点符号的名称。".localized
            alert.alertStyle = .warning
            alert.addButton(withTitle: "好".localized)
            alert.runModal()
            return false
        }

        // 1. 非法字符校验（斜杠与冒号，对齐访达 RN31/RN32）
        if trimmed.contains("/") || trimmed.contains(":") {
            let alert = NSAlert()
            alert.messageText = String(format: "不能使用名称“%@”。".localized, trimmed)
            alert.informativeText = "请尝试使用字符较少，或不含标点符号的名称。".localized
            alert.alertStyle = .warning
            alert.addButton(withTitle: "好".localized)
            alert.runModal()
            return false
        }

        // 2. 保留名称校验（单独的点或点点，对齐访达 RN5）
        if trimmed == "." || trimmed == ".." {
            let alert = NSAlert()
            alert.messageText = String(format: "不能使用名称“%@”，因为它已被系统保留。".localized, trimmed)
            alert.informativeText = "请选取其他名称。".localized
            alert.alertStyle = .warning
            alert.addButton(withTitle: "好".localized)
            alert.runModal()
            return false
        }

        // 3. 点前缀隐藏文件确认与系统保留提示（对齐访达 RN4 / RN3 / RN3.1）
        let oldName = item.name
        if trimmed.hasPrefix(".") && !oldName.hasPrefix(".") {
            if !AppSettings.showHidden {
                let alert = NSAlert()
                alert.messageText = "你不能使用以点“.”开头的名称，因为这些名称已被系统预留。请选取其他名称。".localized
                alert.alertStyle = .warning
                alert.addButton(withTitle: "好".localized)
                alert.runModal()
                return false
            } else {
                let alert = NSAlert()
                alert.messageText = "你确定要使用以点“.”开头的名称吗？".localized
                alert.informativeText = "系统会将使用此类名称的项目视为不可见的文件。".localized
                alert.alertStyle = .warning
                alert.addButton(withTitle: "使用“.”".localized)
                alert.addButton(withTitle: "取消".localized)
                if alert.runModal() != .alertFirstButtonReturn {
                    return false
                }
            }
        }

        // 4. 重名校验（对齐访达 RN17）
        let oldURL = item.url
        let newURL = oldURL.deletingLastPathComponent().appendingPathComponent(trimmed)
        if newURL.path == oldURL.path { return false }

        if FileManager.default.fileExists(atPath: newURL.path) {
            let alert = NSAlert()
            alert.messageText = String(format: "名称“%@”已被占用，请选取其他名称。".localized, trimmed)
            alert.alertStyle = .warning
            alert.addButton(withTitle: "好".localized)
            alert.runModal()
            return false
        }

        // 5. 扩展名变更二次确认（对齐访达 RN12 / RN14）
        let oldExt = (oldName as NSString).pathExtension
        let newExt = (trimmed as NSString).pathExtension
        let isDirectory = item.isNavigable
        if !isDirectory && !oldExt.isEmpty && oldExt.caseInsensitiveCompare(newExt) != .orderedSame {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.informativeText = "如果进行这项更改，你的文稿可能会由另一个应用程序打开。".localized
            if newExt.isEmpty {
                alert.messageText = String(format: "你确定要移除扩展名“.%@”吗？".localized, oldExt)
                alert.addButton(withTitle: String(format: "保持 .%@", oldExt).localized)
                alert.addButton(withTitle: "移除".localized)
            } else {
                alert.messageText = String(format: "你确定要将扩展名“.%@”更改为“.%@”吗？".localized, oldExt, newExt)
                alert.addButton(withTitle: String(format: "保持 .%@", oldExt).localized)
                alert.addButton(withTitle: String(format: "使用 .%@", newExt).localized)
            }
            if alert.runModal() == .alertFirstButtonReturn {
                return false
            }
        }

        // 5. 执行文件移动（重命名）
        do {
            try FileManager.default.moveItem(at: oldURL, to: newURL)
            NotificationCenter.default.post(name: .filesDidChangeOnDisk, object: nil)
            onSuccess(oldURL, newURL)
            return true
        } catch {
            let nsErr = error as NSError
            if (nsErr.domain == NSPOSIXErrorDomain && nsErr.code == Int(ENAMETOOLONG)) ||
               (nsErr.domain == NSCocoaErrorDomain && nsErr.code == CocoaError.fileWriteInvalidFileName.rawValue && trimmed.utf8.count > 255) {
                let alert = NSAlert()
                alert.messageText = String(format: "不能使用名称“%@”，因为它太长。".localized, trimmed)
                alert.informativeText = "请尝试使用字符较少，或不含标点符号的名称。".localized
                alert.alertStyle = .warning
                alert.addButton(withTitle: "好".localized)
                alert.runModal()
            } else {
                NSAlert(error: error).runModal()
            }
            return false
        }
    }

    // MARK: - 复制副本（Duplicate）

    /// 复制所选文件/文件夹生成“副本”（支持多选与递增编号）
    @discardableResult
    static func duplicate(urls: [URL]) -> [URL] {
        var results: [URL] = []
        let fm = FileManager.default
        for url in urls {
            let dir = url.deletingLastPathComponent()
            let name = url.lastPathComponent
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            let ext = url.pathExtension
            let base = ext.isEmpty || isDir ? name : (name as NSString).deletingPathExtension

            var candidateName = ext.isEmpty || isDir ? "\(base) 副本" : "\(base) 副本.\(ext)"
            var dest = dir.appendingPathComponent(candidateName)
            var counter = 2
            while fm.fileExists(atPath: dest.path) {
                candidateName = ext.isEmpty || isDir ? "\(base) 副本 \(counter)" : "\(base) 副本 \(counter).\(ext)"
                dest = dir.appendingPathComponent(candidateName)
                counter += 1
            }

            do {
                try fm.copyItem(at: url, to: dest)
                results.append(dest)
            } catch {
                NSLog("[Maple Duplicate] Failed to duplicate \(url.path): \(error)")
            }
        }
        if !results.isEmpty {
            playFileAddedSound()
            NotificationCenter.default.post(name: .filesDidChangeOnDisk, object: nil)
        }
        return results
    }

    /// 为选中的文件/文件夹制作 macOS 原生替身（Finder Alias），命名与访达一致并自动避重。
    static func makeAlias(urls: [URL]) -> [URL] {
        var results: [URL] = []
        let fm = FileManager.default
        let aliasSuffix = "替身".localized
        for url in urls {
            let dir = url.deletingLastPathComponent()
            let name = url.lastPathComponent
            var candidateName = "\(name) \(aliasSuffix)"
            var dest = dir.appendingPathComponent(candidateName)
            var counter = 2
            while fm.fileExists(atPath: dest.path) {
                candidateName = "\(name) \(aliasSuffix) \(counter)"
                dest = dir.appendingPathComponent(candidateName)
                counter += 1
            }

            do {
                let bookmark = try url.bookmarkData(
                    options: .suitableForBookmarkFile,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                try URL.writeBookmarkData(bookmark, to: dest)
                results.append(dest)
            } catch {
                NSLog("[Maple MakeAlias] Failed to create alias for \(url.path): \(error)")
            }
        }
        if !results.isEmpty {
            playFileAddedSound()
            NotificationCenter.default.post(name: .filesDidChangeOnDisk, object: nil)
        }
        return results
    }

    // MARK: - 压缩与解压缩（Compress & Decompress）

    /// 判断指定文件是否是压缩包
    static func isArchive(url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ["zip", "tar", "gz", "tgz", "bz2", "tbz2", "xz", "txz", "7z", "rar"].contains(ext)
    }

    /// 压缩选中的文件/文件夹为 zip 压缩包
    static func compress(urls: [URL], completion: @escaping ([URL]) -> Void) {
        guard !urls.isEmpty else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            var created: [URL] = []
            let fm = FileManager.default
            let dir = urls[0].deletingLastPathComponent()

            if urls.count == 1 {
                let src = urls[0]
                let isDir = (try? src.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                let base = isDir ? src.lastPathComponent : src.deletingPathExtension().lastPathComponent
                let zipName = "\(base).zip"
                let dest = uniqueURL(for: zipName, in: dir)
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                p.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", src.path, dest.path]
                try? p.run()
                p.waitUntilExit()
                if p.terminationStatus == 0 && fm.fileExists(atPath: dest.path) {
                    created.append(dest)
                }
            } else {
                let dest = uniqueURL(for: "归档.zip", in: dir)
                let tempDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
                try? fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
                defer { try? fm.removeItem(at: tempDir) }
                for u in urls {
                    let link = tempDir.appendingPathComponent(u.lastPathComponent)
                    try? fm.copyItem(at: u, to: link)
                }
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                p.arguments = ["-c", "-k", "--sequesterRsrc", tempDir.path, dest.path]
                try? p.run()
                p.waitUntilExit()
                if p.terminationStatus == 0 && fm.fileExists(atPath: dest.path) {
                    created.append(dest)
                }
            }

            DispatchQueue.main.async {
                if !created.isEmpty {
                    playFileAddedSound()
                    NotificationCenter.default.post(name: .filesDidChangeOnDisk, object: nil)
                }
                completion(created)
            }
        }
    }

    /// 解压缩指定的归档文件到当前目录
    static func decompress(urls: [URL], completion: @escaping () -> Void) {
        guard !urls.isEmpty else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            for src in urls {
                let dir = src.deletingLastPathComponent()
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                p.arguments = ["-x", "-k", src.path, dir.path]
                try? p.run()
                p.waitUntilExit()
            }
            DispatchQueue.main.async {
                playFileAddedSound()
                NotificationCenter.default.post(name: .filesDidChangeOnDisk, object: nil)
                completion()
            }
        }
    }

    // MARK: - 直接永久删除（Delete Immediately）

    /// 直接永久删除文件/文件夹（不经过废纸篓，带确认弹窗）
    static func deleteImmediately(urls: [URL], window: NSWindow?, completion: @escaping (Bool) -> Void) {
        guard !urls.isEmpty else { return }
        let alert = NSAlert()
        let count = urls.count
        if count == 1 {
            let name = urls[0].lastPathComponent
            alert.messageText = String(format: "确定要永久删除“%@”吗？".localized, name)
            alert.informativeText = "此项目将被立即抹掉。您无法撤销此操作。".localized
        } else {
            alert.messageText = String(format: "确定要永久删除这 %d 个项目吗？".localized, count)
            alert.informativeText = "这些项目将被立即抹掉。您无法撤销此操作。".localized
        }
        alert.alertStyle = .critical
        let delBtn = alert.addButton(withTitle: "删除".localized)
        if #available(macOS 11.0, *) {
            delBtn.hasDestructiveAction = true
        }
        alert.addButton(withTitle: "取消".localized)

        let performAction = {
            DispatchQueue.global(qos: .userInitiated).async {
                let fm = FileManager.default
                var anySuccess = false
                for url in urls {
                    // 1. 尝试常规 FileManager 删除
                    do {
                        try fm.removeItem(at: url)
                    } catch {
                        // 继续尝试针对受保护目录的方案
                    }
                    if !fm.fileExists(atPath: url.path) {
                        anySuccess = true
                        continue
                    }

                    // 2. 针对废纸篓等受系统 TCC/Finder 保护的文件，通过 Finder AppleScript 彻底删除
                    #if !APP_STORE
                    let escapedPath = url.path.replacingOccurrences(of: "\\", with: "\\\\")
                                              .replacingOccurrences(of: "\"", with: "\\\"")
                    let script = """
                    tell application "Finder"
                        try
                            delete (POSIX file "\(escapedPath)" as alias)
                        end try
                    end tell
                    """
                    if let appleScript = NSAppleScript(source: script) {
                        var err: NSDictionary?
                        appleScript.executeAndReturnError(&err)
                    }
                    if !fm.fileExists(atPath: url.path) {
                        anySuccess = true
                        continue
                    }

                    // 3. 尝试解除文件锁定 (nouchg) 并强制 rm -rf 删除
                    let procUnlock = Process()
                    procUnlock.executableURL = URL(fileURLWithPath: "/usr/bin/chflags")
                    procUnlock.arguments = ["-R", "nouchg", url.path]
                    try? procUnlock.run()
                    procUnlock.waitUntilExit()

                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: "/bin/rm")
                    proc.arguments = ["-rf", url.path]
                    try? proc.run()
                    proc.waitUntilExit()

                    if !fm.fileExists(atPath: url.path) {
                        anySuccess = true
                    }
                    #endif
                }

                DispatchQueue.main.async {
                    if anySuccess {
                        playTrashSound()
                        NotificationCenter.default.post(name: .filesDidChangeOnDisk, object: nil)
                    }
                    completion(anySuccess)
                }
            }
        }

        if let window {
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn {
                    performAction()
                } else {
                    completion(false)
                }
            }
        } else {
            if alert.runModal() == .alertFirstButtonReturn {
                performAction()
            } else {
                completion(false)
            }
        }
    }

    // MARK: - 清倒废纸篓

    /// 清倒废纸篓（带二次确认弹窗与清倒音效）
    static func emptyTrash(window: NSWindow? = nil, completion: (() -> Void)? = nil) {
        #if APP_STORE
        completion?()
        return
        #else
        let alert = NSAlert()
        alert.messageText = "确定要清倒废纸篓吗？".localized
        alert.informativeText = "此操作将永久抹掉废纸篓中的所有项目，且无法撤销。".localized
        alert.alertStyle = .critical
        alert.addButton(withTitle: "清倒废纸篓".localized)
        alert.addButton(withTitle: "取消".localized)

        let performEmpty = {
            let script = "tell application \"Finder\" to empty trash"
            if let appleScript = NSAppleScript(source: script) {
                var err: NSDictionary?
                appleScript.executeAndReturnError(&err)
            }
            playEmptyTrashSound()
            NotificationCenter.default.post(name: .filesDidChangeOnDisk, object: nil)
            completion?()
        }

        if let window = window {
            alert.beginSheetModal(for: window) { resp in
                if resp == .alertFirstButtonReturn {
                    performEmpty()
                }
            }
        } else {
            if alert.runModal() == .alertFirstButtonReturn {
                performEmpty()
            }
        }
        #endif
    }

    // MARK: - 原生交互音效系统

    /// 播放新建文件 / 文件夹音效
    static func playFileAddedSound() {
        playSound(named: "FileAdded", fallbackPath: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/finder/copy.aif")
    }

    /// 播放删除文件 / 移到废纸篓音效
    static func playTrashSound() {
        playSound(named: "FileRemoved", fallbackPath: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/finder/move to trash.aif")
    }

    /// 播放清倒废纸篓音效
    static func playEmptyTrashSound() {
        playSound(named: "EmptyTrash", fallbackPath: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/finder/empty trash.aif")
    }

    private static func playSound(named name: String, fallbackPath: String? = nil) {
        // 1. 优先尝试从应用 Bundle 读取内置音效
        if let url = Bundle.main.url(forResource: name, withExtension: "aif") {
            if let sound = NSSound(contentsOf: url, byReference: true) {
                sound.play()
                return
            }
        }
        // 2. 尝试从 Resources 目录直读（开发/调试阶段）
        let localCandidate = URL(fileURLWithPath: "Resources/\(name).aif")
        if FileManager.default.fileExists(atPath: localCandidate.path) {
            if let sound = NSSound(contentsOf: localCandidate, byReference: true) {
                sound.play()
                return
            }
        }
        // 3. 兜底回退到系统同名音效
        if let fallbackPath, FileManager.default.fileExists(atPath: fallbackPath) {
            NSSound(contentsOfFile: fallbackPath, byReference: true)?.play()
        }
    }
}
