import AppKit

public final class UpdateChecker: NSObject {
    public static let shared = UpdateChecker()

    /// 当前应用版本号
    public static var currentVersion: String {
        if let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String, !ver.isEmpty {
            return ver
        }
        return "1.2.0-beta.1"
    }

    private let repoOwner = "liceal"
    private let repoName = "maple"

    private var activePromptController: UpdatePromptWindowController?
    private var activeProgressController: OnlineUpdateProgressController?

    private override init() {
        super.init()
    }

    /// 检查更新（支持正式版 / Beta 测试版双通道：
    /// - 未开启「接收 Beta 测试版更新」时仅查询 `/releases/latest` 正式版；
    /// - 开启后查询 `/releases?per_page=10`，在正式版与预发布版中择优推送最高版本）。
    /// - Parameter isUserInitiated: 是否为用户主动点击。如果为 true，当是最新版或失败时会弹窗告知用户；若为静默后台检查则不打扰用户。
    public func checkForUpdates(isUserInitiated: Bool = true) {
        let includeBeta = AppSettings.receiveBetaUpdates
        let endpoint = includeBeta
            ? "https://api.github.com/repos/\(repoOwner)/\(repoName)/releases?per_page=10"
            : "https://api.github.com/repos/\(repoOwner)/\(repoName)/releases/latest"
        guard let url = URL(string: endpoint) else {
            return
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("Maple-App/\(UpdateChecker.currentVersion)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github.v3+json", forHTTPHeaderField: "Accept")

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self = self else { return }

            if let error = error {
                if isUserInitiated {
                    DispatchQueue.main.async {
                        self.showErrorAlert(message: "检查更新失败", detail: "网络连接异常，请检查网络后再试：\(error.localizedDescription)")
                    }
                }
                return
            }

            guard let httpResp = response as? HTTPURLResponse, httpResp.statusCode == 200, let data = data else {
                if isUserInitiated {
                    DispatchQueue.main.async {
                        self.showUpToDateAlert()
                    }
                }
                return
            }

            do {
                let rawObj = try JSONSerialization.jsonObject(with: data)
                let candidates: [[String: Any]]
                if let list = rawObj as? [[String: Any]] {
                    candidates = list.filter { ($0["draft"] as? Bool) != true }
                } else if let single = rawObj as? [String: Any] {
                    candidates = [single]
                } else {
                    candidates = []
                }

                // 在候选 Release 中选出语义化版本号最高的一条
                var bestRelease: [String: Any]?
                var bestVersion: String?
                for rel in candidates {
                    guard let tag = rel["tag_name"] as? String else { continue }
                    let ver = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
                    if let currentBest = bestVersion {
                        if self.isVersion(ver, newerThan: currentBest) {
                            bestVersion = ver
                            bestRelease = rel
                        }
                    } else {
                        bestVersion = ver
                        bestRelease = rel
                    }
                }

                if let json = bestRelease, let remoteVer = bestVersion {
                    let localVer = UpdateChecker.currentVersion.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
                    let releaseNotes = (json["body"] as? String) ?? "修复若干已知问题，提升使用体验。"
                    let htmlUrl = (json["html_url"] as? String) ?? "https://github.com/\(self.repoOwner)/\(self.repoName)/releases"

                    // 解析匹配当前架构的安装镜像资产
                    var matchedDmgUrl: URL?
                    #if arch(arm64)
                    let targetArch = "arm64"
                    #else
                    let targetArch = "x86_64"
                    #endif

                    if let assets = json["assets"] as? [[String: Any]] {
                        for asset in assets {
                            if let name = asset["name"] as? String,
                               name.hasSuffix(".dmg"),
                               name.contains(targetArch),
                               let downloadUrlStr = asset["browser_download_url"] as? String,
                               let dUrl = URL(string: downloadUrlStr) {
                                matchedDmgUrl = dUrl
                                break
                            }
                        }
                        if matchedDmgUrl == nil {
                            for asset in assets {
                                if let name = asset["name"] as? String,
                                   name.hasSuffix(".dmg"),
                                   let downloadUrlStr = asset["browser_download_url"] as? String,
                                   let dUrl = URL(string: downloadUrlStr) {
                                    matchedDmgUrl = dUrl
                                    break
                                }
                            }
                        }
                    }

                    DispatchQueue.main.async {
                        if self.isVersion(remoteVer, newerThan: localVer) {
                            self.showNewVersionAlert(newVersion: remoteVer,
                                                     currentVersion: localVer,
                                                     notes: releaseNotes,
                                                     dmgURL: matchedDmgUrl,
                                                     htmlUrl: htmlUrl)
                        } else if isUserInitiated {
                            self.showUpToDateAlert()
                        }
                    }
                } else if isUserInitiated {
                    DispatchQueue.main.async {
                        self.showUpToDateAlert()
                    }
                }
            } catch {
                if isUserInitiated {
                    DispatchQueue.main.async {
                        self.showUpToDateAlert()
                    }
                }
            }
        }.resume()
    }

