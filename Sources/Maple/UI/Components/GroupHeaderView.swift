import AppKit

/// 通用分组折叠状态机：供列表、图标、分栏视图各自独立持有，零横向耦合。
struct GroupCollapseState {
    private var collapsedTitles: Set<String> = []

    func isCollapsed(_ title: String) -> Bool {
        !title.isEmpty && collapsedTitles.contains(title)
    }

    mutating func toggle(_ title: String) {
        guard !title.isEmpty else { return }
        if collapsedTitles.contains(title) {
            collapsedTitles.remove(title)
        } else {
            collapsedTitles.insert(title)
        }
    }

    mutating func prune(keeping sections: [FileSection]) {
        let valid = Set(sections.map(\.title).filter { !$0.isEmpty })
        collapsedTitles = collapsedTitles.intersection(valid)
    }
}

/// 统一分组头 UI 组件（列表、图标、分栏视图共用）：
/// - 统一高度 28pt，所有元素严格垂直居中
/// - 左侧折叠箭头（chevron.right / chevron.down）+ 分组标题 + 等宽数字计数胶囊
/// - 整行悬停圆角高亮 + 底部 1pt 细腻分隔线，点击触发 `onToggle`
final class GroupHeaderContentView: NSView {

    /// 全视图统一的分组头高度。
    static let height: CGFloat = 28

    private static let chevronConfig = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
    private static let chevronRightImage = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
        .withSymbolConfiguration(chevronConfig)
    private static let chevronDownImage = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
        .withSymbolConfiguration(chevronConfig)

    var onToggle: (() -> Void)?

    private let chevronView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let countPill = NSView()
    private let countLabel = NSTextField(labelWithString: "")
    private let hairline = NSView()
    private var tracking: NSTrackingArea?
    private var isHovered = false {
        didSet {
            guard oldValue != isHovered else { return }
            updateHoverAppearance()
        }
    }

    init(horizontalInset: CGFloat = 12) {
        super.init(frame: .zero)
        wantsLayer = true

        chevronView.translatesAutoresizingMaskIntoConstraints = false
        chevronView.imageScaling = .scaleProportionallyDown
        chevronView.contentTintColor = .secondaryLabelColor
        addSubview(chevronView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(titleLabel)

        countPill.translatesAutoresizingMaskIntoConstraints = false
        countPill.wantsLayer = true
        countPill.layer?.cornerRadius = 7.5
        addSubview(countPill)

        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        countLabel.textColor = .tertiaryLabelColor
        countLabel.alignment = .center
        countPill.addSubview(countLabel)

        hairline.translatesAutoresizingMaskIntoConstraints = false
        hairline.wantsLayer = true
        addSubview(hairline)

        NSLayoutConstraint.activate([
            chevronView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: horizontalInset),
            chevronView.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevronView.widthAnchor.constraint(equalToConstant: 11),
            chevronView.heightAnchor.constraint(equalToConstant: 11),

            titleLabel.leadingAnchor.constraint(equalTo: chevronView.trailingAnchor, constant: 5),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            countPill.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 6),
            countPill.centerYAnchor.constraint(equalTo: centerYAnchor),
            countPill.heightAnchor.constraint(equalToConstant: 15),
            countPill.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -horizontalInset),

            countLabel.leadingAnchor.constraint(equalTo: countPill.leadingAnchor, constant: 5.5),
            countLabel.trailingAnchor.constraint(equalTo: countPill.trailingAnchor, constant: -5.5),
            countLabel.centerYAnchor.constraint(equalTo: countPill.centerYAnchor),

            hairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            hairline.bottomAnchor.constraint(equalTo: bottomAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 1)
        ])

        updateColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self,
                                  userInfo: nil)
        addTrackingArea(area)
        tracking = area
        syncHoverWithMouse()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            isHovered = false
        } else {
            syncHoverWithMouse()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, super.hitTest(point) != nil else { return nil }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        guard !isHidden, event.buttonNumber == 0 else {
            super.mouseDown(with: event)
            return
        }
        isHovered = false
        onToggle?()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
        updateHoverAppearance()
    }

    private func syncHoverWithMouse() {
        guard let win = window, win.isKeyWindow, !isHidden else {
            isHovered = false
            return
        }
        let local = convert(win.mouseLocationOutsideOfEventStream, from: nil)
        isHovered = bounds.contains(local)
    }

    private func updateColors() {
        countPill.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
        hairline.layer?.backgroundColor = Theme.hairline.cgColor
    }

    private func updateHoverAppearance() {
        layer?.backgroundColor = isHovered
            ? NSColor.labelColor.withAlphaComponent(0.05).cgColor
            : NSColor.clear.cgColor
    }

    func configure(title: String, count: Int, collapsed: Bool) {
        titleLabel.stringValue = title
        countLabel.stringValue = "\(count)"
        chevronView.image = collapsed ? Self.chevronRightImage : Self.chevronDownImage
        isHovered = false
        DispatchQueue.main.async { [weak self] in
            self?.syncHoverWithMouse()
        }
    }
}
