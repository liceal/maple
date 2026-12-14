import AppKit

/// 窗格内联搜索栏（1:1 仿 QSpace Pro 全宽单行样式）：
/// - 整行通栏圆角搜索框，左侧为带下拉箭头的放大镜按钮，右侧为关闭按钮；
/// - 点击左侧图标弹出配置菜单：关键字 / 通配符 / 正则表达式 + 在子文件夹中搜索 / 显示路径；
/// - Esc 一键收起并归还焦点至文件视图。
final class PaneSearchBar: NSView, NSTextFieldDelegate {

    static let barHeight: CGFloat = 34

    enum MatchMode: Int, CaseIterable {
        case keyword = 0
        case wildcard = 1
        case regex = 2

        var title: String {
            switch self {
            case .keyword:  return "关键字".localized
            case .wildcard: return "通配符".localized
            case .regex:    return "正则表达式".localized
            }
        }

        var placeholder: String {
            switch self {
            case .keyword:  return "搜索".localized
            case .wildcard: return "通配符搜索：* 匹配任意字符，? 匹配单个字符（如 *.pdf、IMG_????.png）".localized
            case .regex:    return "正则表达式搜索（如 ^2026.*\\.(png|jpg)$、report_[0-9]+）".localized
            }
        }

        /// 预编译匹配闭包：在搜索开始前只编译一次正则/通配符，避免对数万个文件逐个重复编译 `NSRegularExpression`。
        func makeMatcher(pattern: String) -> (String) -> Bool {
            let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return { _ in true } }
            switch self {
            case .keyword:
                return { name in name.localizedCaseInsensitiveContains(trimmed) }
            case .wildcard:
                let escaped = NSRegularExpression.escapedPattern(for: trimmed)
                    .replacingOccurrences(of: "\\*", with: ".*")
                    .replacingOccurrences(of: "\\?", with: ".")
                let regexPattern = (trimmed.contains("*") || trimmed.contains("?")) ? "^\(escaped)$" : escaped
                guard let regex = try? NSRegularExpression(pattern: regexPattern, options: [.caseInsensitive]) else {
                    return { _ in false }
                }
                return { name in
                    regex.firstMatch(in: name, range: NSRange(location: 0, length: (name as NSString).length)) != nil
                }
            case .regex:
                guard let regex = try? NSRegularExpression(pattern: trimmed, options: [.caseInsensitive]) else {
                    return { _ in false }
                }
                return { name in
                    regex.firstMatch(in: name, range: NSRange(location: 0, length: (name as NSString).length)) != nil
                }
            }
        }

