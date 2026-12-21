import AppKit

// MARK: - 清理窗口图标缓存（避免滚动时主线程反复调用 NSWorkspace.icon(forFile:) 造成卡顿）

enum CleanerIconCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 800
        return c
    }()

    private static let packageExtensions: Set<String> = [
        "app", "bundle", "framework", "plugin", "kext",
        "xcodeproj", "xcworkspace", "pkg", "mpkg",
        "pages", "numbers", "key", "rtfd", "pvm", "utm", "vmwarevm",
        "photoslibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle"
    ]

    static func appIcon(forPath path: String) -> NSImage {
        let key = "app:\(path)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let img = NSWorkspace.shared.icon(forFile: path)
        cache.setObject(img, forKey: key)
        return img
    }

    static func icon(forFilePath path: String, isDirectory: Bool, appBundlePath: String? = nil) -> NSImage {
        if let appPath = appBundlePath, !appPath.isEmpty {
            return appIcon(forPath: appPath)
        }
        let ext = (path as NSString).pathExtension.lowercased()
        if isDirectory {
            if !ext.isEmpty && packageExtensions.contains(ext) {
                let key = "path:\(path)" as NSString
                if let hit = cache.object(forKey: key) { return hit }
                let img = NSWorkspace.shared.icon(forFile: path)
                cache.setObject(img, forKey: key)
                return img
            }
            let key = "dir:generic" as NSString
            if let hit = cache.object(forKey: key) { return hit }
            let img = NSWorkspace.shared.icon(forFileType: NSFileTypeForHFSTypeCode(OSType(kGenericFolderIcon)))
            cache.setObject(img, forKey: key)
            return img
        }
        if !ext.isEmpty && ext != "icns" && ext != "app" {
            let key = "ext:\(ext)" as NSString
            if let hit = cache.object(forKey: key) { return hit }
            let img = NSWorkspace.shared.icon(forFileType: ext)
            cache.setObject(img, forKey: key)
            return img
        }
        let key = "path:\(path)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let img = NSWorkspace.shared.icon(forFile: path)
        cache.setObject(img, forKey: key)
        return img
    }
}

// MARK: - 无边框现代搜索框（解决 NSSearchField 去边框后放大镜与占位文字重叠问题）

final class CleanerSearchFieldView: NSView, NSTextFieldDelegate {
    var onTextChange: ((String) -> Void)?

    var placeholderString: String? {
        get { textField.placeholderString }
        set { textField.placeholderString = newValue }
    }

    var stringValue: String {
        get { textField.stringValue }
        set {
            textField.stringValue = newValue
            clearButton.isHidden = newValue.isEmpty
        }
    }

    private let bgBox = NSBox()
    private let iconView = NSImageView()
    private let textField = NSTextField()
    private let clearButton = NSButton()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        bgBox.translatesAutoresizingMaskIntoConstraints = false
        bgBox.boxType = .custom
        bgBox.borderWidth = 0
        bgBox.cornerRadius = 8
        bgBox.fillColor = NSColor.labelColor.withAlphaComponent(0.055)
        bgBox.contentViewMargins = .zero
        addSubview(bgBox)

        let content = bgBox.contentView ?? bgBox

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = Theme.symbol("magnifyingglass", size: 12.5, weight: .medium)
        iconView.contentTintColor = .secondaryLabelColor
        iconView.imageScaling = .scaleProportionallyDown
        content.addSubview(iconView)

        textField.translatesAutoresizingMaskIntoConstraints = false
        textField.isBordered = false
        textField.isBezeled = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.font = .systemFont(ofSize: 12)
        textField.textColor = .labelColor
        textField.usesSingleLineMode = true
        textField.lineBreakMode = .byTruncatingTail
        textField.cell?.isScrollable = true
        textField.delegate = self
        content.addSubview(textField)

        clearButton.translatesAutoresizingMaskIntoConstraints = false
        clearButton.bezelStyle = .inline
        clearButton.isBordered = false
        clearButton.title = ""
        clearButton.image = Theme.symbol("xmark.circle.fill", size: 12, weight: .regular)
        clearButton.contentTintColor = .tertiaryLabelColor
        clearButton.target = self
        clearButton.action = #selector(clearClicked)
        clearButton.isHidden = true
        content.addSubview(clearButton)

        NSLayoutConstraint.activate([
            bgBox.topAnchor.constraint(equalTo: topAnchor),
            bgBox.leadingAnchor.constraint(equalTo: leadingAnchor),
            bgBox.trailingAnchor.constraint(equalTo: trailingAnchor),
            bgBox.bottomAnchor.constraint(equalTo: bottomAnchor),

            iconView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 9),
            iconView.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 14),
            iconView.heightAnchor.constraint(equalToConstant: 14),

            textField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            textField.trailingAnchor.constraint(equalTo: clearButton.leadingAnchor, constant: -4),
            textField.centerYAnchor.constraint(equalTo: content.centerYAnchor),

            clearButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -7),
            clearButton.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            clearButton.widthAnchor.constraint(equalToConstant: 16),
            clearButton.heightAnchor.constraint(equalToConstant: 16)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func clearClicked() {
        textField.stringValue = ""
        clearButton.isHidden = true
        onTextChange?("")
    }

    func controlTextDidChange(_ obj: Notification) {
        let value = textField.stringValue
        clearButton.isHidden = value.isEmpty
        onTextChange?(value)
    }
}

// MARK: - 统一无边框现代胶囊按钮（零边线，柔和填充 + 悬停/按压微反馈，全窗共用）

final class CleanerPillButton: NSControl {
    enum Style {
        case primary
        case destructive
        case soft
        case ghost
    }

    var onClick: (() -> Void)?
    var style: Style {
        didSet { updateVisualState() }
    }

    var title: String {
        get { titleLabel.stringValue }
        set { titleLabel.stringValue = newValue }
    }

    override var isEnabled: Bool {
        didSet {
            alphaValue = isEnabled ? 1.0 : 0.42
            if !isEnabled {
                isHovered = false
                isPressed = false
            }
            updateVisualState()
        }
    }

    private let bgBox = NSBox()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private var tracking: NSTrackingArea?
    private var isHovered = false { didSet { updateVisualState() } }
    private var isPressed = false { didSet { updateVisualState() } }

    init(title: String,
         symbolName: String? = nil,
         style: Style = .soft,
         height: CGFloat = 30,
         horizontalPadding: CGFloat = 14,
         fontSize: CGFloat = 12.5) {
        self.style = style
        super.init(frame: .zero)
        wantsLayer = true

        bgBox.translatesAutoresizingMaskIntoConstraints = false
        bgBox.boxType = .custom
        bgBox.borderWidth = 0
        bgBox.cornerRadius = min(9, height * 0.28)
        bgBox.contentViewMargins = .zero
        addSubview(bgBox)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: fontSize, weight: style == .primary ? .semibold : .medium)
        titleLabel.stringValue = title
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6

        if let symbolName {
            iconView.translatesAutoresizingMaskIntoConstraints = false
            iconView.image = Theme.symbol(symbolName, size: fontSize + 1, weight: .medium)
            iconView.imageScaling = .scaleProportionallyDown
            stack.addArrangedSubview(iconView)
            NSLayoutConstraint.activate([
                iconView.widthAnchor.constraint(equalToConstant: fontSize + 2),
                iconView.heightAnchor.constraint(equalToConstant: fontSize + 2)
            ])
        }
        stack.addArrangedSubview(titleLabel)
        (bgBox.contentView ?? bgBox).addSubview(stack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: height),
            bgBox.topAnchor.constraint(equalTo: topAnchor),
            bgBox.leadingAnchor.constraint(equalTo: leadingAnchor),
            bgBox.trailingAnchor.constraint(equalTo: trailingAnchor),
            bgBox.bottomAnchor.constraint(equalTo: bottomAnchor),

            stack.leadingAnchor.constraint(equalTo: bgBox.leadingAnchor, constant: horizontalPadding),
            stack.trailingAnchor.constraint(equalTo: bgBox.trailingAnchor, constant: -horizontalPadding),
            stack.centerYAnchor.constraint(equalTo: bgBox.centerYAnchor)
        ])

        updateVisualState()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        isHovered = true
        NSCursor.pointingHand.set()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
        defer { isPressed = false }
        guard let window else { return }
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let inside = bounds.contains(convert(next.locationInWindow, from: nil))
            isPressed = inside
            if next.type == .leftMouseUp {
                if inside { onClick?() }
                break
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateVisualState()
    }

    private func updateVisualState() {
        switch style {
        case .primary:
            let alpha: CGFloat = isPressed ? 0.78 : (isHovered ? 0.90 : 1.0)
            bgBox.fillColor = NSColor.controlAccentColor.withAlphaComponent(alpha)
            titleLabel.textColor = .white
            iconView.contentTintColor = .white
        case .destructive:
            let alpha: CGFloat = isPressed ? 0.24 : (isHovered ? 0.17 : 0.11)
            bgBox.fillColor = NSColor.systemRed.withAlphaComponent(alpha)
            titleLabel.textColor = .systemRed
            iconView.contentTintColor = .systemRed
        case .soft:
            let alpha: CGFloat = isPressed ? 0.14 : (isHovered ? 0.095 : 0.06)
            bgBox.fillColor = NSColor.labelColor.withAlphaComponent(alpha)
            titleLabel.textColor = .labelColor
            iconView.contentTintColor = .secondaryLabelColor
        case .ghost:
            let alpha: CGFloat = isPressed ? 0.10 : (isHovered ? 0.06 : 0.0)
            bgBox.fillColor = NSColor.labelColor.withAlphaComponent(alpha)
            titleLabel.textColor = isHovered ? .labelColor : .secondaryLabelColor
            iconView.contentTintColor = .secondaryLabelColor
        }
    }
}