    /// 语义化版本比较（支持正式版与预发布版：`1.2.0-beta.1` < `1.2.0-beta.2` < `1.2.0-rc.1` < `1.2.0`）。
    private func isVersion(_ remote: String, newerThan local: String) -> Bool {
        let r = parseSemVer(remote)
        let l = parseSemVer(local)

        let count = max(r.core.count, l.core.count)
        for i in 0..<count {
            let rv = i < r.core.count ? r.core[i] : 0
            let lv = i < l.core.count ? l.core[i] : 0
            if rv != lv { return rv > lv }
        }

        // 主版本号相同：正式版（pre == nil）高于任意预发布版
        switch (r.pre, l.pre) {
        case (nil, nil): return false
        case (nil, .some): return true
        case (.some, nil): return false
        case (.some(let rp), .some(let lp)):
            if rp.rank != lp.rank { return rp.rank > lp.rank }
            return rp.number > lp.number
        }
    }

    private func parseSemVer(_ raw: String) -> (core: [Int], pre: (rank: Int, number: Int)?) {
        let parts = raw.split(separator: "-", maxSplits: 1).map(String.init)
        let core = parts[0].split(separator: ".").compactMap { Int($0) }
        guard parts.count == 2 else { return (core, nil) }

        let tag = parts[1].lowercased()
        let rank: Int
        if tag.hasPrefix("rc") {
            rank = 3
        } else if tag.hasPrefix("beta") {
            rank = 2
        } else if tag.hasPrefix("alpha") {
            rank = 1
        } else {
            rank = 0
        }
        let digits = tag.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.first ?? 0
        return (core, (rank, digits))
    }

    private func showNewVersionAlert(newVersion: String, currentVersion: String, notes: String, dmgURL: URL?, htmlUrl: String) {
        if let existing = activePromptController {
            existing.bringToFront()
            return
        }

        let prompt = UpdatePromptWindowController(
            newVersion: newVersion,
            currentVersion: currentVersion,
            notes: notes,
            onUpdate: { [weak self] in
                self?.activePromptController = nil
                if let dmgURL {
                    self?.startOnlineUpdate(newVersion: newVersion, dmgURL: dmgURL, fallbackURL: htmlUrl)
                } else if let url = URL(string: htmlUrl) {
                    NSWorkspace.shared.open(url)
                }
            },
            onDismiss: { [weak self] in
                self?.activePromptController = nil
            }
        )
        activePromptController = prompt
        prompt.show()
    }

    public func startOnlineUpdate(newVersion: String, dmgURL: URL, fallbackURL: String) {
        let controller = OnlineUpdateProgressController(newVersion: newVersion, dmgURL: dmgURL, fallbackURL: fallbackURL)
        self.activeProgressController = controller
        controller.start()
    }