        func matches(name: String, pattern: String) -> Bool {
            makeMatcher(pattern: pattern)(name)
        }
    }

    struct Options: Equatable {
        var matchMode: MatchMode = .keyword
        var searchSubfolders: Bool = false
        var showPath: Bool = false
    }

    var onQueryChanged: ((String, Options) -> Void)?
    var onCloseRequested: (() -> Void)?
    var onFocusResultsRequested: (() -> Void)?

    private let boxView = RecessedSearchBoxView()
    private let optionsButton = NSButton()
    private let inputField = NSTextField()
    private let spinner = NSProgressIndicator()
    private let closeButton = NSButton()
    private let bottomLine = Theme.hairlineView()

    private(set) var options = Options()

    var query: String { inputField.stringValue }
    var isEditingSearchField: Bool {
        guard let fr = window?.firstResponder else { return false }
        return fr === inputField || fr === inputField.currentEditor()
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = true
        setupUI()
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setupUI() {
        boxView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(boxView)

        optionsButton.translatesAutoresizingMaskIntoConstraints = false
        optionsButton.bezelStyle = .inline
        optionsButton.isBordered = false
        optionsButton.image = Self.makeSearchOptionsIcon(for: options.matchMode)
        optionsButton.imagePosition = .imageOnly
        optionsButton.toolTip = "搜索选项".localized
        optionsButton.target = self
        optionsButton.action = #selector(showOptionsMenu(_:))
        boxView.addSubview(optionsButton)

        inputField.translatesAutoresizingMaskIntoConstraints = false
        inputField.isBordered = false
        inputField.isBezeled = false
        inputField.drawsBackground = false
        inputField.focusRingType = .none
        inputField.font = .systemFont(ofSize: 13)
        inputField.textColor = .labelColor
        inputField.placeholderString = "搜索".localized
        inputField.delegate = self
        boxView.addSubview(inputField)

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.style = .spinning
        spinner.controlSize = .mini
        spinner.isDisplayedWhenStopped = false
        spinner.isHidden = true
        boxView.addSubview(spinner)

        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.bezelStyle = .inline
        closeButton.isBordered = false
        closeButton.image = Theme.symbol("xmark", size: 11, weight: .regular)
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.toolTip = "关闭搜索 (Esc)".localized
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        boxView.addSubview(closeButton)

        addSubview(bottomLine)

        NSLayoutConstraint.activate([
            boxView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            boxView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            boxView.centerYAnchor.constraint(equalTo: centerYAnchor),
            boxView.heightAnchor.constraint(equalToConstant: 26),

            optionsButton.leadingAnchor.constraint(equalTo: boxView.leadingAnchor, constant: 6),
            optionsButton.centerYAnchor.constraint(equalTo: boxView.centerYAnchor),
            optionsButton.widthAnchor.constraint(equalToConstant: 28),
            optionsButton.heightAnchor.constraint(equalToConstant: 20),

            inputField.leadingAnchor.constraint(equalTo: optionsButton.trailingAnchor, constant: 4),
            inputField.trailingAnchor.constraint(equalTo: spinner.leadingAnchor, constant: -4),
            inputField.centerYAnchor.constraint(equalTo: boxView.centerYAnchor),

            spinner.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -4),
            spinner.centerYAnchor.constraint(equalTo: boxView.centerYAnchor),
            spinner.widthAnchor.constraint(equalToConstant: 14),
            spinner.heightAnchor.constraint(equalToConstant: 14),

            closeButton.trailingAnchor.constraint(equalTo: boxView.trailingAnchor, constant: -6),
            closeButton.centerYAnchor.constraint(equalTo: boxView.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 20),
            closeButton.heightAnchor.constraint(equalToConstant: 20),

            bottomLine.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomLine.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomLine.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomLine.heightAnchor.constraint(equalToConstant: 1)
        ])
    }

    func setSearching(_ searching: Bool) {
        if searching {
            spinner.isHidden = false
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
            spinner.isHidden = true
        }
    }

    /// 根据当前搜索模式绘制对应的橙色图标 + 右侧小下拉箭头：
    /// - 关键字：放大镜
    /// - 通配符：星号 `*`
    /// - 正则表达式：`.*`
    private static func makeSearchOptionsIcon(for mode: MatchMode) -> NSImage {
        let size = NSSize(width: 26, height: 16)
        let image = NSImage(size: size, flipped: false) { _ in
            let tint = NSColor.systemOrange
            switch mode {
            case .keyword:
                if let mag = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 12.5, weight: .medium)) {
                    let tinted = Self.tintedImage(mag, color: tint)
                    tinted.draw(in: NSRect(x: 1, y: 1, width: 14, height: 14))
                }
            case .wildcard:
                if let star = NSImage(systemSymbolName: "asterisk", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 12, weight: .bold)) {
                    let tinted = Self.tintedImage(star, color: tint)
                    tinted.draw(in: NSRect(x: 2, y: 1.5, width: 13, height: 13))
                }
            case .regex:
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .bold),
                    .foregroundColor: tint,
                    .kern: -0.8
                ]
                let str = NSAttributedString(string: ".*", attributes: attrs)
                let strSize = str.size()
                let x = max(0, (16 - strSize.width) / 2)
                let y = (size.height - strSize.height) / 2 + 0.5
                str.draw(at: NSPoint(x: x, y: y))
            }

            if let chev = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 7.5, weight: .semibold)) {
                let tinted = Self.tintedImage(chev, color: tint)
                tinted.draw(in: NSRect(x: 17, y: 4, width: 8, height: 7))
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    private func updateModeIndicator() {
        optionsButton.image = Self.makeSearchOptionsIcon(for: options.matchMode)
        inputField.placeholderString = options.matchMode.placeholder
        optionsButton.toolTip = "\(options.matchMode.title) · \("搜索选项".localized)"
    }

    private static func tintedImage(_ image: NSImage, color: NSColor) -> NSImage {
        let copy = image.copy() as! NSImage
        copy.lockFocus()
        color.set()
        NSRect(origin: .zero, size: copy.size).fill(using: .sourceAtop)
        copy.unlockFocus()
        copy.isTemplate = false
        return copy
    }

    func focusField() {
        window?.makeFirstResponder(inputField)
        inputField.currentEditor()?.selectAll(nil)
    }

    func reset() {
        inputField.stringValue = ""
        setSearching(false)
    }

    func applyState(query: String, options: Options) {
        self.options = options
        inputField.stringValue = query
        updateModeIndicator()
        setSearching(false)
    }

    @objc private func showOptionsMenu(_ sender: NSButton) {
        let menu = NSMenu()
        menu.autoenablesItems = false

        for mode in MatchMode.allCases {
            let item = NSMenuItem(title: mode.title, action: #selector(matchModePicked(_:)), keyEquivalent: "")
            item.target = self
            item.tag = mode.rawValue
            item.state = (options.matchMode == mode) ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let subItem = NSMenuItem(title: "在子文件夹中搜索".localized, action: #selector(toggleSubfolders), keyEquivalent: "")
        subItem.target = self
        subItem.state = options.searchSubfolders ? .on : .off
        menu.addItem(subItem)

        let pathItem = NSMenuItem(title: "显示路径".localized, action: #selector(toggleShowPath), keyEquivalent: "")
        pathItem.target = self
        pathItem.state = options.showPath ? .on : .off
        menu.addItem(pathItem)

        let pt = NSPoint(x: 0, y: sender.bounds.minY - 4)
        menu.popUp(positioning: nil, at: pt, in: sender)
    }

    @objc private func matchModePicked(_ sender: NSMenuItem) {
        guard let mode = MatchMode(rawValue: sender.tag) else { return }
        options.matchMode = mode
        updateModeIndicator()
        onQueryChanged?(query, options)
    }

    @objc private func toggleSubfolders() {
        options.searchSubfolders.toggle()
        onQueryChanged?(query, options)
    }

    @objc private func toggleShowPath() {
        options.showPath.toggle()
        onQueryChanged?(query, options)
    }

    @objc private func closeClicked() {
        onCloseRequested?()
    }

    func controlTextDidChange(_ obj: Notification) {
        onQueryChanged?(query, options)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            onCloseRequested?()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) || commandSelector == #selector(NSResponder.moveDown(_:)) {
            onFocusResultsRequested?()
            return true
        }
        return false
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Theme.paneBackground.cgColor
        }
        boxView.needsDisplay = true
    }
}

/// 无外描边、带柔和内阴影下沉质感的圆角搜索框底槽（浅/深色模式自动适配）。
private final class RecessedSearchBoxView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let radius: CGFloat = 6.5
        let rect = bounds
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        // 1. 下沉底槽填充色
        let fillColor = isDark
            ? NSColor(white: 1.0, alpha: 0.075).cgColor
            : NSColor(white: 0.0, alpha: 0.045).cgColor
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(fillColor)
        ctx.fillPath()
        ctx.restoreGState()

        // 2. 顶部与四周柔和内阴影（营造自然下沉感，无硬边框线）
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()

        let outerRect = rect.insetBy(dx: -16, dy: -16)
        let shadowPath = CGMutablePath()
        shadowPath.addRect(outerRect)
        shadowPath.addPath(path)

        let innerShadowColor = isDark
            ? NSColor.black.withAlphaComponent(0.55).cgColor
            : NSColor.black.withAlphaComponent(0.16).cgColor
        ctx.setShadow(offset: CGSize(width: 0, height: -1.5), blur: 3.5, color: innerShadowColor)
        ctx.addPath(shadowPath)
        ctx.setFillColor(innerShadowColor)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