// MARK: - 顶部无边框大号扫描范围按钮（放入统一浅底胶囊轨道：当前目录 · 主目录 · 全盘）

final class CleanerScopeActionButton: NSControl {
    var onClick: (() -> Void)?
    var onPickFolder: (() -> Void)? {
        didSet {
            pickerZone.isHidden = (onPickFolder == nil)
            trailingStackConstraint?.constant = (onPickFolder == nil) ? -15 : -28
        }
    }

    var isSelectedScope: Bool = false {
        didSet {
            guard oldValue != isSelectedScope else { return }
            updateVisualState()
        }
    }

    override var isEnabled: Bool {
        didSet {
            alphaValue = isEnabled ? 1.0 : 0.45
            if !isEnabled {
                isHovered = false
                isPressed = false
                isPickerHovered = false
            }
            updateVisualState()
        }
    }

    private let bgBox = NSBox()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let pickerZone = NSBox()
    private let pickerChevron = NSImageView()
    private var trailingStackConstraint: NSLayoutConstraint?

    private var tracking: NSTrackingArea?
    private var isHovered = false { didSet { updateVisualState() } }
    private var isPressed = false { didSet { updateVisualState() } }
    private var isPickerHovered = false { didSet { updateVisualState() } }

    init(title: String, subtitle: String? = nil, symbolName: String) {
        super.init(frame: .zero)
        wantsLayer = true

        bgBox.translatesAutoresizingMaskIntoConstraints = false
        bgBox.boxType = .custom
        bgBox.cornerRadius = 8.5
        bgBox.borderWidth = 0
        bgBox.contentViewMargins = .zero
        addSubview(bgBox)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = Theme.symbol(symbolName, size: 15, weight: .semibold)
        iconView.imageScaling = .scaleProportionallyDown

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.stringValue = title
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.font = .systemFont(ofSize: 10.5, weight: .regular)
        subtitleLabel.lineBreakMode = .byTruncatingMiddle
        subtitleLabel.stringValue = subtitle ?? ""
        subtitleLabel.isHidden = (subtitle == nil || subtitle?.isEmpty == true)
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let textStack = NSStackView(views: [titleLabel, subtitleLabel])
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 0

        let contentStack = NSStackView(views: [iconView, textStack])
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.orientation = .horizontal
        contentStack.alignment = .centerY
        contentStack.spacing = 7
        (bgBox.contentView ?? bgBox).addSubview(contentStack)

        pickerZone.translatesAutoresizingMaskIntoConstraints = false
        pickerZone.boxType = .custom
        pickerZone.borderWidth = 0
        pickerZone.cornerRadius = 6
        pickerZone.fillColor = .clear
        pickerZone.contentViewMargins = .zero
        pickerZone.toolTip = "更换要扫描的文件夹…".localized
        pickerZone.isHidden = true
        (bgBox.contentView ?? bgBox).addSubview(pickerZone)

        pickerChevron.translatesAutoresizingMaskIntoConstraints = false
        pickerChevron.image = Theme.symbol("chevron.down", size: 9.5, weight: .bold)
        pickerChevron.imageScaling = .scaleProportionallyDown
        (pickerZone.contentView ?? pickerZone).addSubview(pickerChevron)

        let trailingConstraint = contentStack.trailingAnchor.constraint(equalTo: bgBox.trailingAnchor, constant: -15)
        trailingStackConstraint = trailingConstraint

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 38),

            bgBox.topAnchor.constraint(equalTo: topAnchor),
            bgBox.leadingAnchor.constraint(equalTo: leadingAnchor),
            bgBox.trailingAnchor.constraint(equalTo: trailingAnchor),
            bgBox.bottomAnchor.constraint(equalTo: bottomAnchor),

            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),

            pickerZone.trailingAnchor.constraint(equalTo: bgBox.trailingAnchor, constant: -4),
            pickerZone.centerYAnchor.constraint(equalTo: bgBox.centerYAnchor),
            pickerZone.widthAnchor.constraint(equalToConstant: 20),
            pickerZone.heightAnchor.constraint(equalToConstant: 26),

            pickerChevron.centerXAnchor.constraint(equalTo: pickerZone.centerXAnchor),
            pickerChevron.centerYAnchor.constraint(equalTo: pickerZone.centerYAnchor),
            pickerChevron.widthAnchor.constraint(equalToConstant: 10),
            pickerChevron.heightAnchor.constraint(equalToConstant: 10),

            contentStack.leadingAnchor.constraint(equalTo: bgBox.leadingAnchor, constant: 15),
            trailingConstraint,
            contentStack.centerYAnchor.constraint(equalTo: bgBox.centerYAnchor)
        ])

        updateVisualState()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(title: String, subtitle: String? = nil) {
        titleLabel.stringValue = title
        if let subtitle, !subtitle.isEmpty {
            subtitleLabel.stringValue = subtitle
            subtitleLabel.isHidden = false
        } else {
            subtitleLabel.stringValue = ""
            subtitleLabel.isHidden = true
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        guard isEnabled, !pickerZone.isHidden else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let inPicker = pickerZone.frame.insetBy(dx: -2, dy: -4).contains(pt)
        if inPicker != isPickerHovered {
            isPickerHovered = inPicker
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        isHovered = true
        let pt = convert(event.locationInWindow, from: nil)
        isPickerHovered = !pickerZone.isHidden && pickerZone.frame.insetBy(dx: -2, dy: -4).contains(pt)
        NSCursor.pointingHand.set()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        isPickerHovered = false
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        let startPt = convert(event.locationInWindow, from: nil)
        let startedInPicker = !pickerZone.isHidden && pickerZone.frame.insetBy(dx: -2, dy: -4).contains(startPt)
        isPressed = !startedInPicker
        defer { isPressed = false }
        guard let window else { return }
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let pt = convert(next.locationInWindow, from: nil)
            let inside = bounds.contains(pt)
            isPressed = inside && !startedInPicker
            if next.type == .leftMouseUp {
                if inside {
                    if startedInPicker {
                        onPickFolder?()
                    } else {
                        onClick?()
                    }
                }
                break
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateVisualState()
    }

    private func updateVisualState() {
        if isSelectedScope {
            let alpha: CGFloat = isPressed ? 0.80 : (isHovered ? 0.92 : 1.0)
            bgBox.fillColor = NSColor.controlAccentColor.withAlphaComponent(alpha)
            iconView.contentTintColor = .white
            titleLabel.textColor = .white
            subtitleLabel.textColor = NSColor.white.withAlphaComponent(0.82)
            pickerChevron.contentTintColor = NSColor.white.withAlphaComponent(0.92)
            pickerZone.fillColor = isPickerHovered ? NSColor.white.withAlphaComponent(0.22) : .clear
        } else {
            if isPressed {
                bgBox.fillColor = NSColor.labelColor.withAlphaComponent(0.11)
            } else if isHovered {
                bgBox.fillColor = NSColor.labelColor.withAlphaComponent(0.065)
            } else {
                bgBox.fillColor = .clear
            }
            iconView.contentTintColor = .secondaryLabelColor
            titleLabel.textColor = .labelColor
            subtitleLabel.textColor = .secondaryLabelColor
            pickerChevron.contentTintColor = isPickerHovered ? .labelColor : .secondaryLabelColor
            pickerZone.fillColor = isPickerHovered ? NSColor.labelColor.withAlphaComponent(0.10) : .clear
        }
    }
}

// MARK: - 未扫描引导页

final class CleanerIdleOverlayView: NSView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        let bg = NSBox()
        bg.translatesAutoresizingMaskIntoConstraints = false
        bg.boxType = .custom
        bg.borderWidth = 0
        bg.fillColor = .windowBackgroundColor
        bg.contentViewMargins = .zero
        addSubview(bg)

        let emblem = NSBox()
        emblem.translatesAutoresizingMaskIntoConstraints = false
        emblem.boxType = .custom
        emblem.borderWidth = 0
        emblem.cornerRadius = 18
        emblem.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.12)
        emblem.contentViewMargins = .zero
        addSubview(emblem)

        let broom = NSImageView()
        broom.translatesAutoresizingMaskIntoConstraints = false
        broom.image = Theme.broomImage(size: 36)
        broom.contentTintColor = .controlAccentColor
        (emblem.contentView ?? emblem).addSubview(broom)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.alignment = .center
        addSubview(titleLabel)

        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.font = .systemFont(ofSize: 12.5)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.alignment = .center
        addSubview(subtitleLabel)

        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.font = .systemFont(ofSize: 11.5)
        hintLabel.textColor = .tertiaryLabelColor
        hintLabel.alignment = .center
        addSubview(hintLabel)

        NSLayoutConstraint.activate([
            bg.topAnchor.constraint(equalTo: topAnchor),
            bg.leadingAnchor.constraint(equalTo: leadingAnchor),
            bg.trailingAnchor.constraint(equalTo: trailingAnchor),
            bg.bottomAnchor.constraint(equalTo: bottomAnchor),

            emblem.centerXAnchor.constraint(equalTo: centerXAnchor),
            emblem.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -54),
            emblem.widthAnchor.constraint(equalToConstant: 64),
            emblem.heightAnchor.constraint(equalToConstant: 64),

            broom.centerXAnchor.constraint(equalTo: emblem.centerXAnchor),
            broom.centerYAnchor.constraint(equalTo: emblem.centerYAnchor),
            broom.widthAnchor.constraint(equalToConstant: 36),
            broom.heightAnchor.constraint(equalToConstant: 36),

            titleLabel.topAnchor.constraint(equalTo: emblem.bottomAnchor, constant: 16),
            titleLabel.centerXAnchor.constraint(equalTo: centerXAnchor),

            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 8),
            subtitleLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            subtitleLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -80),

            hintLabel.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 14),
            hintLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            hintLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -80)
        ])

        refreshLocalizedStrings()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func refreshLocalizedStrings() {
        titleLabel.stringValue = "点击上方「当前目录」「主目录」或「全盘」开始扫描".localized
        subtitleLabel.stringValue = "保留常用热缓存不降速 · 默认仅勾选已卸载残留、崩溃报告、超 30 天冷缓存等无影响项目".localized
        hintLabel.stringValue = "涵盖：系统残留与过期缓存 · 久未使用的独立软件 · 应用附件 · 安装包与备份 · 开发缓存 · 陈年大文件与查重".localized
    }
}