    private func showUpToDateAlert() {
        let alert = NSAlert()
        alert.messageText = "已是最新版本".localized
        alert.informativeText = "Maple v\(UpdateChecker.currentVersion) \("目前已是最新版本，无需更新。".localized)"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "好".localized)

        if let appIcon = NSApp.applicationIconImage {
            alert.icon = appIcon
        }

        alert.runModal()
    }

    private func showErrorAlert(message: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        alert.runModal()
    }
}

// MARK: - 原生非阻塞新版本提示窗口（支持 120Hz 触摸板跟手滚动与极简 Markdown 渲染）

private final class UpdatePromptWindowController: NSObject, NSWindowDelegate {

    private final class FlippedContentView: NSView {
        override var isFlipped: Bool { true }
    }

    private let newVersion: String
    private let currentVersion: String
    private let notes: String
    private let onUpdate: () -> Void
    private let onDismiss: () -> Void

    private var window: NSWindow?
    private var didFinish = false

    init(newVersion: String,
         currentVersion: String,
         notes: String,
         onUpdate: @escaping () -> Void,
         onDismiss: @escaping () -> Void) {
        self.newVersion = newVersion
        self.currentVersion = currentVersion
        self.notes = notes
        self.onUpdate = onUpdate
        self.onDismiss = onDismiss
        super.init()
    }

