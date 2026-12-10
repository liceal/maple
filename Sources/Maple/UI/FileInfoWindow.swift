import AppKit
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// 1:1 对齐系统访达「简介」窗口（⌘I）：
/// 顶部图标/名称/大小/修改时间 + 标签输入框 + 可折叠分区（通用 / 更多信息 / 名称与扩展名 / 注释 / 打开方式 / 预览 / 共享与权限）。
final class FileInfoWindowController: NSWindowController, NSWindowDelegate, NSTextViewDelegate, NSTextFieldDelegate {

    private static var activeControllers: [String: FileInfoWindowController] = [:]

    private static let byteNumberFormatter: NumberFormatter = {
        let nf = NumberFormatter()
        nf.numberStyle = .decimal
        return nf
    }()

    private static let fullDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale.current
        df.dateStyle = .full
        df.timeStyle = .short
        return df
    }()

    private static let shortDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale.current
        df.dateStyle = .medium
        df.timeStyle = .short
        return df
    }()

    private var url: URL
    private let extraCount: Int

    private var scrollView: OverlayScrollView!
    private var stackView: NSStackView!

    // Header
    private var headerIconView: NSImageView!
    private var headerNameLabel: NSTextField!
    private var headerSizeLabel: NSTextField!
    private var headerModLabel: NSTextField!
    private var tagField: NSTextField!
    private var tagPillsStack: NSStackView!

    // General
    private var detailSizeValueLabel: NSTextField?
    private var lockedCheckbox: NSButton!

    // Name & Extension
    private var renameField: NSTextField!
    private var hideExtCheckbox: NSButton!

    // Comments
    private var commentTextView: NSTextView!
    private var initialComment: String = ""
    private var didSaveOnClose = false

    // Open With
    private var openWithPopUp: NSPopUpButton?
    private var availableAppURLs: [URL] = []

    // Preview
    private var previewImageView: NSImageView!

    // Permissions
    private var ownerPermPopUp: NSPopUpButton?
    private var groupPermPopUp: NSPopUpButton?
    private var everyonePermPopUp: NSPopUpButton?
    private var permSummaryLabel: NSTextField?

    static func show(for urls: [URL], relativeTo parentWindow: NSWindow?) {
        guard let url = urls.first else { return }
        let key = url.standardizedFileURL.path
        if let existing = activeControllers[key], let win = existing.window {
            win.makeKeyAndOrderFront(nil)
            return
        }
        let controller = FileInfoWindowController(url: url, extraCount: max(0, urls.count - 1))
        activeControllers[key] = controller
        controller.present(relativeTo: parentWindow)
    }

    private init(url: URL, extraCount: Int) {
        self.url = url
        self.extraCount = extraCount

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 520),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.minSize = NSSize(width: 280, height: 340)
        panel.maxSize = NSSize(width: 460, height: 960)
        panel.isFloatingPanel = false
        panel.isReleasedWhenClosed = false
        panel.appearance = NSApp.appearance
        panel.titlebarAppearsTransparent = false
        panel.backgroundColor = .windowBackgroundColor
        panel.isOpaque = true
        panel.representedURL = url

        let displayName = FileManager.default.displayName(atPath: url.path)
        let nameStr = displayName.isEmpty ? url.lastPathComponent : displayName
        panel.title = "“\(nameStr)”\("简介".localized)"

        super.init(window: panel)
        panel.delegate = self
        buildUI(nameStr: nameStr)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func present(relativeTo parentWindow: NSWindow?) {
        guard let win = window else { return }
        win.layoutIfNeeded()
        if let parent = parentWindow {
            let pf = parent.frame
            let wf = win.frame
            let x = pf.midX - wf.width / 2
            let y = pf.midY - wf.height / 2
            win.setFrameOrigin(NSPoint(x: x, y: y))
        } else {
            win.center()
        }
        win.makeKeyAndOrderFront(nil)
        win.makeFirstResponder(nil)
    }

    // MARK: - 构建完整 1:1 界面

    private func buildUI(nameStr: String) {
        guard let win = window else { return }

        final class FlippedInfoDocView: NSView {
            override var isFlipped: Bool { true }
        }

        let keys: Set<URLResourceKey> = [
            .isDirectoryKey, .isPackageKey, .fileSizeKey, .fileAllocatedSizeKey,
            .totalFileSizeKey, .totalFileAllocatedSizeKey,
            .contentModificationDateKey, .creationDateKey, .contentAccessDateKey,
            .localizedTypeDescriptionKey, .isSymbolicLinkKey,
            .isUserImmutableKey, .hasHiddenExtensionKey, .contentTypeKey
        ]
        let values = try? url.resourceValues(forKeys: keys)
        let isDirectory = values?.isDirectory ?? false
        let isPackage = values?.isPackage ?? false
        let kindStr = values?.localizedTypeDescription ?? (isDirectory ? "文件夹".localized : "文件".localized)

        var logicalSize: Int64?
        var diskSize: Int64?
        var needsAsyncSize = false
        if !isDirectory {
            if let s = values?.fileSize { logicalSize = Int64(s) }
            if let a = values?.fileAllocatedSize ?? values?.totalFileAllocatedSize { diskSize = Int64(a) }
        } else if let cached = BundleSizeCache.shared.size(for: url) {
            logicalSize = cached
        } else {
            needsAsyncSize = true
        }
        let shortSizeStr = logicalSize.map { Format.bytes($0) } ?? (needsAsyncSize ? "正在计算…".localized : "--")
        let detailSizeStr = formatDetailSize(logical: logicalSize, disk: diskSize, calculating: needsAsyncSize)

        let bgEffect = NSVisualEffectView()
        bgEffect.material = .windowBackground
        bgEffect.blendingMode = .behindWindow
        bgEffect.state = .followsWindowActiveState
        win.contentView = bgEffect

        let scroll = OverlayScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.scrollerTone = .sidebar
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = false
        scroll.backgroundColor = .clear
        scroll.borderType = .noBorder
        self.scrollView = scroll
        bgEffect.addSubview(scroll)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: bgEffect.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: bgEffect.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: bgEffect.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bgEffect.bottomAnchor)
        ])

        let doc = FlippedInfoDocView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = doc

        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        doc.addSubview(stack)
        self.stackView = stack

        // 1. 顶部 Header（图标 + 文件名 + 大小 + 修改时间 + 标签框）
        let headerView = buildHeaderSection(
            nameStr: nameStr,
            shortSizeStr: shortSizeStr,
            modifiedDate: values?.contentModificationDate
        )
        stack.addArrangedSubview(headerView)
        headerView.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // 2. 通用（默认展开）
        let generalContent = buildGeneralContent(
            kindStr: kindStr,
            detailSizeStr: detailSizeStr,
            created: values?.creationDate,
            modified: values?.contentModificationDate,
            isPackage: isPackage,
            isLocked: values?.isUserImmutable ?? false,
            isSymlink: values?.isSymbolicLink ?? false
        )
        let generalSection = CollapsibleInfoSection(title: "通用：".localized, initiallyExpanded: true, contentView: generalContent)
        stack.addArrangedSubview(generalSection)
        generalSection.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // 3. 更多信息（默认展开）
        let moreContent = buildMoreInfoContent(lastOpened: values?.contentAccessDate)
        let moreSection = CollapsibleInfoSection(title: "更多信息：".localized, initiallyExpanded: true, contentView: moreContent)
        stack.addArrangedSubview(moreSection)
        moreSection.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // 4. 名称与扩展名（默认折叠）
        let nameContent = buildNameExtensionContent(hasHiddenExtension: values?.hasHiddenExtension ?? false, isDirectory: isDirectory && !isPackage)
        let nameSection = CollapsibleInfoSection(title: "名称与扩展名：".localized, initiallyExpanded: false, contentView: nameContent)
        stack.addArrangedSubview(nameSection)
        nameSection.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // 5. 注释（默认折叠）
        let commentsContent = buildCommentsContent()
        let commentsSection = CollapsibleInfoSection(title: "注释：".localized, initiallyExpanded: false, contentView: commentsContent)
        stack.addArrangedSubview(commentsSection)
        commentsSection.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // 6. 打开方式（仅文件显示，默认折叠）
        if !isDirectory {
            let openWithContent = buildOpenWithContent(contentType: values?.contentType)
            let openWithSection = CollapsibleInfoSection(title: "打开方式：".localized, initiallyExpanded: false, contentView: openWithContent)
            stack.addArrangedSubview(openWithSection)
            openWithSection.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        // 7. 预览（默认折叠）
        let previewContent = buildPreviewContent()
        let previewSection = CollapsibleInfoSection(title: "预览：".localized, initiallyExpanded: false, contentView: previewContent)
        stack.addArrangedSubview(previewSection)
        previewSection.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // 8. 共享与权限（默认折叠）
        let permContent = buildPermissionsContent()
        let permSection = CollapsibleInfoSection(title: "共享与权限：".localized, initiallyExpanded: false, contentView: permContent)
        stack.addArrangedSubview(permSection)
        permSection.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        NSLayoutConstraint.activate([
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -10)
        ])

        loadPreviewThumbnail()
        if needsAsyncSize {
            let targetURL = url
            BundleSizeCache.shared.requestSize(for: targetURL) { [weak self] size in
                guard let self, self.url == targetURL else { return }
                self.headerSizeLabel.stringValue = Format.bytes(size)
                self.detailSizeValueLabel?.stringValue = self.formatDetailSize(logical: size, disk: nil, calculating: false)
            }
        }
    }

    // MARK: - 1. 顶部 Header + 标签框

    private func buildHeaderSection(nameStr: String, shortSizeStr: String, modifiedDate: Date?) -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        let iconView = NSImageView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 36, height: 36)
        iconView.image = icon
        iconView.imageScaling = .scaleProportionallyDown
        self.headerIconView = iconView

        let nameLabel = NSTextField(labelWithString: nameStr)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        self.headerNameLabel = nameLabel

        let sizeLabel = NSTextField(labelWithString: shortSizeStr)
        sizeLabel.translatesAutoresizingMaskIntoConstraints = false
        sizeLabel.font = .systemFont(ofSize: 13, weight: .regular)
        sizeLabel.textColor = .labelColor
        sizeLabel.alignment = .right
        sizeLabel.setContentHuggingPriority(.required, for: .horizontal)
        sizeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        self.headerSizeLabel = sizeLabel

        let modStr = modifiedDate.map { "\("修改时间".localized)：\(formatShortDate($0))" } ?? ""
        let modLabel = NSTextField(labelWithString: modStr)
        modLabel.translatesAutoresizingMaskIntoConstraints = false
        modLabel.font = .systemFont(ofSize: 11)
        modLabel.textColor = .secondaryLabelColor
        modLabel.lineBreakMode = .byTruncatingTail
        self.headerModLabel = modLabel

        // 标签框（对齐访达白色圆角框 + 已有标签胶囊 + 输入新标签）
        let tagBox = NSView()
        tagBox.translatesAutoresizingMaskIntoConstraints = false
        tagBox.wantsLayer = true
        tagBox.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        tagBox.layer?.cornerRadius = 4
        tagBox.layer?.borderWidth = 1
        tagBox.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor

        let pillsStack = NSStackView()
        pillsStack.translatesAutoresizingMaskIntoConstraints = false
        pillsStack.orientation = .horizontal
        pillsStack.alignment = .centerY
        pillsStack.spacing = 4
        self.tagPillsStack = pillsStack

        let input = NSTextField()
        input.translatesAutoresizingMaskIntoConstraints = false
        input.isBordered = false
        input.isBezeled = false
        input.drawsBackground = false
        input.focusRingType = .none
        input.font = .systemFont(ofSize: 11.5)
        input.placeholderString = "添加标签…".localized
        input.target = self
        input.action = #selector(tagInputSubmitted)
        self.tagField = input

        tagBox.addSubview(pillsStack)
        tagBox.addSubview(input)

        container.addSubview(iconView)
        container.addSubview(nameLabel)
        container.addSubview(sizeLabel)
        container.addSubview(modLabel)
        container.addSubview(tagBox)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            iconView.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            iconView.widthAnchor.constraint(equalToConstant: 34),
            iconView.heightAnchor.constraint(equalToConstant: 34),

            nameLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 10),
            nameLabel.topAnchor.constraint(equalTo: iconView.topAnchor, constant: 1),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: sizeLabel.leadingAnchor, constant: -8),

            sizeLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            sizeLabel.firstBaselineAnchor.constraint(equalTo: nameLabel.firstBaselineAnchor),

            modLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            modLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            modLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),

            tagBox.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 10),
            tagBox.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
            tagBox.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10),
            tagBox.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10),
            tagBox.heightAnchor.constraint(greaterThanOrEqualToConstant: 26),

            pillsStack.leadingAnchor.constraint(equalTo: tagBox.leadingAnchor, constant: 6),
            pillsStack.centerYAnchor.constraint(equalTo: tagBox.centerYAnchor),

            input.leadingAnchor.constraint(equalTo: pillsStack.trailingAnchor, constant: 4),
            input.trailingAnchor.constraint(equalTo: tagBox.trailingAnchor, constant: -6),
            input.centerYAnchor.constraint(equalTo: tagBox.centerYAnchor)
        ])

        refreshTagPills()
        return container
    }

    private func refreshTagPills() {
        for view in tagPillsStack.arrangedSubviews {
            tagPillsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let tags = Tags.tags(for: url)
        for tagName in tags {
            let pill = NSButton(title: tagName, target: self, action: #selector(removeTagPillClicked(_:)))
            pill.bezelStyle = .inline
            pill.controlSize = .small
            pill.font = .systemFont(ofSize: 10.5)
            pill.image = Tags.dotImage(color: Tags.color(named: tagName, on: url), diameter: 7)
            pill.imagePosition = .imageLeading
            pill.toolTip = "点击移除标签".localized
            tagPillsStack.addArrangedSubview(pill)
        }
    }

    @objc private func tagInputSubmitted() {
        let name = tagField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        Tags.addTag(tag: name, to: url)
        tagField.stringValue = ""
        refreshTagPills()
        NotificationCenter.default.post(name: .tagsDidChange, object: nil)
        NotificationCenter.default.post(name: .filesDidChangeOnDisk, object: nil)
    }

    @objc private func removeTagPillClicked(_ sender: NSButton) {
        Tags.removeTag(from: url, tag: sender.title)
        refreshTagPills()
        NotificationCenter.default.post(name: .tagsDidChange, object: nil)
        NotificationCenter.default.post(name: .filesDidChangeOnDisk, object: nil)
    }

    // MARK: - 2. 通用

    private func buildGeneralContent(
        kindStr: String,
        detailSizeStr: String,
        created: Date?,
        modified: Date?,
        isPackage: Bool,
        isLocked: Bool,
        isSymlink: Bool
    ) -> NSView {
        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4

        var rows: [(String, String)] = [
            ("种类".localized, kindStr),
            ("大小".localized, detailSizeStr),
            ("位置".localized, formattedBreadcrumbPath(for: url.deletingLastPathComponent()))
        ]
        if let created {
            rows.append(("创建时间".localized, formatFullDate(created)))
        }
        if let modified {
            rows.append(("修改时间".localized, formatFullDate(modified)))
        }
        let version = FileDetails.version(of: url, isPackage: isPackage)
        if !version.isEmpty {
            rows.append(("版本".localized, version))
        }
        if isSymlink {
            let target = (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) ?? "?"
            rows.append(("原身".localized, target))
        }

        for (k, v) in rows {
            let (row, valLabel) = makeKeyValueRowWithLabel(key: k, value: v)
            if k == "大小".localized {
                self.detailSizeValueLabel = valLabel
            }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        // 「已锁定」复选框（缩进与值列对齐，对齐访达样式）
        let lockRow = NSView()
        lockRow.translatesAutoresizingMaskIntoConstraints = false
        let lockCheck = NSButton(checkboxWithTitle: "已锁定".localized, target: self, action: #selector(lockedCheckboxToggled))
        lockCheck.translatesAutoresizingMaskIntoConstraints = false
        lockCheck.controlSize = .small
        lockCheck.font = .systemFont(ofSize: 11.5)
        lockCheck.state = isLocked ? .on : .off
        self.lockedCheckbox = lockCheck
        lockRow.addSubview(lockCheck)
        NSLayoutConstraint.activate([
            lockCheck.leadingAnchor.constraint(equalTo: lockRow.leadingAnchor, constant: 74),
            lockCheck.topAnchor.constraint(equalTo: lockRow.topAnchor, constant: 4),
            lockCheck.bottomAnchor.constraint(equalTo: lockRow.bottomAnchor)
        ])
        stack.addArrangedSubview(lockRow)
        lockRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        return stack
    }

    @objc private func lockedCheckboxToggled() {
        let locked = (lockedCheckbox.state == .on)
        var values = URLResourceValues()
        values.isUserImmutable = locked
        do {
            try url.setResourceValues(values)
            NotificationCenter.default.post(name: .filesDidChangeOnDisk, object: nil)
        } catch {
            lockedCheckbox.state = locked ? .off : .on
            NSSound.beep()
        }
    }

    // MARK: - 3. 更多信息

    private func buildMoreInfoContent(lastOpened: Date?) -> NSView {
        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4

        let openedStr = lastOpened.map { formatFullDate($0) } ?? "--"
        let row = makeKeyValueRow(key: "上次打开时间".localized, value: openedStr, keyWidth: 84)
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        if let mdItem = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) {
            if let w = MDItemCopyAttribute(mdItem, kMDItemPixelWidth) as? Int,
               let h = MDItemCopyAttribute(mdItem, kMDItemPixelHeight) as? Int,
               w > 0, h > 0 {
                let dimRow = makeKeyValueRow(key: "尺寸".localized, value: "\(w) × \(h)", keyWidth: 84)
                stack.addArrangedSubview(dimRow)
                dimRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
        }
        return stack
    }

    // MARK: - 4. 名称与扩展名

    private func buildNameExtensionContent(hasHiddenExtension: Bool, isDirectory: Bool) -> NSView {
        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6

        let field = NSTextField(string: url.lastPathComponent)
        field.translatesAutoresizingMaskIntoConstraints = false
        field.font = .systemFont(ofSize: 12)
        field.bezelStyle = .roundedBezel
        field.delegate = self
        field.target = self
        field.action = #selector(renameFieldCommitted)
        self.renameField = field
        stack.addArrangedSubview(field)
        field.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let check = NSButton(checkboxWithTitle: "隐藏扩展名".localized, target: self, action: #selector(hideExtToggled))
        check.controlSize = .small
        check.font = .systemFont(ofSize: 11.5)
        check.state = hasHiddenExtension ? .on : .off
        check.isEnabled = !isDirectory && !url.pathExtension.isEmpty
        self.hideExtCheckbox = check
        stack.addArrangedSubview(check)

        return stack
    }

    @objc private func renameFieldCommitted() {
        let newName = renameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, newName != url.lastPathComponent, !newName.contains("/"), !newName.contains(":") else {
            renameField.stringValue = url.lastPathComponent
            return
        }
        let dest = url.deletingLastPathComponent().appendingPathComponent(newName)
        do {
            let oldKey = url.standardizedFileURL.path
            try FileManager.default.moveItem(at: url, to: dest)
            Self.activeControllers.removeValue(forKey: oldKey)
            self.url = dest
            Self.activeControllers[dest.standardizedFileURL.path] = self
            window?.representedURL = dest
            window?.title = "“\(newName)”\("简介".localized)"
            headerNameLabel.stringValue = newName
            NotificationCenter.default.post(name: .filesDidChangeOnDisk, object: nil)
        } catch {
            renameField.stringValue = url.lastPathComponent
            NSSound.beep()
        }
    }

    @objc private func hideExtToggled() {
        let hide = (hideExtCheckbox.state == .on)
        var values = URLResourceValues()
        values.hasHiddenExtension = hide
        do {
            try url.setResourceValues(values)
            NotificationCenter.default.post(name: .filesDidChangeOnDisk, object: nil)
        } catch {
            hideExtCheckbox.state = hide ? .off : .on
            NSSound.beep()
        }
    }

    // MARK: - 5. 注释

    private func buildCommentsContent() -> NSView {
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor

        let tv = NSTextView()
        tv.isEditable = true
        tv.isSelectable = true
        tv.isRichText = false
        tv.allowsUndo = true
        tv.font = .systemFont(ofSize: 12)
        tv.textColor = .labelColor
        tv.backgroundColor = .textBackgroundColor
        tv.textContainerInset = NSSize(width: 4, height: 4)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.delegate = self

        let existing = FileDetails.finderComment(of: url)
        self.initialComment = existing
        tv.string = existing
        self.commentTextView = tv
        scroll.documentView = tv
        scroll.heightAnchor.constraint(equalToConstant: 76).isActive = true
        return scroll
    }

    // MARK: - 6. 打开方式

    private func buildOpenWithContent(contentType: UTType?) -> NSView {
        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6

        let popUp = NSPopUpButton()
        popUp.translatesAutoresizingMaskIntoConstraints = false
        popUp.controlSize = .small
        popUp.font = .systemFont(ofSize: 11.5)

        let defaultApp = NSWorkspace.shared.urlForApplication(toOpen: url)
        var apps: [URL]
        if #available(macOS 12.0, *) {
            apps = NSWorkspace.shared.urlsForApplications(toOpen: url)
        } else {
            apps = (LSCopyApplicationURLsForURL(url as CFURL, .all)?.takeRetainedValue() as? [URL]) ?? []
        }
        if let def = defaultApp, !apps.contains(def) {
            apps.insert(def, at: 0)
        }
        self.availableAppURLs = apps

        for appURL in apps {
            let title = FileManager.default.displayName(atPath: appURL.path)
            let isDefault = (appURL == defaultApp)
            let display = isDefault ? "\(title)（默认）" : title
            let item = NSMenuItem(title: display, action: nil, keyEquivalent: "")
            let icon = NSWorkspace.shared.icon(forFile: appURL.path)
            icon.size = NSSize(width: 14, height: 14)
            item.image = icon
            popUp.menu?.addItem(item)
        }
        if let def = defaultApp, let idx = apps.firstIndex(of: def) {
            popUp.selectItem(at: idx)
        }
        self.openWithPopUp = popUp
        stack.addArrangedSubview(popUp)
        popUp.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        if contentType != nil && !apps.isEmpty {
            let hint = NSTextField(labelWithString: "使用此应用程序打开所有此类文稿。".localized)
            hint.font = .systemFont(ofSize: 10.5)
            hint.textColor = .secondaryLabelColor
            stack.addArrangedSubview(hint)

            let changeAllBtn = NSButton(title: "全部更改…".localized, target: self, action: #selector(changeAllOpenWithClicked))
            changeAllBtn.bezelStyle = .rounded
            changeAllBtn.controlSize = .small
            changeAllBtn.font = .systemFont(ofSize: 11)
            stack.addArrangedSubview(changeAllBtn)
        }

        return stack
    }

    @objc private func changeAllOpenWithClicked() {
        guard let popUp = openWithPopUp else { return }
        let idx = popUp.indexOfSelectedItem
        guard idx >= 0, idx < availableAppURLs.count else { return }
        let chosenApp = availableAppURLs[idx]
        guard let contentType = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType else { return }
        if #available(macOS 12.0, *) {
            NSWorkspace.shared.setDefaultApplication(at: chosenApp, toOpen: contentType) { error in
                if error != nil {
                    DispatchQueue.main.async { NSSound.beep() }
                }
            }
        }
    }

    // MARK: - 7. 预览

    private func buildPreviewContent() -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        let imgView = NSImageView()
        imgView.translatesAutoresizingMaskIntoConstraints = false
        imgView.imageScaling = .scaleProportionallyUpOrDown
        imgView.image = NSWorkspace.shared.icon(forFile: url.path)
        self.previewImageView = imgView
        container.addSubview(imgView)

        NSLayoutConstraint.activate([
            imgView.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            imgView.topAnchor.constraint(equalTo: container.topAnchor, constant: 4),
            imgView.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -4),
            imgView.widthAnchor.constraint(equalToConstant: 150),
            imgView.heightAnchor.constraint(equalToConstant: 150)
        ])
        return container
    }

    private func loadPreviewThumbnail() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let req = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: 150, height: 150),
            scale: scale,
            representationTypes: .thumbnail
        )
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { [weak self] rep, _ in
            guard let img = rep?.nsImage else { return }
            DispatchQueue.main.async {
                self?.previewImageView?.image = img
            }
        }
    }

    // MARK: - 8. 共享与权限

    private func buildPermissionsContent() -> NSView {
        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6

        let writable = FileManager.default.isWritableFile(atPath: url.path)
        let readable = FileManager.default.isReadableFile(atPath: url.path)
        let summaryText = writable ? "您可以读与写".localized : (readable ? "您只可以读".localized : "您没有访问权限".localized)
        let summary = NSTextField(labelWithString: summaryText)
        summary.font = .systemFont(ofSize: 11.5)
        summary.textColor = .secondaryLabelColor
        self.permSummaryLabel = summary
        stack.addArrangedSubview(summary)

        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let ownerName = (attrs?[.ownerAccountName] as? String) ?? NSUserName()
        let groupName = (attrs?[.groupOwnerAccountName] as? String) ?? "staff"
        let posix = (attrs?[.posixPermissions] as? Int) ?? 0o644

        let ownerBits = (posix >> 6) & 0x7
        let groupBits = (posix >> 3) & 0x7
        let otherBits = posix & 0x7

        let ownerDisplay = (ownerName == NSUserName()) ? "\(ownerName)（我）" : ownerName

        let ownerRow = makePermissionRow(name: ownerDisplay, bits: ownerBits, tag: 0)
        let groupRow = makePermissionRow(name: groupName, bits: groupBits, tag: 1)
        let otherRow = makePermissionRow(name: "everyone", bits: otherBits, tag: 2)

        self.ownerPermPopUp = ownerRow.popUp
        self.groupPermPopUp = groupRow.popUp
        self.everyonePermPopUp = otherRow.popUp

        for r in [ownerRow.view, groupRow.view, otherRow.view] {
            stack.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        return stack
    }

    private func makePermissionRow(name: String, bits: Int, tag: Int) -> (view: NSView, popUp: NSPopUpButton) {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let nameLabel = NSTextField(labelWithString: name)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.font = .systemFont(ofSize: 11.5)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingTail

        let popUp = NSPopUpButton()
        popUp.translatesAutoresizingMaskIntoConstraints = false
        popUp.controlSize = .small
        popUp.font = .systemFont(ofSize: 11)
        popUp.tag = tag
        popUp.addItems(withTitles: ["读与写".localized, "只读".localized, "无访问权限".localized])
        if (bits & 0x6) == 0x6 {
            popUp.selectItem(at: 0)
        } else if (bits & 0x4) == 0x4 {
            popUp.selectItem(at: 1)
        } else {
            popUp.selectItem(at: 2)
        }
        popUp.target = self
        popUp.action = #selector(permissionChanged(_:))

        row.addSubview(nameLabel)
        row.addSubview(popUp)

        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 22),
            nameLabel.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            nameLabel.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: popUp.leadingAnchor, constant: -8),
            popUp.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            popUp.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            popUp.widthAnchor.constraint(equalToConstant: 100)
        ])
        return (row, popUp)
    }

    @objc private func permissionChanged(_ sender: NSPopUpButton) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              var posix = attrs[.posixPermissions] as? Int else {
            NSSound.beep()
            return
        }
        let shift: Int
        switch sender.tag {
        case 0: shift = 6
        case 1: shift = 3
        default: shift = 0
        }
        let existingExec = (posix >> shift) & 0x1
        let newRW: Int
        switch sender.indexOfSelectedItem {
        case 0: newRW = 0x6
        case 1: newRW = 0x4
        default: newRW = 0x0
        }
        let newBits = newRW | (newRW == 0 ? 0 : existingExec)
        posix = (posix & ~(0x7 << shift)) | (newBits << shift)
        do {
            try FileManager.default.setAttributes([.posixPermissions: posix], ofItemAtPath: url.path)
            let writable = FileManager.default.isWritableFile(atPath: url.path)
            let readable = FileManager.default.isReadableFile(atPath: url.path)
            permSummaryLabel?.stringValue = writable ? "您可以读与写".localized : (readable ? "您只可以读".localized : "您没有访问权限".localized)
        } catch {
            NSSound.beep()
        }
    }

    // MARK: - 通用辅助

    private func formatDetailSize(logical: Int64?, disk: Int64?, calculating: Bool) -> String {
        if calculating { return "正在计算…".localized }
        guard let logical else { return "--" }
        let exact = Self.byteNumberFormatter.string(from: NSNumber(value: logical)) ?? "\(logical)"
        if let disk, disk > 0 {
            return "\(exact) 字节（磁盘上的 \(Format.bytes(disk))）"
        }
        return "\(exact) 字节（\(Format.bytes(logical))）"
    }

    private func makeKeyValueRow(key: String, value: String, keyWidth: CGFloat = 68) -> NSView {
        makeKeyValueRowWithLabel(key: key, value: value, keyWidth: keyWidth).row
    }

    private func makeKeyValueRowWithLabel(key: String, value: String, keyWidth: CGFloat = 68) -> (row: NSView, valueLabel: NSTextField) {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let keyLabel = NSTextField(labelWithString: "\(key)：")
        keyLabel.translatesAutoresizingMaskIntoConstraints = false
        keyLabel.font = .systemFont(ofSize: 11.5)
        keyLabel.textColor = .labelColor
        keyLabel.alignment = .right
        keyLabel.setContentHuggingPriority(.required, for: .horizontal)
        keyLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let valLabel = NSTextField(wrappingLabelWithString: value)
        valLabel.translatesAutoresizingMaskIntoConstraints = false
        valLabel.font = .systemFont(ofSize: 11.5)
        valLabel.textColor = .labelColor
        valLabel.isSelectable = false
        valLabel.lineBreakMode = .byWordWrapping
        valLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        row.addSubview(keyLabel)
        row.addSubview(valLabel)

        NSLayoutConstraint.activate([
            keyLabel.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            keyLabel.topAnchor.constraint(equalTo: row.topAnchor),
            keyLabel.widthAnchor.constraint(equalToConstant: keyWidth),

            valLabel.leadingAnchor.constraint(equalTo: keyLabel.trailingAnchor, constant: 4),
            valLabel.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            valLabel.topAnchor.constraint(equalTo: row.topAnchor),
            valLabel.bottomAnchor.constraint(equalTo: row.bottomAnchor)
        ])
        return (row, valLabel)
    }

    private func formattedBreadcrumbPath(for dirURL: URL) -> String {
        let comps = dirURL.pathComponents.filter { $0 != "/" }
        let volName = (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? "Macintosh HD"
        if comps.isEmpty { return volName }
        var displayParts: [String] = [volName]
        var cur = URL(fileURLWithPath: "/")
        for c in comps {
            cur.appendPathComponent(c)
            let localized = FileManager.default.displayName(atPath: cur.path)
            displayParts.append(localized.isEmpty ? c : localized)
        }
        return displayParts.joined(separator: " ▸ ")
    }

    private func formatFullDate(_ date: Date) -> String {
        Self.fullDateFormatter.string(from: date)
    }

    private func formatShortDate(_ date: Date) -> String {
        Self.shortDateFormatter.string(from: date)
    }

    // MARK: - 注释保存与生命周期

    private func persistCommentIfChanged() {
        guard let tv = commentTextView else { return }
        let current = tv.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard current != initialComment else { return }
        if FileDetails.setFinderComment(current, for: url) {
            initialComment = current
            NotificationCenter.default.post(name: .filesDidChangeOnDisk, object: nil)
        }
    }

    func textDidEndEditing(_ notification: Notification) {
        persistCommentIfChanged()
    }

    func windowWillClose(_ notification: Notification) {
        if !didSaveOnClose {
            didSaveOnClose = true
            persistCommentIfChanged()
        }
        let key = url.standardizedFileURL.path
        Self.activeControllers.removeValue(forKey: key)
    }

    override func cancelOperation(_ sender: Any?) {
        close()
    }
}