// MARK: - 扫描中全局防误触毛玻璃 Loading 遮罩（无边线浮动卡片 + 实时进度与耗时 + 停止扫描）

final class CleanerScanningOverlayView: NSView {
    var onCancel: (() -> Void)?

    private let blurView = NSVisualEffectView()
    private let card = NSBox()
    private let spinner = NSProgressIndicator()
    private let titleLabel = NSTextField(labelWithString: "")
    private let categoryLabel = NSTextField(labelWithString: "")
    private let pathLabel = NSTextField(labelWithString: "")
    private let progressBar = NSProgressIndicator()
    private let statsLabel = NSTextField(labelWithString: "")
    private let stopButton = CleanerPillButton(title: "停止扫描".localized, style: .destructive, height: 34, horizontalPadding: 24, fontSize: 13)
    private var visibilityGeneration: Int = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        blurView.translatesAutoresizingMaskIntoConstraints = false
        blurView.material = .hudWindow
        blurView.blendingMode = .withinWindow
        blurView.state = .active
        blurView.alphaValue = 0.88
        addSubview(blurView)

        card.translatesAutoresizingMaskIntoConstraints = false
        card.boxType = .custom
        card.cornerRadius = 16
        card.borderWidth = 0
        card.fillColor = .windowBackgroundColor
        card.contentViewMargins = .zero
        card.shadow = {
            let s = NSShadow()
            s.shadowBlurRadius = 28
            s.shadowOffset = NSSize(width: 0, height: -8)
            s.shadowColor = NSColor.black.withAlphaComponent(0.22)
            return s
        }()
        addSubview(card)

        let emblem = NSBox()
        emblem.translatesAutoresizingMaskIntoConstraints = false
        emblem.boxType = .custom
        emblem.borderWidth = 0
        emblem.cornerRadius = 12
        emblem.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.14)
        emblem.contentViewMargins = .zero

        let broom = NSImageView()
        broom.translatesAutoresizingMaskIntoConstraints = false
        broom.image = Theme.broomImage(size: 24)
        broom.contentTintColor = .controlAccentColor
        (emblem.contentView ?? emblem).addSubview(broom)

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 15.5, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingMiddle

        categoryLabel.translatesAutoresizingMaskIntoConstraints = false
        categoryLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        categoryLabel.textColor = .controlAccentColor
        categoryLabel.alignment = .center

        pathLabel.translatesAutoresizingMaskIntoConstraints = false
        pathLabel.font = .systemFont(ofSize: 11)
        pathLabel.textColor = .secondaryLabelColor
        pathLabel.alignment = .center
        pathLabel.lineBreakMode = .byTruncatingMiddle

        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.style = .bar
        progressBar.isIndeterminate = false
        progressBar.minValue = 0
        progressBar.maxValue = 1

        statsLabel.translatesAutoresizingMaskIntoConstraints = false
        statsLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        statsLabel.textColor = .secondaryLabelColor
        statsLabel.alignment = .center

        stopButton.translatesAutoresizingMaskIntoConstraints = false
        stopButton.onClick = { [weak self] in
            self?.onCancel?()
        }

        let topRow = NSStackView(views: [emblem, titleLabel, spinner])
        topRow.translatesAutoresizingMaskIntoConstraints = false
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 10

        let content = card.contentView ?? card
        content.addSubview(topRow)
        content.addSubview(categoryLabel)
        content.addSubview(pathLabel)
        content.addSubview(progressBar)
        content.addSubview(statsLabel)
        content.addSubview(stopButton)

        NSLayoutConstraint.activate([
            blurView.topAnchor.constraint(equalTo: topAnchor),
            blurView.leadingAnchor.constraint(equalTo: leadingAnchor),
            blurView.trailingAnchor.constraint(equalTo: trailingAnchor),
            blurView.bottomAnchor.constraint(equalTo: bottomAnchor),

            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -10),
            card.widthAnchor.constraint(equalToConstant: 420),

            emblem.widthAnchor.constraint(equalToConstant: 38),
            emblem.heightAnchor.constraint(equalToConstant: 38),
            broom.centerXAnchor.constraint(equalTo: emblem.centerXAnchor),
            broom.centerYAnchor.constraint(equalTo: emblem.centerYAnchor),
            broom.widthAnchor.constraint(equalToConstant: 24),
            broom.heightAnchor.constraint(equalToConstant: 24),

            topRow.topAnchor.constraint(equalTo: card.topAnchor, constant: 24),
            topRow.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            topRow.widthAnchor.constraint(lessThanOrEqualTo: card.widthAnchor, constant: -40),

            categoryLabel.topAnchor.constraint(equalTo: topRow.bottomAnchor, constant: 14),
            categoryLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 24),
            categoryLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -24),

            pathLabel.topAnchor.constraint(equalTo: categoryLabel.bottomAnchor, constant: 4),
            pathLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 24),
            pathLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -24),

            progressBar.topAnchor.constraint(equalTo: pathLabel.bottomAnchor, constant: 14),
            progressBar.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 28),
            progressBar.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -28),

            statsLabel.topAnchor.constraint(equalTo: progressBar.bottomAnchor, constant: 10),
            statsLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 24),
            statsLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -24),

            stopButton.topAnchor.constraint(equalTo: statsLabel.bottomAnchor, constant: 18),
            stopButton.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            stopButton.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -22)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func refreshLocalizedStrings() {
        stopButton.title = "停止扫描".localized
    }

    func showLoading(scopeTitle: String) {
        visibilityGeneration &+= 1
        titleLabel.stringValue = String(format: "正在扫描：%@".localized, scopeTitle)
        categoryLabel.stringValue = "准备分析磁盘空间…".localized
        pathLabel.stringValue = ""
        progressBar.doubleValue = 0.05
        statsLabel.stringValue = ""
        stopButton.title = "停止扫描".localized
        spinner.startAnimation(nil)
        alphaValue = 0
        isHidden = false
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            self.animator().alphaValue = 1
        }
    }

    func updateProgress(fraction: Double, category: String, path: String, foundBytes: Int64, elapsedText: String) {
        progressBar.doubleValue = max(0.05, fraction)
        categoryLabel.stringValue = String(format: "正在分析：%@".localized, category)
        pathLabel.stringValue = path
        statsLabel.stringValue = String(format: "已发现 %@ · 已耗时 %@".localized, Format.bytes(foundBytes), elapsedText)
    }

    func updateElapsedOnly(foundBytes: Int64, elapsedText: String) {
        statsLabel.stringValue = String(format: "已发现 %@ · 已耗时 %@".localized, Format.bytes(foundBytes), elapsedText)
    }

    func hideLoading() {
        visibilityGeneration &+= 1
        let expected = visibilityGeneration
        spinner.stopAnimation(nil)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            self.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.visibilityGeneration == expected else { return }
            self.isHidden = true
        })
    }

    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
}

// MARK: - 仿 macOS「储存空间」交互式彩色分段分布条（即时悬停显示占比与类别 + 点击跳转分类）

final class CleanerStorageBarView: NSView {
    struct Segment {
        let category: CleanerCategory
        let title: String
        let bytes: Int64
        let color: NSColor
    }

    var onSelectCategory: ((CleanerCategory) -> Void)?

    private var segments: [Segment] = []
    private var totalBytes: Int64 = 0
    private var segmentRects: [(NSRect, Segment)] = []
    private var hoveredIndex: Int? {
        didSet {
            guard oldValue != hoveredIndex else { return }
            needsDisplay = true
            updateLegendText()
        }
    }
    private var trackingAreaRef: NSTrackingArea?