    func show() {
        let win = buildWindow()
        self.window = win
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func bringToFront() {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func buildWindow() -> NSWindow {
        let winWidth: CGFloat = 460
        let pad: CGFloat = 20
        let iconSize: CGFloat = 52
        let bodyMaxHeight: CGFloat = 230
        let scrollerGutter: CGFloat = 14

        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let scrollWidth = winWidth - pad * 2
        let textWidth = scrollWidth - scrollerGutter

        // 预先构建并测量无框 Markdown 内容高度，滚动期间零重排
        var scrollView: OverlayScrollView?
        var bodyHeight: CGFloat = 0
        if !trimmedNotes.isEmpty {
            let attributed = Self.renderMarkdown(trimmedNotes)
            let label = NSTextField(labelWithAttributedString: attributed)
            label.isEditable = false
            label.isSelectable = true
            // 必须开启 allowsEditingTextAttributes，否则点击激活 Field Editor 时 AppKit 会把富文本降级成纯文本
            label.allowsEditingTextAttributes = true
            label.isBordered = false
            label.drawsBackground = false
            label.usesSingleLineMode = false
            label.lineBreakMode = .byWordWrapping
            label.maximumNumberOfLines = 0
            label.preferredMaxLayoutWidth = textWidth
            label.wantsLayer = true

            let fitted = label.sizeThatFits(NSSize(width: textWidth, height: .greatestFiniteMagnitude))
            let docHeight = max(ceil(fitted.height) + 4, 20)
            bodyHeight = min(docHeight, bodyMaxHeight)

            let docView = FlippedContentView(frame: NSRect(x: 0, y: 0, width: scrollWidth, height: docHeight))
            docView.wantsLayer = true
            label.frame = NSRect(x: 0, y: 0, width: textWidth, height: docHeight)
            docView.addSubview(label)

            let sv = OverlayScrollView(frame: NSRect(x: 0, y: 0, width: scrollWidth, height: bodyHeight))
            sv.scrollerTone = .sidebar
            sv.translatesAutoresizingMaskIntoConstraints = false
            sv.drawsBackground = false
            sv.borderType = NSBorderType.noBorder
            sv.hasVerticalScroller = docHeight > bodyMaxHeight
            sv.hasHorizontalScroller = false
            sv.verticalScrollElasticity = .automatic
            sv.documentView = docView
            docView.scroll(NSPoint.zero)
            scrollView = sv
        }

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: winWidth, height: 200),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.standardWindowButton(.closeButton)?.isHidden = true
        win.standardWindowButton(.miniaturizeButton)?.isHidden = true
        win.standardWindowButton(.zoomButton)?.isHidden = true
        win.delegate = self

        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        win.contentView = root

        // 1. 顶部：App 图标 + 标题 + 版本对比（Auto Layout 自适应当前系统字体度量）
        let iconView = NSImageView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.image = NSApp.applicationIconImage

        let titleLabel = NSTextField(labelWithString: String(format: "发现新版本 Maple v%@ 🍁".localized, newVersion))
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 15, weight: .bold)
        titleLabel.textColor = .labelColor

        let versionLabel = NSTextField(labelWithString: "\("当前版本：".localized)v\(currentVersion)  →  \("最新版本：".localized)v\(newVersion)")
        versionLabel.translatesAutoresizingMaskIntoConstraints = false
        versionLabel.font = .systemFont(ofSize: 12)
        versionLabel.textColor = .secondaryLabelColor

        let headerTextStack = NSStackView(views: [titleLabel, versionLabel])
        headerTextStack.translatesAutoresizingMaskIntoConstraints = false
        headerTextStack.orientation = .vertical
        headerTextStack.alignment = .leading
        headerTextStack.spacing = 4

        let headerRow = NSStackView(views: [iconView, headerTextStack])
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 14
        root.addSubview(headerRow)

        // 2. 底部按钮区：完全交给当前 macOS 版本的 NSButton 固有尺寸与系统语义间距 API
        let laterButton = NSButton(title: "稍后提示".localized, target: self, action: #selector(handleDismiss))
        laterButton.translatesAutoresizingMaskIntoConstraints = false
        laterButton.bezelStyle = .rounded
        laterButton.keyEquivalent = "\u{1b}"

        let updateButton = NSButton(title: "在线更新".localized, target: self, action: #selector(handleUpdate))
        updateButton.translatesAutoresizingMaskIntoConstraints = false
        updateButton.bezelStyle = .rounded
        updateButton.keyEquivalent = "\r"

        root.addSubview(laterButton)
        root.addSubview(updateButton)

        var constraints: [NSLayoutConstraint] = [
            root.widthAnchor.constraint(equalToConstant: winWidth),

            iconView.widthAnchor.constraint(equalToConstant: iconSize),
            iconView.heightAnchor.constraint(equalToConstant: iconSize),

            headerRow.topAnchor.constraint(equalTo: root.topAnchor, constant: pad),
            headerRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: pad),
            headerRow.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -pad),

            // 按钮按当前系统版本自动等宽、使用系统官方标准间距与基线对齐
            laterButton.widthAnchor.constraint(equalTo: updateButton.widthAnchor),
            updateButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 72),
            updateButton.leadingAnchor.constraint(equalToSystemSpacingAfter: laterButton.trailingAnchor, multiplier: 1.0),
            laterButton.firstBaselineAnchor.constraint(equalTo: updateButton.firstBaselineAnchor),
            updateButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -pad),
            updateButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -pad)
        ]

        if let sv = scrollView {
            root.addSubview(sv)
            constraints.append(contentsOf: [
                sv.topAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: 14),
                sv.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: pad),
                sv.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -pad),
                sv.heightAnchor.constraint(equalToConstant: bodyHeight),
                updateButton.topAnchor.constraint(equalToSystemSpacingBelow: sv.bottomAnchor, multiplier: 1.5)
            ])
        } else {
            constraints.append(
                updateButton.topAnchor.constraint(equalToSystemSpacingBelow: headerRow.bottomAnchor, multiplier: 1.5)
            )
        }

        NSLayoutConstraint.activate(constraints)
        root.layoutSubtreeIfNeeded()
        win.setContentSize(root.fittingSize)
        return win
    }

    @objc private func handleUpdate() {
        guard !didFinish else { return }
        didFinish = true
        window?.close()
        window = nil
        onUpdate()
    }

    @objc private func handleDismiss() {
        guard !didFinish else { return }
        didFinish = true
        window?.close()
        window = nil
        onDismiss()
    }

    func windowWillClose(_ notification: Notification) {
        guard !didFinish else { return }
        didFinish = true
        window = nil
        onDismiss()
    }

    /// 极简快速 Markdown → `NSAttributedString`（系统原生解析，自动适配浅/深色模式）。
    private static func renderMarkdown(_ markdown: String) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let baseFont = NSFont.systemFont(ofSize: 12.5)
        let boldFont = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        let codeFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        let headingFont = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")

        for (index, rawLine) in lines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            let isLast = (index == lines.count - 1)
            let suffix = isLast ? "" : "\n"

            if trimmed.isEmpty {
                result.append(NSAttributedString(string: suffix, attributes: [.font: NSFont.systemFont(ofSize: 6)]))
                continue
            }

            let isHeading = trimmed.hasPrefix("#")
            var content = trimmed
            if isHeading {
                content = String(trimmed.drop(while: { $0 == "#" || $0 == " " }))
            } else if content.hasPrefix("- ") || content.hasPrefix("* ") {
                content = "• " + content.dropFirst(2)
            }

            let para = NSMutableParagraphStyle()
            para.lineSpacing = 3
            para.paragraphSpacing = isHeading ? 6 : 4
            if !isHeading && content.hasPrefix("• ") {
                para.headIndent = 12
                para.firstLineHeadIndent = 0
            }

            let lineAttr: NSMutableAttributedString
            if #available(macOS 12.0, *),
               let parsed = try? AttributedString(markdown: content, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                lineAttr = NSMutableAttributedString(attributedString: NSAttributedString(parsed))
            } else {
                lineAttr = NSMutableAttributedString(string: content)
            }

            let fullRange = NSRange(location: 0, length: lineAttr.length)
            lineAttr.addAttribute(.foregroundColor, value: NSColor.labelColor, range: fullRange)
            lineAttr.addAttribute(.paragraphStyle, value: para, range: fullRange)
            lineAttr.enumerateAttribute(.font, in: fullRange, options: []) { value, range, _ in
                if isHeading {
                    lineAttr.addAttribute(.font, value: headingFont, range: range)
                } else if let existing = value as? NSFont {
                    let traits = NSFontManager.shared.traits(of: existing)
                    if traits.contains(.boldFontMask) {
                        lineAttr.addAttribute(.font, value: boldFont, range: range)
                    } else if existing.isFixedPitch {
                        lineAttr.addAttribute(.font, value: codeFont, range: range)
                    } else {
                        lineAttr.addAttribute(.font, value: baseFont, range: range)
                    }
                } else {
                    lineAttr.addAttribute(.font, value: baseFont, range: range)
                }
            }

            result.append(lineAttr)
            if !suffix.isEmpty {
                result.append(NSAttributedString(string: suffix, attributes: [.font: baseFont]))
            }
        }
        return result
    }
}