/// 仿系统访达简介窗口的可折叠分区（顶部 1pt 分隔线 + 旋转箭头 + 粗体标题 + 平滑高度展开/收起动画）。
private final class CollapsibleInfoSection: NSView {
    private let topSep = NSView()
    private let chevronView = NSImageView()
    private let contentClip = NSView()
    private let contentView: NSView
    private var clipHeightConstraint: NSLayoutConstraint!
    private var isExpanded: Bool

    init(title: String, initiallyExpanded: Bool, contentView: NSView) {
        self.contentView = contentView
        self.isExpanded = initiallyExpanded
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        topSep.translatesAutoresizingMaskIntoConstraints = false
        topSep.wantsLayer = true
        updateSeparatorColor()

        let headerRow = NSView()
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        let headerBtn = NSButton()
        headerBtn.translatesAutoresizingMaskIntoConstraints = false
        headerBtn.isBordered = false
        headerBtn.title = ""
        headerBtn.target = self
        headerBtn.action = #selector(toggleExpanded)

        chevronView.translatesAutoresizingMaskIntoConstraints = false
        chevronView.wantsLayer = true
        chevronView.contentTintColor = .secondaryLabelColor
        chevronView.imageScaling = .scaleProportionallyDown
        let cfg = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
        chevronView.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?.withSymbolConfiguration(cfg)

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = .labelColor

        headerRow.addSubview(headerBtn)
        headerRow.addSubview(chevronView)
        headerRow.addSubview(titleLabel)

        contentClip.translatesAutoresizingMaskIntoConstraints = false
        contentClip.wantsLayer = true
        contentClip.layer?.masksToBounds = true

        contentView.translatesAutoresizingMaskIntoConstraints = false
        contentClip.addSubview(contentView)

        addSubview(topSep)
        addSubview(headerRow)
        addSubview(contentClip)

        let contentBottom = contentView.bottomAnchor.constraint(equalTo: contentClip.bottomAnchor, constant: -10)
        contentBottom.priority = .defaultLow

        clipHeightConstraint = contentClip.heightAnchor.constraint(equalToConstant: 0)
        clipHeightConstraint.isActive = !initiallyExpanded

        NSLayoutConstraint.activate([
            topSep.topAnchor.constraint(equalTo: topAnchor),
            topSep.leadingAnchor.constraint(equalTo: leadingAnchor),
            topSep.trailingAnchor.constraint(equalTo: trailingAnchor),
            topSep.heightAnchor.constraint(equalToConstant: 1),

            headerRow.topAnchor.constraint(equalTo: topSep.bottomAnchor),
            headerRow.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerRow.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerRow.heightAnchor.constraint(equalToConstant: 26),

            headerBtn.topAnchor.constraint(equalTo: headerRow.topAnchor),
            headerBtn.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
            headerBtn.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
            headerBtn.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor),

            chevronView.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor, constant: 10),
            chevronView.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
            chevronView.widthAnchor.constraint(equalToConstant: 11),
            chevronView.heightAnchor.constraint(equalToConstant: 11),

            titleLabel.leadingAnchor.constraint(equalTo: chevronView.trailingAnchor, constant: 5),
            titleLabel.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),