    private let barHitHeight: CGFloat = 9
    private let legendLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        legendLabel.translatesAutoresizingMaskIntoConstraints = false
        legendLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        legendLabel.textColor = .secondaryLabelColor
        legendLabel.lineBreakMode = .byTruncatingTail
        addSubview(legendLabel)

        NSLayoutConstraint.activate([
            legendLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            legendLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            legendLabel.bottomAnchor.constraint(equalTo: bottomAnchor),
            legendLabel.heightAnchor.constraint(equalToConstant: 15)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(segments: [Segment]) {
        self.segments = segments
        self.totalBytes = segments.reduce(Int64(0)) { $0 + max(0, $1.bytes) }
        self.hoveredIndex = nil
        needsDisplay = true
        updateLegendText()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    private var barRect: NSRect {
        NSRect(x: 0, y: bounds.height - barHitHeight, width: bounds.width, height: barHitHeight)
    }

    private func computeRects() -> [(NSRect, Segment)] {
        guard totalBytes > 0, bounds.width > 8 else { return [] }
        let gap: CGFloat = 1.5
        let totalGaps = gap * CGFloat(max(0, segments.count - 1))
        let usableWidth = max(0, bounds.width - totalGaps)
        let minSegW: CGFloat = 6

        var widths: [CGFloat] = segments.map { seg in
            max(minSegW, usableWidth * CGFloat(seg.bytes) / CGFloat(totalBytes))
        }
        let sumW = widths.reduce(0, +)
        if sumW > usableWidth, sumW > 0 {
            let scale = usableWidth / sumW
            widths = widths.map { $0 * scale }
        }

        let barY = bounds.height - barHitHeight
        var x: CGFloat = 0
        var out: [(NSRect, Segment)] = []
        for (i, seg) in segments.enumerated() {
            let w = widths[i]
            out.append((NSRect(x: x, y: barY, width: w, height: barHitHeight), seg))
            x += w + gap
        }
        return out
    }

    private func segmentIndex(at point: NSPoint) -> Int? {
        for (idx, pair) in segmentRects.enumerated() {
            let hit = pair.0.insetBy(dx: -1, dy: -4)
            if hit.contains(point) { return idx }
        }
        return nil
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let idx = segmentIndex(at: pt)
        hoveredIndex = idx
        if idx != nil { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
    }

    override func mouseExited(with event: NSEvent) {
        hoveredIndex = nil
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if let idx = segmentIndex(at: pt), segmentRects.indices.contains(idx) {
            onSelectCategory?(segmentRects[idx].1.category)
        }
    }

    private func updateLegendText() {
        guard totalBytes > 0, !segments.isEmpty else {
            legendLabel.attributedStringValue = NSAttributedString(string: "")
            return
        }

        if let idx = hoveredIndex, segments.indices.contains(idx) {
            let seg = segments[idx]
            let pct = Double(seg.bytes) * 100.0 / Double(totalBytes)
            let attr = NSMutableAttributedString()
            attr.append(NSAttributedString(string: "● ", attributes: [
                .foregroundColor: seg.color,
                .font: NSFont.systemFont(ofSize: 11, weight: .bold)
            ]))
            let detail = String(format: "%@ · %@（占 %.1f%%）· 点击跳转此分类".localized, seg.title, Format.bytes(seg.bytes), pct)
            attr.append(NSAttributedString(string: detail, attributes: [
                .foregroundColor: NSColor.labelColor,
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            ]))
            legendLabel.attributedStringValue = attr
            return
        }

        let top = segments.sorted { $0.bytes > $1.bytes }.prefix(6)
        let attr = NSMutableAttributedString()
        for (i, seg) in top.enumerated() {
            if i > 0 {
                attr.append(NSAttributedString(string: "   ", attributes: [.font: NSFont.systemFont(ofSize: 10.5)]))
            }
            let pct = Double(seg.bytes) * 100.0 / Double(totalBytes)
            attr.append(NSAttributedString(string: "● ", attributes: [
                .foregroundColor: seg.color,
                .font: NSFont.systemFont(ofSize: 10)
            ]))
            let piece = String(format: "%@ %.0f%%", seg.title, max(1, pct.rounded()))
            attr.append(NSAttributedString(string: piece, attributes: [
                .foregroundColor: NSColor.secondaryLabelColor,
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
            ]))
        }
        legendLabel.attributedStringValue = attr
    }

    override func draw(_ dirtyRect: NSRect) {
        let track = barRect
        let radius = track.height / 2
        let clipPath = NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        clipPath.addClip()

        NSColor.separatorColor.withAlphaComponent(0.24).setFill()
        track.fill()

        let rects = computeRects()
        segmentRects = rects
        for (idx, pair) in rects.enumerated() {
            let isDimmed = (hoveredIndex != nil && hoveredIndex != idx)
            let fill = isDimmed ? pair.1.color.withAlphaComponent(0.42) : pair.1.color
            fill.setFill()
            NSBezierPath(roundedRect: pair.0, xRadius: 1.5, yRadius: 1.5).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

// MARK: - 语义圆角胶囊标签（支持点击交互）

final class CleanerPillBadge: NSBox {
    private let label = NSTextField(labelWithString: "")
    private var baseColor: NSColor = .secondaryLabelColor
    private var tracking: NSTrackingArea?
    private var isHovered = false { didSet { updateFill() } }

    var onClick: (() -> Void)? {
        didSet { updateFill() }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        boxType = .custom
        borderWidth = 0
        cornerRadius = 5
        contentViewMargins = .zero

        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 10, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        (contentView ?? self).addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(text: String, color: NSColor, onClick: (() -> Void)? = nil) {
        self.baseColor = color
        self.onClick = onClick
        label.stringValue = text
        label.textColor = color
        updateFill()
    }

    private func updateFill() {
        let alpha: CGFloat = (onClick != nil && isHovered) ? 0.25 : 0.13
        fillColor = baseColor.withAlphaComponent(alpha)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard onClick != nil else { return }
        isHovered = true
        NSCursor.pointingHand.set()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        if onClick != nil { NSCursor.arrow.set() }
    }

    override func mouseDown(with event: NSEvent) {
        if let onClick { onClick() } else { super.mouseDown(with: event) }
    }
}

// MARK: - 重复文件同组位置对照 Popover

final class CleanerDuplicatePeersViewController: NSViewController {
    struct PeerEntry {
        let itemIndex: Int
        let url: URL
        let name: String
        let modified: Date
        let isKeepRecommended: Bool
        let isSelected: Bool
    }

    private let groupID: Int
    private let singleSize: Int64
    private let peers: [PeerEntry]
    private let onLocate: (URL) -> Void
    private let onMakeKeep: (Int) -> Void

    init(groupID: Int,
         singleSize: Int64,
         peers: [PeerEntry],
         onLocate: @escaping (URL) -> Void,
         onMakeKeep: @escaping (Int) -> Void) {
        self.groupID = groupID
        self.singleSize = singleSize
        self.peers = peers
        self.onLocate = onLocate
        self.onMakeKeep = onMakeKeep
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let width: CGFloat = 470
        let root = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 100))

        let titleLabel = NSTextField(labelWithString: String(format: "重复组 #%d · 共 %d 份完全相同（单份 %@）".localized, groupID, peers.count, Format.bytes(singleSize)))
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        root.addSubview(titleLabel)

        let noteLabel = NSTextField(wrappingLabelWithString: "经 SHA-256 逐字节比对内容 100% 一致。点击右侧按钮可定位文件，或指定改留任意一份。".localized)
        noteLabel.translatesAutoresizingMaskIntoConstraints = false
        noteLabel.font = .systemFont(ofSize: 11)
        noteLabel.textColor = .secondaryLabelColor
        root.addSubview(noteLabel)

        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        root.addSubview(stack)

        let df = DateFormatter()
        df.dateStyle = .short
        df.timeStyle = .short

        for entry in peers {
            let rowBox = NSBox()
            rowBox.translatesAutoresizingMaskIntoConstraints = false
            rowBox.boxType = .custom
            rowBox.borderWidth = 0
            rowBox.cornerRadius = 8
            rowBox.fillColor = entry.isKeepRecommended
                ? NSColor.systemGreen.withAlphaComponent(0.08)
                : NSColor.quaternaryLabelColor.withAlphaComponent(0.28)
            rowBox.contentViewMargins = .zero

            let nameLbl = NSTextField(labelWithString: entry.name)
            nameLbl.translatesAutoresizingMaskIntoConstraints = false
            nameLbl.font = .systemFont(ofSize: 12, weight: .medium)
            nameLbl.lineBreakMode = .byTruncatingMiddle
            nameLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let badge = CleanerPillBadge()
            badge.translatesAutoresizingMaskIntoConstraints = false
            badge.configure(
                text: entry.isKeepRecommended ? "推荐保留".localized : "多余副本".localized,
                color: entry.isKeepRecommended ? .systemGreen : .systemOrange
            )

            let dirText = (entry.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
            let pathLbl = NSTextField(labelWithString: "\(dirText) · \(df.string(from: entry.modified))")
            pathLbl.translatesAutoresizingMaskIntoConstraints = false
            pathLbl.font = .systemFont(ofSize: 10.5)
            pathLbl.textColor = .secondaryLabelColor
            pathLbl.lineBreakMode = .byTruncatingMiddle
            pathLbl.toolTip = entry.url.path
            pathLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let locateBtn = CleanerPillButton(title: "定位".localized, style: .soft, height: 24, horizontalPadding: 10, fontSize: 11)
            locateBtn.translatesAutoresizingMaskIntoConstraints = false
            locateBtn.onClick = { [weak self] in self?.onLocate(entry.url) }

            let keepBtn = CleanerPillButton(title: "改留此份".localized, style: .soft, height: 24, horizontalPadding: 10, fontSize: 11)
            keepBtn.translatesAutoresizingMaskIntoConstraints = false
            keepBtn.isHidden = entry.isKeepRecommended
            keepBtn.onClick = { [weak self] in self?.onMakeKeep(entry.itemIndex) }

            let content = rowBox.contentView ?? rowBox
            content.addSubview(nameLbl)
            content.addSubview(badge)
            content.addSubview(pathLbl)
            content.addSubview(keepBtn)
            content.addSubview(locateBtn)

            NSLayoutConstraint.activate([
                rowBox.widthAnchor.constraint(equalToConstant: width - 28),
                rowBox.heightAnchor.constraint(equalToConstant: 46),

                nameLbl.leadingAnchor.constraint(equalTo: rowBox.leadingAnchor, constant: 10),
                nameLbl.topAnchor.constraint(equalTo: rowBox.topAnchor, constant: 6),

                badge.leadingAnchor.constraint(equalTo: nameLbl.trailingAnchor, constant: 6),
                badge.centerYAnchor.constraint(equalTo: nameLbl.centerYAnchor),
                badge.trailingAnchor.constraint(lessThanOrEqualTo: keepBtn.leadingAnchor, constant: -8),

                pathLbl.leadingAnchor.constraint(equalTo: nameLbl.leadingAnchor),
                pathLbl.topAnchor.constraint(equalTo: nameLbl.bottomAnchor, constant: 2),
                pathLbl.trailingAnchor.constraint(lessThanOrEqualTo: keepBtn.leadingAnchor, constant: -8),

                locateBtn.trailingAnchor.constraint(equalTo: rowBox.trailingAnchor, constant: -8),
                locateBtn.centerYAnchor.constraint(equalTo: rowBox.centerYAnchor),

                keepBtn.trailingAnchor.constraint(equalTo: locateBtn.leadingAnchor, constant: -6),
                keepBtn.centerYAnchor.constraint(equalTo: rowBox.centerYAnchor)
            ])

            stack.addArrangedSubview(rowBox)
        }

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            titleLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            titleLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),

            noteLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            noteLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            noteLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),

            stack.topAnchor.constraint(equalTo: noteLabel.bottomAnchor, constant: 10),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14)
        ])

        let calcHeight = CGFloat(min(420, 74 + peers.count * 52))
        self.preferredContentSize = NSSize(width: width, height: calcHeight)
        self.view = root
    }
}

// MARK: - 右侧悬停浅蓝 / 按下深蓝定位按钮（复用 InteractiveTintButton）

final class CleanerLocateButton: InteractiveTintButton {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        bezelStyle = .inline
        isBordered = false
        image = Theme.symbol("arrow.up.forward.square", size: 13.5, weight: .regular)
        toolTip = "在 Maple 中定位".localized
        handleInteractionStateChanged()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func handleInteractionStateChanged() {
        contentTintColor = resolvedInteractiveColor(normalEmphasizedAlpha: 0.9)
    }
}

// MARK: - 左侧大纲单元格

final class CleanerSidebarCellView: NSTableCellView {
    private let checkbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let iconBadge = NSBox()
    private let iconView = NSImageView()
    private let appIconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    private let sizeLabel = NSTextField(labelWithString: "")
    var onToggleCheck: ((Bool) -> Void)?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        checkbox.translatesAutoresizingMaskIntoConstraints = false
        checkbox.allowsMixedState = true
        checkbox.target = self
        checkbox.action = #selector(checkChanged)
        addSubview(checkbox)

        iconBadge.translatesAutoresizingMaskIntoConstraints = false
        iconBadge.boxType = .custom
        iconBadge.borderWidth = 0
        iconBadge.cornerRadius = 6
        iconBadge.contentViewMargins = .zero
        addSubview(iconBadge)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        (iconBadge.contentView ?? iconBadge).addSubview(iconView)

        appIconView.translatesAutoresizingMaskIntoConstraints = false
        appIconView.imageScaling = .scaleProportionallyDown
        appIconView.isHidden = true
        addSubview(appIconView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(titleLabel)

        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = .systemFont(ofSize: 10.5)
        countLabel.textColor = .tertiaryLabelColor
        countLabel.lineBreakMode = .byTruncatingTail
        countLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(countLabel)

        sizeLabel.translatesAutoresizingMaskIntoConstraints = false
        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        sizeLabel.textColor = .secondaryLabelColor
        sizeLabel.alignment = .right
        sizeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(sizeLabel)

        NSLayoutConstraint.activate([
            checkbox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            checkbox.centerYAnchor.constraint(equalTo: centerYAnchor),
            checkbox.widthAnchor.constraint(equalToConstant: 16),

            iconBadge.leadingAnchor.constraint(equalTo: checkbox.trailingAnchor, constant: 5),
            iconBadge.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconBadge.widthAnchor.constraint(equalToConstant: 23),
            iconBadge.heightAnchor.constraint(equalToConstant: 23),

            iconView.centerXAnchor.constraint(equalTo: iconBadge.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconBadge.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 13),
            iconView.heightAnchor.constraint(equalToConstant: 13),

            appIconView.leadingAnchor.constraint(equalTo: checkbox.trailingAnchor, constant: 5),
            appIconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            appIconView.widthAnchor.constraint(equalToConstant: 20),
            appIconView.heightAnchor.constraint(equalToConstant: 20),

            titleLabel.leadingAnchor.constraint(equalTo: iconBadge.trailingAnchor, constant: 7),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: sizeLabel.leadingAnchor, constant: -6),

            countLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            countLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1),
            countLabel.trailingAnchor.constraint(lessThanOrEqualTo: sizeLabel.leadingAnchor, constant: -6),

            sizeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            sizeLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configureCategory(result: CleanerCategoryResult) {
        iconBadge.isHidden = false
        appIconView.isHidden = true
        let accent = result.category.accentColor
        iconBadge.fillColor = accent.withAlphaComponent(0.14)
        iconView.image = Theme.symbol(result.category.symbolName, size: 12.5, weight: .medium)
        iconView.contentTintColor = accent

        titleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.stringValue = result.category.title
        let fullTip = "\(result.category.title)\n\(result.category.subtitle)"
        self.toolTip = fullTip
        titleLabel.toolTip = fullTip

        applyCounts(total: result.items.count, selected: result.selectedCount, totalSize: result.totalSize)
    }

    func configureSubGroup(_ group: CleanerSubGroup, parentCategory: CleanerCategory) {
        if parentCategory == .appData, let appPath = group.bundlePath {
            iconBadge.isHidden = true
            appIconView.isHidden = false
            appIconView.image = CleanerIconCache.appIcon(forPath: appPath)
        } else {
            iconBadge.isHidden = false
            appIconView.isHidden = true
            let accent: NSColor
            if group.isOrphanedGroup {
                accent = .systemPurple
            } else if group.id == CleanerSubGroupID.sysHotCaches {
                accent = .systemBlue
            } else {
                accent = parentCategory.accentColor
            }
            iconBadge.fillColor = accent.withAlphaComponent(0.12)
            iconView.image = Theme.symbol(group.symbolName, size: 11.5, weight: .medium)
            iconView.contentTintColor = accent
        }

        titleLabel.font = .systemFont(ofSize: 12, weight: .regular)
        titleLabel.stringValue = group.title
        let tip = String(format: "%@ · 共 %d 项（%@）".localized, group.title, group.itemIndices.count, Format.bytes(group.totalSize))
        self.toolTip = tip
        titleLabel.toolTip = tip

        applyCounts(total: group.itemIndices.count, selected: group.selectedCount, totalSize: group.totalSize)
    }

    private func applyCounts(total: Int, selected: Int, totalSize: Int64) {
        checkbox.isEnabled = total > 0
        if total == 0 || selected == 0 {
            checkbox.state = .off
        } else if selected == total {
            checkbox.state = .on
        } else {
            checkbox.state = .mixed
        }

        if total == 0 {
            countLabel.stringValue = "无项目".localized
        } else if selected > 0 {
            countLabel.stringValue = String(format: "已选 %d / %d 项".localized, selected, total)
        } else {
            countLabel.stringValue = String(format: "%d 项".localized, total)
        }

        if totalSize > 0 {
            sizeLabel.stringValue = Format.bytes(totalSize)
            sizeLabel.textColor = selected > 0 ? .controlAccentColor : .secondaryLabelColor
        } else if total > 0 {
            sizeLabel.stringValue = String(format: "%d 项".localized, total)
            sizeLabel.textColor = selected > 0 ? .controlAccentColor : .secondaryLabelColor
        } else {
            sizeLabel.stringValue = "0 B"
            sizeLabel.textColor = .tertiaryLabelColor
        }
    }

    @objc private func checkChanged() {
        let shouldSelect = (checkbox.state != .off)
        onToggleCheck?(shouldSelect)
    }
}

// MARK: - 右侧分组标题条（无边框内联按钮）

final class CleanerSectionHeaderCell: NSTableCellView {
    private let bgBox = NSBox()
    private let iconView = NSImageView()
    private var iconWidthConstraint: NSLayoutConstraint?
    private var iconHeightConstraint: NSLayoutConstraint?
    private let titleLabel = NSTextField(labelWithString: "")
    private let trailingLabel = NSTextField(labelWithString: "")
    private let actionBtn = CleanerPillButton(title: "", style: .soft, height: 21, horizontalPadding: 8, fontSize: 10.5)
    var onAction: (() -> Void)?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        bgBox.translatesAutoresizingMaskIntoConstraints = false
        bgBox.boxType = .custom
        bgBox.borderWidth = 0
        bgBox.cornerRadius = 6
        bgBox.contentViewMargins = .zero
        addSubview(bgBox)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        (bgBox.contentView ?? bgBox).addSubview(iconView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        (bgBox.contentView ?? bgBox).addSubview(titleLabel)

        trailingLabel.translatesAutoresizingMaskIntoConstraints = false
        trailingLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        trailingLabel.alignment = .right
        trailingLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        actionBtn.translatesAutoresizingMaskIntoConstraints = false
        actionBtn.isHidden = true
        actionBtn.onClick = { [weak self] in self?.onAction?() }

        let rightStack = NSStackView(views: [trailingLabel, actionBtn])
        rightStack.translatesAutoresizingMaskIntoConstraints = false
        rightStack.orientation = .horizontal
        rightStack.alignment = .centerY
        rightStack.spacing = 8
        (bgBox.contentView ?? bgBox).addSubview(rightStack)

        let iw = iconView.widthAnchor.constraint(equalToConstant: 13)
        let ih = iconView.heightAnchor.constraint(equalToConstant: 13)
        iconWidthConstraint = iw
        iconHeightConstraint = ih

        NSLayoutConstraint.activate([
            bgBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            bgBox.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            bgBox.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            bgBox.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),

            iconView.leadingAnchor.constraint(equalTo: bgBox.leadingAnchor, constant: 8),
            iconView.centerYAnchor.constraint(equalTo: bgBox.centerYAnchor),
            iw,
            ih,

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            titleLabel.centerYAnchor.constraint(equalTo: bgBox.centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: rightStack.leadingAnchor, constant: -8),

            rightStack.trailingAnchor.constraint(equalTo: bgBox.trailingAnchor, constant: -8),
            rightStack.centerYAnchor.constraint(equalTo: bgBox.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(title: String,
                   trailingText: String,
                   symbolName: String,
                   accentColor: NSColor,
                   appBundlePath: String? = nil,
                   actionTitle: String? = nil,
                   onAction: (() -> Void)? = nil) {
        bgBox.fillColor = accentColor.withAlphaComponent(0.08)
        if let appPath = appBundlePath, !appPath.isEmpty {
            iconView.image = CleanerIconCache.appIcon(forPath: appPath)
            iconView.contentTintColor = nil
            iconWidthConstraint?.constant = 16
            iconHeightConstraint?.constant = 16
        } else {
            iconView.image = Theme.symbol(symbolName, size: 11, weight: .medium)
            iconView.contentTintColor = accentColor
            iconWidthConstraint?.constant = 13
            iconHeightConstraint?.constant = 13
        }
        titleLabel.stringValue = title
        trailingLabel.stringValue = trailingText
        trailingLabel.textColor = accentColor
        self.onAction = onAction
        if let actionTitle {
            actionBtn.title = actionTitle
            actionBtn.isHidden = false
        } else {
            actionBtn.isHidden = true
        }
    }
}

// MARK: - 右侧明细行单元格

final class CleanerItemCellView: NSTableCellView {
    private let checkbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    let badgeView = CleanerPillBadge()
    private let subLabel = NSTextField(labelWithString: "")
    private let sizeLabel = NSTextField(labelWithString: "")
    private let locateBtn = CleanerLocateButton()

    var onToggleCheck: ((Bool) -> Void)?
    var onLocate: (() -> Void)?
    var onBadgeClick: ((NSView) -> Void)?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        checkbox.translatesAutoresizingMaskIntoConstraints = false
        checkbox.target = self
        checkbox.action = #selector(checkChanged)
        addSubview(checkbox)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        addSubview(iconView)

        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        addSubview(nameLabel)

        badgeView.translatesAutoresizingMaskIntoConstraints = false
        badgeView.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(badgeView)

        subLabel.translatesAutoresizingMaskIntoConstraints = false
        subLabel.font = .systemFont(ofSize: 11)
        subLabel.textColor = .secondaryLabelColor
        subLabel.lineBreakMode = .byTruncatingMiddle
        subLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(subLabel)

        sizeLabel.translatesAutoresizingMaskIntoConstraints = false
        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        sizeLabel.textColor = .secondaryLabelColor
        sizeLabel.alignment = .right
        sizeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(sizeLabel)

        locateBtn.translatesAutoresizingMaskIntoConstraints = false
        locateBtn.target = self
        locateBtn.action = #selector(locateClicked)
        addSubview(locateBtn)

        NSLayoutConstraint.activate([
            checkbox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            checkbox.centerYAnchor.constraint(equalTo: centerYAnchor),
            checkbox.widthAnchor.constraint(equalToConstant: 16),

            iconView.leadingAnchor.constraint(equalTo: checkbox.trailingAnchor, constant: 8),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),

            nameLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 9),
            nameLabel.topAnchor.constraint(equalTo: topAnchor, constant: 6),

            badgeView.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 6),
            badgeView.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),
            badgeView.trailingAnchor.constraint(lessThanOrEqualTo: sizeLabel.leadingAnchor, constant: -10),

            subLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            subLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 3),
            subLabel.trailingAnchor.constraint(lessThanOrEqualTo: sizeLabel.leadingAnchor, constant: -10),

            locateBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            locateBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
            locateBtn.widthAnchor.constraint(equalToConstant: 20),
            locateBtn.heightAnchor.constraint(equalToConstant: 20),

            sizeLabel.trailingAnchor.constraint(equalTo: locateBtn.leadingAnchor, constant: -8),
            sizeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            sizeLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 66)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(item: CleanerItem) {
        checkbox.state = item.isSelected ? .on : .off
        iconView.image = CleanerIconCache.icon(forFilePath: item.url.path, isDirectory: item.isDirectory, appBundlePath: item.isDirectory ? item.appBundlePath : nil)
        nameLabel.stringValue = item.name

        let dirPath = (item.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        let isDup = (item.treeGroupID == CleanerSubGroupID.ldDuplicates)
        if isDup {
            subLabel.stringValue = String(format: "位于 %@ · %@".localized, dirPath, item.explanation)
        } else if !item.explanation.isEmpty {
            subLabel.stringValue = "\(item.explanation) · \(dirPath)"
        } else {
            subLabel.stringValue = dirPath
        }

        let pillColor: NSColor
        var badgeText = item.detailTag
        var clickHandler: (() -> Void)? = nil

        if isDup {
            pillColor = item.isKeepRecommended ? .systemGreen : .systemOrange
            badgeText = "\(item.detailTag) ▾"
            clickHandler = { [weak self] in
                guard let self else { return }
                self.onBadgeClick?(self.badgeView)
            }
            badgeView.toolTip = "点击查看同组全部重复文件位置，或切换保留项".localized
        } else if item.isOrphanedApp {
            pillColor = .systemPurple
            badgeView.toolTip = nil
        } else if item.isActiveHotCache {
            pillColor = .systemBlue
            badgeView.toolTip = "近 30 天内正在使用的热缓存，保留可维持软件流畅加载".localized
        } else if item.category == .unusedApps {
            pillColor = .systemIndigo
            badgeView.toolTip = nil
        } else {
            pillColor = item.safetyLevel.badgeColor
            badgeView.toolTip = nil
        }
        badgeView.configure(text: badgeText, color: pillColor, onClick: clickHandler)

        sizeLabel.stringValue = item.size > 0 ? Format.bytes(item.size) : "空".localized

        var tipLines = [item.url.path]
        if !item.explanation.isEmpty {
            tipLines.append(item.explanation)
        }
        if !item.duplicatePeers.isEmpty {
            tipLines.append("其他完全相同的副本位置：".localized)
            tipLines.append(contentsOf: item.duplicatePeers.map { "  • \($0)" })
        }
        let fullTip = tipLines.joined(separator: "\n")
        self.toolTip = fullTip
        subLabel.toolTip = fullTip
    }

    @objc private func checkChanged() {
        onToggleCheck?(checkbox.state == .on)
    }

    @objc private func locateClicked() {
        onLocate?()
    }
}

// MARK: - 顶部无边框双模式切换轨道（空间扫描 | 应用卸载）

final class CleanerModeSegmentView: NSView {
    var onSelect: ((Int) -> Void)?
    private(set) var selectedIndex: Int = 0

    private let trackBox = NSBox()
    private let stack = NSStackView()
    private var tabButtons: [ModeTab] = []

    private final class ModeTab: NSControl {
        var onClick: (() -> Void)?
        var isActive = false { didSet { updateVisual() } }
        private let bgBox = NSBox()
        private let iconView = NSImageView()
        private let titleLabel = NSTextField(labelWithString: "")
        private var tracking: NSTrackingArea?
        private var isHovered = false { didSet { updateVisual() } }

        init(title: String, symbolName: String) {
            super.init(frame: .zero)
            wantsLayer = true

            bgBox.translatesAutoresizingMaskIntoConstraints = false
            bgBox.boxType = .custom
            bgBox.borderWidth = 0
            bgBox.cornerRadius = 7.5
            bgBox.contentViewMargins = .zero
            addSubview(bgBox)

            iconView.translatesAutoresizingMaskIntoConstraints = false
            iconView.image = Theme.symbol(symbolName, size: 12.5, weight: .semibold)
            iconView.imageScaling = .scaleProportionallyDown

            titleLabel.translatesAutoresizingMaskIntoConstraints = false
            titleLabel.stringValue = title
            titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
            titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

            let inner = NSStackView(views: [iconView, titleLabel])
            inner.translatesAutoresizingMaskIntoConstraints = false
            inner.orientation = .horizontal
            inner.alignment = .centerY
            inner.spacing = 6
            (bgBox.contentView ?? bgBox).addSubview(inner)

            NSLayoutConstraint.activate([
                heightAnchor.constraint(equalToConstant: 28),
                bgBox.topAnchor.constraint(equalTo: topAnchor),
                bgBox.leadingAnchor.constraint(equalTo: leadingAnchor),
                bgBox.trailingAnchor.constraint(equalTo: trailingAnchor),
                bgBox.bottomAnchor.constraint(equalTo: bottomAnchor),

                iconView.widthAnchor.constraint(equalToConstant: 14),
                iconView.heightAnchor.constraint(equalToConstant: 14),

                inner.leadingAnchor.constraint(equalTo: bgBox.leadingAnchor, constant: 14),
                inner.trailingAnchor.constraint(equalTo: bgBox.trailingAnchor, constant: -14),
                inner.centerYAnchor.constraint(equalTo: bgBox.centerYAnchor)
            ])
            updateVisual()
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func updateTitle(_ title: String) {
            titleLabel.stringValue = title
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) {
            isHovered = true
            NSCursor.pointingHand.set()
        }

        override func mouseExited(with event: NSEvent) {
            isHovered = false
            NSCursor.arrow.set()
        }

        override func mouseDown(with event: NSEvent) {
            onClick?()
        }

        private func updateVisual() {
            if isActive {
                bgBox.fillColor = .controlBackgroundColor
                titleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
                titleLabel.textColor = .labelColor
                iconView.contentTintColor = .controlAccentColor
            } else {
                bgBox.fillColor = isHovered ? NSColor.labelColor.withAlphaComponent(0.05) : .clear
                titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
                titleLabel.textColor = isHovered ? .labelColor : .secondaryLabelColor
                iconView.contentTintColor = isHovered ? .labelColor : .secondaryLabelColor
            }
        }
    }

    init(items: [(title: String, symbolName: String)]) {
        super.init(frame: .zero)
        wantsLayer = true

        trackBox.translatesAutoresizingMaskIntoConstraints = false
        trackBox.boxType = .custom
        trackBox.borderWidth = 0
        trackBox.cornerRadius = 10
        trackBox.fillColor = NSColor.labelColor.withAlphaComponent(0.065)
        trackBox.contentViewMargins = .zero
        addSubview(trackBox)

        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 3
        (trackBox.contentView ?? trackBox).addSubview(stack)

        for (idx, item) in items.enumerated() {
            let tab = ModeTab(title: item.title, symbolName: item.symbolName)
            tab.onClick = { [weak self] in
                guard let self else { return }
                if self.selectedIndex != idx {
                    self.setSelectedIndex(idx)
                    self.onSelect?(idx)
                }
            }
            tabButtons.append(tab)
            stack.addArrangedSubview(tab)
        }

        NSLayoutConstraint.activate([
            trackBox.topAnchor.constraint(equalTo: topAnchor),
            trackBox.leadingAnchor.constraint(equalTo: leadingAnchor),
            trackBox.trailingAnchor.constraint(equalTo: trailingAnchor),
            trackBox.bottomAnchor.constraint(equalTo: bottomAnchor),

            stack.topAnchor.constraint(equalTo: trackBox.topAnchor, constant: 3),
            stack.bottomAnchor.constraint(equalTo: trackBox.bottomAnchor, constant: -3),
            stack.leadingAnchor.constraint(equalTo: trackBox.leadingAnchor, constant: 3),
            stack.trailingAnchor.constraint(equalTo: trackBox.trailingAnchor, constant: -3)
        ])

        setSelectedIndex(0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setSelectedIndex(_ index: Int) {
        selectedIndex = index
        for (i, tab) in tabButtons.enumerated() {
            tab.isActive = (i == index)
        }
    }

    func updateTitles(_ titles: [String]) {
        for (i, title) in titles.enumerated() where tabButtons.indices.contains(i) {
            tabButtons[i].updateTitle(title)
        }
    }
}

// MARK: - 右侧无边框 Tag 筛选条（支持默认隐藏「建议保留 / 慎删」项）

final class CleanerFilterBarView: NSView {
    struct FilterOption: Equatable {
        let id: String
        let title: String
        let count: Int?
        let accent: NSColor
        let toolTip: String?

        static func == (lhs: FilterOption, rhs: FilterOption) -> Bool {
            lhs.id == rhs.id && lhs.title == rhs.title && lhs.count == rhs.count && lhs.toolTip == rhs.toolTip
        }
    }

    var onSelect: ((String) -> Void)?

    private let scrollView = NSScrollView()
    private let stack = NSStackView()
    private var currentOptions: [FilterOption] = []
    private var currentSelectedID: String = ""

    private final class FilterPill: NSControl {
        var onClick: (() -> Void)?
        private let option: FilterOption
        private var isActive: Bool
        private let bgBox = NSBox()
        private let titleLabel = NSTextField(labelWithString: "")
        private let countLabel = NSTextField(labelWithString: "")
        private var tracking: NSTrackingArea?
        private var isHovered = false { didSet { updateVisual() } }

        init(option: FilterOption, isActive: Bool) {
            self.option = option
            self.isActive = isActive
            super.init(frame: .zero)
            wantsLayer = true
            self.toolTip = option.toolTip

            bgBox.translatesAutoresizingMaskIntoConstraints = false
            bgBox.boxType = .custom
            bgBox.borderWidth = 0
            bgBox.cornerRadius = 11
            bgBox.contentViewMargins = .zero
            addSubview(bgBox)

            titleLabel.translatesAutoresizingMaskIntoConstraints = false
            titleLabel.stringValue = option.title
            titleLabel.font = .systemFont(ofSize: 11.5, weight: isActive ? .semibold : .medium)
            titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

            let inner = NSStackView(views: [titleLabel])
            inner.translatesAutoresizingMaskIntoConstraints = false
            inner.orientation = .horizontal
            inner.alignment = .centerY
            inner.spacing = 4

            if let count = option.count {
                countLabel.translatesAutoresizingMaskIntoConstraints = false
                countLabel.stringValue = "\(count)"
                countLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
                countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
                inner.addArrangedSubview(countLabel)
            } else {
                countLabel.isHidden = true
            }
            (bgBox.contentView ?? bgBox).addSubview(inner)

            let trailingPad: CGFloat = (option.count == nil) ? -9 : -8
            NSLayoutConstraint.activate([
                heightAnchor.constraint(equalToConstant: 22),
                bgBox.topAnchor.constraint(equalTo: topAnchor),
                bgBox.leadingAnchor.constraint(equalTo: leadingAnchor),
                bgBox.trailingAnchor.constraint(equalTo: trailingAnchor),
                bgBox.bottomAnchor.constraint(equalTo: bottomAnchor),

                inner.leadingAnchor.constraint(equalTo: bgBox.leadingAnchor, constant: 9),
                inner.trailingAnchor.constraint(equalTo: bgBox.trailingAnchor, constant: trailingPad),
                inner.centerYAnchor.constraint(equalTo: bgBox.centerYAnchor)
            ])
            updateVisual()
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) {
            isHovered = true
            NSCursor.pointingHand.set()
        }

        override func mouseExited(with event: NSEvent) {
            isHovered = false
            NSCursor.arrow.set()
        }

        override func mouseDown(with event: NSEvent) {
            onClick?()
        }

        private func updateVisual() {
            if isActive {
                bgBox.fillColor = option.accent.withAlphaComponent(0.16)
                titleLabel.textColor = option.accent
                countLabel.textColor = option.accent.withAlphaComponent(0.85)
            } else {
                bgBox.fillColor = NSColor.labelColor.withAlphaComponent(isHovered ? 0.095 : 0.055)
                titleLabel.textColor = isHovered ? .labelColor : .secondaryLabelColor
                countLabel.textColor = .tertiaryLabelColor
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.scrollerStyle = .overlay
        addSubview(scrollView)

        let doc = NSView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = doc

        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        doc.addSubview(stack)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            doc.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            doc.bottomAnchor.constraint(equalTo: scrollView.contentView.bottomAnchor),
            doc.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            doc.trailingAnchor.constraint(greaterThanOrEqualTo: scrollView.contentView.trailingAnchor),

            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: doc.trailingAnchor, constant: -14),
            stack.centerYAnchor.constraint(equalTo: doc.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(options: [FilterOption], selectedID: String) {
        if options == currentOptions && selectedID == currentSelectedID { return }
        currentOptions = options
        currentSelectedID = selectedID

        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for option in options {
            let pill = FilterPill(option: option, isActive: option.id == selectedID)
            pill.onClick = { [weak self] in
                self?.onSelect?(option.id)
            }
            stack.addArrangedSubview(pill)
        }
    }
}

// MARK: - 重复文件合集折叠卡片行（默认收起为 1 行，点击展开所有副本，右侧一键留 1 份清其余）

final class CleanerDuplicateGroupCellView: NSTableCellView {
    private let cardBox = NSBox()
    private let chevronBadge = NSBox()
    private let chevronView = NSImageView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let countBadge = CleanerPillBadge()
    private let cautionBadge = CleanerPillBadge()
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let quickDedupButton = CleanerPillButton(title: "留 1 份清其余".localized, style: .soft, height: 24, horizontalPadding: 10, fontSize: 11)

    private var tracking: NSTrackingArea?
    private var isCardHovered = false { didSet { if oldValue != isCardHovered { updateVisualState() } } }
    private var isCardPressed = false { didSet { if oldValue != isCardPressed { updateVisualState() } } }
    private var isExpandedState = false
    private var isCautionState = false

    var onToggleExpand: (() -> Void)?
    var onQuickDeduplicate: (() -> Void)?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        cardBox.translatesAutoresizingMaskIntoConstraints = false
        cardBox.boxType = .custom
        cardBox.borderWidth = 0
        cardBox.cornerRadius = 8
        cardBox.contentViewMargins = .zero
        cardBox.fillColor = NSColor.labelColor.withAlphaComponent(0.038)
        addSubview(cardBox)

        let content = cardBox.contentView ?? cardBox

        chevronBadge.translatesAutoresizingMaskIntoConstraints = false
        chevronBadge.boxType = .custom
        chevronBadge.borderWidth = 0
        chevronBadge.cornerRadius = 6
        chevronBadge.contentViewMargins = .zero
        content.addSubview(chevronBadge)

        chevronView.translatesAutoresizingMaskIntoConstraints = false
        chevronView.imageScaling = .scaleProportionallyDown
        chevronView.contentTintColor = .secondaryLabelColor
        (chevronBadge.contentView ?? chevronBadge).addSubview(chevronView)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        content.addSubview(iconView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        content.addSubview(titleLabel)

        countBadge.translatesAutoresizingMaskIntoConstraints = false
        countBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
        content.addSubview(countBadge)

        cautionBadge.translatesAutoresizingMaskIntoConstraints = false
        cautionBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
        cautionBadge.isHidden = true
        content.addSubview(cautionBadge)

        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.font = .systemFont(ofSize: 11)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingMiddle
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        content.addSubview(subtitleLabel)

        quickDedupButton.translatesAutoresizingMaskIntoConstraints = false
        quickDedupButton.onClick = { [weak self] in self?.onQuickDeduplicate?() }
        content.addSubview(quickDedupButton)

        NSLayoutConstraint.activate([
            cardBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            cardBox.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            cardBox.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            cardBox.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),

            chevronBadge.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
            chevronBadge.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            chevronBadge.widthAnchor.constraint(equalToConstant: 24),
            chevronBadge.heightAnchor.constraint(equalToConstant: 24),

            chevronView.centerXAnchor.constraint(equalTo: chevronBadge.centerXAnchor),
            chevronView.centerYAnchor.constraint(equalTo: chevronBadge.centerYAnchor),
            chevronView.widthAnchor.constraint(equalToConstant: 12),
            chevronView.heightAnchor.constraint(equalToConstant: 12),

            iconView.leadingAnchor.constraint(equalTo: chevronBadge.trailingAnchor, constant: 8),
            iconView.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 26),
            iconView.heightAnchor.constraint(equalToConstant: 26),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 9),
            titleLabel.topAnchor.constraint(equalTo: content.topAnchor, constant: 7),

            countBadge.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 6),
            countBadge.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),

            cautionBadge.leadingAnchor.constraint(equalTo: countBadge.trailingAnchor, constant: 5),
            cautionBadge.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            cautionBadge.trailingAnchor.constraint(lessThanOrEqualTo: quickDedupButton.leadingAnchor, constant: -10),

            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 3),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: quickDedupButton.leadingAnchor, constant: -10),

            quickDedupButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            quickDedupButton.centerYAnchor.constraint(equalTo: content.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(groupID: Int, items: [CleanerItem], isExpanded: Bool, isCaution: Bool) {
        guard let keep = items.first(where: { $0.isKeepRecommended }) ?? items.first else { return }
        self.isExpandedState = isExpanded
        self.isCautionState = isCaution

        let singleSize = max(0, keep.size)
        let extraCount = max(0, items.count - 1)
        let savableBytes = singleSize * Int64(extraCount)

        chevronView.image = Theme.symbol(isExpanded ? "chevron.down" : "chevron.right", size: 10.5, weight: .semibold)
        chevronBadge.toolTip = isExpanded ? "点击收起副本列表".localized : "点击展开查看全部副本".localized
        iconView.image = CleanerIconCache.icon(forFilePath: keep.url.path, isDirectory: keep.isDirectory)
        titleLabel.stringValue = keep.name

        countBadge.configure(text: String(format: "共 %d 份".localized, items.count), color: .systemPink)
        if isCaution {
            cautionBadge.isHidden = false
            cautionBadge.configure(text: "含程序/仓库文件 · 慎删".localized, color: .systemRed)
            quickDedupButton.style = .destructive
        } else {
            cautionBadge.isHidden = true
            quickDedupButton.style = .soft
        }
        quickDedupButton.title = "留 1 份清其余".localized

        let keepDir = (keep.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        subtitleLabel.stringValue = String(format: "默认保留：%@ · 其余 %d 份可释放 %@".localized, keepDir, extraCount, Format.bytes(savableBytes))

        let allPaths = items.map { ($0.url.path as NSString).abbreviatingWithTildeInPath }
        let tip = (["#\(groupID) · \(keep.name)"] + allPaths.map { "  • \($0)" }).joined(separator: "\n")
        self.toolTip = tip
        subtitleLabel.toolTip = tip
        updateVisualState()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    private func isOverToggleArea(_ pointInSelf: NSPoint) -> Bool {
        guard cardBox.frame.contains(pointInSelf) else { return false }
        let btnRect = convert(quickDedupButton.bounds, from: quickDedupButton)
        return !btnRect.contains(pointInSelf)
    }

    override func mouseEntered(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let over = isOverToggleArea(pt)
        isCardHovered = over
        if over { NSCursor.pointingHand.set() }
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let over = isOverToggleArea(pt)
        isCardHovered = over
        if over {
            NSCursor.pointingHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        isCardHovered = false
        isCardPressed = false
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        let startPt = convert(event.locationInWindow, from: nil)
        guard isOverToggleArea(startPt), let window else {
            super.mouseDown(with: event)
            return
        }
        isCardPressed = true
        defer { isCardPressed = false }
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let pt = convert(next.locationInWindow, from: nil)
            let inside = isOverToggleArea(pt)
            isCardPressed = inside
            if next.type == .leftMouseUp {
                if inside { onToggleExpand?() }
                break
            }
        }
    }

    private func updateVisualState() {
        if isCautionState {
            let bgAlpha: CGFloat = isCardPressed ? 0.13 : (isCardHovered ? 0.10 : 0.065)
            cardBox.fillColor = NSColor.systemRed.withAlphaComponent(bgAlpha)
            chevronBadge.fillColor = NSColor.systemRed.withAlphaComponent(isCardHovered ? 0.22 : 0.13)
            chevronView.contentTintColor = .systemRed
        } else if isExpandedState {
            let bgAlpha: CGFloat = isCardPressed ? 0.14 : (isCardHovered ? 0.11 : 0.08)
            cardBox.fillColor = NSColor.systemPink.withAlphaComponent(bgAlpha)
            chevronBadge.fillColor = NSColor.systemPink.withAlphaComponent(isCardHovered ? 0.24 : 0.16)
            chevronView.contentTintColor = .systemPink
        } else {
            let bgAlpha: CGFloat = isCardPressed ? 0.095 : (isCardHovered ? 0.072 : 0.038)
            cardBox.fillColor = NSColor.labelColor.withAlphaComponent(bgAlpha)
            chevronBadge.fillColor = NSColor.labelColor.withAlphaComponent(isCardHovered ? 0.14 : 0.065)
            chevronView.contentTintColor = isCardHovered ? .labelColor : .secondaryLabelColor
        }
    }
}