// MARK: - 在线更新下载与自动替换重启进度控制器

private final class OnlineUpdateProgressController: NSObject, URLSessionDownloadDelegate {

    private let newVersion: String
    private let dmgURL: URL
    private let fallbackURL: String

    private var window: NSWindow?
    private var progressIndicator: NSProgressIndicator?
    private var statusLabel: NSTextField?
    private var downloadTask: URLSessionDownloadTask?
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    init(newVersion: String, dmgURL: URL, fallbackURL: String) {
        self.newVersion = newVersion
        self.dmgURL = dmgURL
        self.fallbackURL = fallbackURL
        super.init()
    }

    func start() {
        buildWindow()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        let task = session.downloadTask(with: dmgURL)
        self.downloadTask = task
        task.resume()
    }

    private func buildWindow() {
        let winWidth: CGFloat = 420
        let pad: CGFloat = 20

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: winWidth, height: 150),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "在线更新 Maple".localized
        win.isReleasedWhenClosed = false

        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        win.contentView = root

        let iconView = NSImageView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = NSApp.applicationIconImage ?? NSImage(systemSymbolName: "leaf.fill", accessibilityDescription: nil)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        root.addSubview(iconView)

        let titleLabel = NSTextField(labelWithString: "正在下载 Maple v\(newVersion)…")
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        root.addSubview(titleLabel)