            contentClip.topAnchor.constraint(equalTo: headerRow.bottomAnchor),
            contentClip.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentClip.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentClip.bottomAnchor.constraint(equalTo: bottomAnchor),

            contentView.topAnchor.constraint(equalTo: contentClip.topAnchor, constant: 2),
            contentView.leadingAnchor.constraint(equalTo: contentClip.leadingAnchor, constant: 14),
            contentView.trailingAnchor.constraint(equalTo: contentClip.trailingAnchor, constant: -14),
            contentBottom
        ])

        contentClip.alphaValue = initiallyExpanded ? 1.0 : 0.0
        updateChevronSymbol(animated: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSeparatorColor()
    }

    private func updateSeparatorColor() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let color = isDark
            ? NSColor.white.withAlphaComponent(0.12)
            : NSColor(srgbRed: 0xDE / 255.0, green: 0xDF / 255.0, blue: 0xDE / 255.0, alpha: 1.0)
        topSep.layer?.backgroundColor = color.cgColor
    }

    @objc private func toggleExpanded() {
        isExpanded.toggle()
        updateChevronSymbol(animated: true)

        contentView.layoutSubtreeIfNeeded()
        let naturalHeight = max(24, contentView.fittingSize.height + 12)

        if isExpanded {
            clipHeightConstraint.constant = 0
            clipHeightConstraint.isActive = true
            layoutSubtreeIfNeeded()

            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.20
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                ctx.allowsImplicitAnimation = true
                self.clipHeightConstraint.animator().constant = naturalHeight
                self.contentClip.animator().alphaValue = 1.0
                self.superview?.layoutSubtreeIfNeeded()
            }, completionHandler: { [weak self] in
                guard let self, self.isExpanded else { return }
                self.clipHeightConstraint.isActive = false
            })
        } else {
            let currentHeight = contentClip.bounds.height
            clipHeightConstraint.constant = currentHeight
            clipHeightConstraint.isActive = true
            layoutSubtreeIfNeeded()

            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                ctx.allowsImplicitAnimation = true
                self.clipHeightConstraint.animator().constant = 0
                self.contentClip.animator().alphaValue = 0.0
                self.superview?.layoutSubtreeIfNeeded()
            })
        }
    }

    private func updateChevronSymbol(animated: Bool) {
        let symbolName = isExpanded ? "chevron.down" : "chevron.right"
        let cfg = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
        let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                self.chevronView.animator().image = img
            }
        } else {
            chevronView.image = img
        }
    }
}