        let status = NSTextField(labelWithString: "准备下载更新包…")
        status.translatesAutoresizingMaskIntoConstraints = false
        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        root.addSubview(status)
        self.statusLabel = status

        let progress = NSProgressIndicator()
        progress.translatesAutoresizingMaskIntoConstraints = false
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 100
        progress.doubleValue = 0
        root.addSubview(progress)
        self.progressIndicator = progress

        let cancelBtn = NSButton(title: "取消".localized, target: self, action: #selector(cancelClicked))
        cancelBtn.translatesAutoresizingMaskIntoConstraints = false
        cancelBtn.bezelStyle = .rounded
        cancelBtn.keyEquivalent = "\u{1b}"
        root.addSubview(cancelBtn)

        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: winWidth),

            iconView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: pad),
            iconView.topAnchor.constraint(equalTo: root.topAnchor, constant: pad),
            iconView.widthAnchor.constraint(equalToConstant: 48),
            iconView.heightAnchor.constraint(equalToConstant: 48),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 14),
            titleLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -pad),
            titleLabel.topAnchor.constraint(equalTo: iconView.topAnchor, constant: 2),

            status.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            status.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),

            progress.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            progress.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 12),

            cancelBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 72),
            cancelBtn.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -pad),
            cancelBtn.topAnchor.constraint(equalToSystemSpacingBelow: progress.bottomAnchor, multiplier: 1.5),
            cancelBtn.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -pad)
        ])

        root.layoutSubtreeIfNeeded()
        win.setContentSize(root.fittingSize)
        win.center()
        self.window = win
    }

    @objc private func cancelClicked() {
        downloadTask?.cancel()
        window?.close()
        window = nil
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 {
            let percent = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) * 100.0
            progressIndicator?.isIndeterminate = false
            progressIndicator?.doubleValue = percent

            let writtenMB = Double(totalBytesWritten) / (1024 * 1024)
            let totalMB = Double(totalBytesExpectedToWrite) / (1024 * 1024)
            statusLabel?.stringValue = String(format: "已下载 %.1f MB / %.1f MB (%.0f%%)", writtenMB, totalMB, percent)
        } else {
            progressIndicator?.isIndeterminate = true
            progressIndicator?.startAnimation(nil)
            let writtenMB = Double(totalBytesWritten) / (1024 * 1024)
            statusLabel?.stringValue = String(format: "已下载 %.1f MB", writtenMB)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // 保存下载的临时文件
        let tempDmg = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Maple_Update_\(UUID().uuidString).dmg")
        do {
            try? FileManager.default.removeItem(at: tempDmg)
            try FileManager.default.moveItem(at: location, to: tempDmg)
        } catch {
            showInstallError("无法保存更新文件：\(error.localizedDescription)")
            return
        }

        DispatchQueue.main.async {
            self.progressIndicator?.isIndeterminate = true
            self.progressIndicator?.startAnimation(nil)
            self.statusLabel?.stringValue = "下载完成，正在安装更新并准备重启…"
        }

        // 异步挂载并准备更新重启
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            self.installAndRelaunch(dmgPath: tempDmg.path)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error = error as? NSError, error.code != NSURLErrorCancelled else { return }
        DispatchQueue.main.async {
            self.showInstallError("下载更新失败：\(error.localizedDescription)")
        }
    }

    private func installAndRelaunch(dmgPath: String) {
        // 1. 挂载 DMG 获取挂载点
        let mountTask = Process()
        mountTask.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        mountTask.arguments = ["attach", "-nobrowse", "-readonly", "-plist", dmgPath]
        let outPipe = Pipe()
        mountTask.standardOutput = outPipe
        mountTask.standardError = Pipe()

        do {
            try mountTask.run()
            mountTask.waitUntilExit()
        } catch {
            showInstallError("挂载更新镜像失败：\(error.localizedDescription)")
            return
        }

        guard mountTask.terminationStatus == 0 else {
            showInstallError("无法读取更新安装包。")
            return
        }

        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        var mountPoint: String?
        if let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let entities = plist["system-entities"] as? [[String: Any]] {
            for entity in entities {
                if let mp = entity["mount-point"] as? String {
                    mountPoint = mp
                    break
                }
            }
        }

        guard let validMountPoint = mountPoint,
              FileManager.default.fileExists(atPath: "\(validMountPoint)/Maple.app") else {
            showInstallError("在更新镜像中未找到 Maple.app。")
            return
        }

        // 2. 确定目标被替换的应用路径
        let currentAppPath: String
        let mainBundlePath = Bundle.main.bundlePath
        if mainBundlePath.hasSuffix(".app") {
            currentAppPath = mainBundlePath
        } else if FileManager.default.fileExists(atPath: "/Applications/Maple.app") {
            currentAppPath = "/Applications/Maple.app"
        } else {
            currentAppPath = mainBundlePath
        }

        let pid = ProcessInfo.processInfo.processIdentifier

        // 3. 编写无缝替换并重启的后台守护脚本
        let scriptPath = "/tmp/maple_updater_\(pid).sh"
        let scriptContent = """
        #!/bin/bash
        PID=\(pid)
        MOUNT_POINT="\(validMountPoint)"
        TARGET_APP="\(currentAppPath)"
        DMG_PATH="\(dmgPath)"

        # 等待旧应用完全退出
        while kill -0 "$PID" 2>/dev/null; do
            sleep 0.15
        done

        # 替换应用主体
        rm -rf "$TARGET_APP"
        cp -a "$MOUNT_POINT/Maple.app" "$TARGET_APP"

        # 卸载挂载点与清理临时文件
        /usr/bin/hdiutil detach "$MOUNT_POINT" -force >/dev/null 2>&1
        rm -f "$DMG_PATH"
        rm -f "$0"

        # 移除 Gatekeeper 隔离属性确保直接丝滑打开
        xattr -d -r com.apple.quarantine "$TARGET_APP" 2>/dev/null || true

        # 重新拉起新版应用
        open "$TARGET_APP"
        """

        do {
            try scriptContent.write(toFile: scriptPath, atomically: true, encoding: .utf8)
            let chmod = Process()
            chmod.executableURL = URL(fileURLWithPath: "/bin/chmod")
            chmod.arguments = ["+x", scriptPath]
            try chmod.run()
            chmod.waitUntilExit()

            // 4. 启动独立后台脚本
            let launcher = Process()
            launcher.executableURL = URL(fileURLWithPath: "/bin/bash")
            launcher.arguments = [scriptPath]
            try launcher.run()

            // 5. 优雅退出当前进程
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        } catch {
            showInstallError("执行更新脚本失败：\(error.localizedDescription)")
        }
    }

    private func showInstallError(_ message: String) {
        DispatchQueue.main.async {
            self.window?.close()
            self.window = nil

            let alert = NSAlert()
            alert.messageText = "在线更新异常".localized
            alert.informativeText = "\(message)\n\n\("您可以前往网页手动下载最新版本。".localized)"
            alert.alertStyle = .warning
            alert.addButton(withTitle: "前往网页".localized)
            alert.addButton(withTitle: "取消".localized)

            if alert.runModal() == .alertFirstButtonReturn {
                if let url = URL(string: self.fallbackURL) {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }
}
