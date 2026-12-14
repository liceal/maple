import AppKit

/// 单个目录在历史栈中的搜索栏状态快照（用于前进/后退时恢复搜索框与关键词）。
struct InlineSearchSnapshot: Equatable {
    var isVisible: Bool
    var query: String
    var options: PaneSearchBar.Options
}

/// 单个窗格标签页的快照状态（用于在同窗格多标签间切换）。
struct PaneTabItem: Equatable {
    let id: UUID
    var url: URL
    var title: String
    var backStack: [URL]
    var forwardStack: [URL]
    var displayedLocation: URL
    var tagName: String?
    var isAllTagsMode: Bool
    var isSharedView: Bool
    var isRecentsView: Bool
    var isPinned: Bool
    var isSearchVisible: Bool
    var searchQuery: String
    var searchOptions: PaneSearchBar.Options
    var searchSnapshotsByPath: [String: InlineSearchSnapshot]

    init(
        id: UUID = UUID(),
        url: URL,
        title: String? = nil,
        backStack: [URL] = [],
        forwardStack: [URL] = [],
        displayedLocation: URL? = nil,
        tagName: String? = nil,
        isAllTagsMode: Bool = false,
        isSharedView: Bool = false,
        isRecentsView: Bool = false,
        isPinned: Bool = false,
        isSearchVisible: Bool = false,
        searchQuery: String = "",
        searchOptions: PaneSearchBar.Options = PaneSearchBar.Options(),
        searchSnapshotsByPath: [String: InlineSearchSnapshot] = [:]
    ) {
        let std = url.standardizedFileURL
        self.id = id
        self.url = std
        self.title = title ?? Self.displayTitle(for: std, tagName: tagName, isAllTagsMode: isAllTagsMode, isSharedView: isSharedView, isRecentsView: isRecentsView)
        self.backStack = backStack
        self.forwardStack = forwardStack
        self.displayedLocation = displayedLocation ?? std
        self.tagName = tagName
        self.isAllTagsMode = isAllTagsMode
        self.isSharedView = isSharedView
        self.isRecentsView = isRecentsView
        self.isPinned = isPinned
        self.isSearchVisible = isSearchVisible
        self.searchQuery = searchQuery
        self.searchOptions = searchOptions
        self.searchSnapshotsByPath = searchSnapshotsByPath
    }

    static func displayTitle(for url: URL, tagName: String?, isAllTagsMode: Bool, isSharedView: Bool, isRecentsView: Bool = false) -> String {
        if isRecentsView { return "最近使用".localized }
        if isSharedView { return "共享".localized }
        if let tagName { return tagName }
        if isAllTagsMode { return "所有标签".localized }
        if FileItem.isTrash(url: url) { return "废纸篓".localized }
        let name = FileManager.default.displayName(atPath: url.path)
        return name.isEmpty ? url.lastPathComponent : name
    }

    static func == (lhs: PaneTabItem, rhs: PaneTabItem) -> Bool {
        lhs.id == rhs.id
            && lhs.url == rhs.url
            && lhs.title == rhs.title
            && lhs.tagName == rhs.tagName
            && lhs.isAllTagsMode == rhs.isAllTagsMode
            && lhs.isSharedView == rhs.isSharedView
            && lhs.isRecentsView == rhs.isRecentsView
            && lhs.isPinned == rhs.isPinned
    }
}

/// 窗格级多标签栏（仿 QSpace Pro / 终端风格）：
/// - 单标签时自动收起（高度为 0），零视觉干扰；
/// - 拥有 ≥2 个标签时展开，支持点击切换、中键关闭、悬停显示关闭按钮、右键菜单与文件拖拽悬停自动切换。
final class PaneTabBar: NSView {

    static let barHeight: CGFloat = 27

    var onSelectTab: ((UUID) -> Void)?
    var onCloseTab: ((UUID) -> Void)?
    var onNewTab: (() -> Void)?
    var onDuplicateTab: ((UUID) -> Void)?
    var onTogglePinTab: ((UUID) -> Void)?
    var onCloseOtherTabs: ((UUID) -> Void)?
    var onCloseTabsToRight: ((UUID) -> Void)?
    var onDropFilesOnTab: (([URL], UUID, Bool) -> Void)?
    var onActivate: (() -> Void)?

    private let scrollView = NSScrollView()
    private let tabsContainer = FlippedTabStripView()
    private let addButton = NSButton()
    private let bottomHairline = Theme.hairlineView()
    private var tabViews: [PaneTabCellView] = []
    private var tabs: [PaneTabItem] = []
    private var activeID: UUID?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupUI() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.documentView = tabsContainer
        addSubview(scrollView)

        addButton.translatesAutoresizingMaskIntoConstraints = false
        addButton.bezelStyle = .inline
        addButton.isBordered = false
        addButton.imagePosition = .imageOnly
        addButton.image = Theme.symbol("plus", size: 11, weight: .semibold)
        addButton.contentTintColor = .secondaryLabelColor
        addButton.toolTip = "\("新建标签页".localized) (⌘T)"
        addButton.target = self
        addButton.action = #selector(addButtonClicked)
        addSubview(addButton)

        addSubview(bottomHairline)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: addButton.leadingAnchor, constant: -2),

            addButton.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -0.5),
            addButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            addButton.widthAnchor.constraint(equalToConstant: 22),
            addButton.heightAnchor.constraint(equalToConstant: 22),

            bottomHairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomHairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomHairline.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomHairline.heightAnchor.constraint(equalToConstant: 1)
        ])
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.65).cgColor
        }
        needsDisplay = true
    }

    override func updateLayer() {
        super.updateLayer()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.65).cgColor
        }
    }

    override func layout() {
        super.layout()
        layoutTabs()
    }

    func update(tabs: [PaneTabItem], activeID: UUID?) {
        self.tabs = tabs
        self.activeID = activeID

        // 复用已有视图数量，避免频繁重建引起闪烁
        while tabViews.count < tabs.count {
            let cell = PaneTabCellView()
            cell.onSelect = { [weak self] id in
                self?.onActivate?()
                self?.onSelectTab?(id)
            }
            cell.onClose = { [weak self] id in
                self?.onActivate?()
                self?.onCloseTab?(id)
            }
            cell.onContextMenu = { [weak self] id in
                self?.makeTabContextMenu(for: id)
            }
            cell.onDragHoverSelect = { [weak self] id in
                self?.onSelectTab?(id)
            }
            cell.onDropFiles = { [weak self] urls, id, isCopy in
                self?.onDropFilesOnTab?(urls, id, isCopy)
            }
            tabsContainer.addSubview(cell)
            tabViews.append(cell)
        }
        while tabViews.count > tabs.count {
            let removed = tabViews.removeLast()
            removed.removeFromSuperview()
        }

        for (idx, item) in tabs.enumerated() {
            let cell = tabViews[idx]
            let isActive = item.id == activeID
            let nextIsActive = (idx + 1 < tabs.count) && (tabs[idx + 1].id == activeID)
            cell.configure(
                item: item,
                isActive: isActive,
                showTrailingSeparator: !isActive && !nextIsActive && idx < tabs.count - 1
            )
        }

        layoutTabs()
        scrollActiveTabToVisible()
    }

    private func layoutTabs() {
        let availableWidth = max(0, scrollView.contentView.bounds.width)
        let height = Self.barHeight - 1
        guard !tabs.isEmpty, availableWidth > 0 else {
            tabsContainer.frame = NSRect(x: 0, y: 0, width: availableWidth, height: height)
            return
        }

        let pinnedWidth: CGFloat = 112
        let minRegularWidth: CGFloat = 96
        let maxRegularWidth: CGFloat = 220

        let pinnedCount = tabs.filter(\.isPinned).count
        let regularCount = tabs.count - pinnedCount
        let usedByPinned = CGFloat(pinnedCount) * pinnedWidth

        let regularWidth: CGFloat
        if regularCount > 0 {
            let raw = (availableWidth - usedByPinned) / CGFloat(regularCount)
            regularWidth = min(maxRegularWidth, max(minRegularWidth, floor(raw)))
        } else {
            regularWidth = minRegularWidth
        }

        var x: CGFloat = 0
        for (idx, item) in tabs.enumerated() {
            let w = item.isPinned ? pinnedWidth : regularWidth
            tabViews[idx].frame = NSRect(x: x, y: 0, width: w, height: height)
            x += w
        }

        tabsContainer.frame = NSRect(x: 0, y: 0, width: max(availableWidth, x), height: height)
    }

    private func scrollActiveTabToVisible() {
        guard let activeID,
              let idx = tabs.firstIndex(where: { $0.id == activeID }),
              idx < tabViews.count else { return }
        let frame = tabViews[idx].frame
        tabsContainer.scrollToVisible(frame)
    }

    func resolveDropTab(atWindowPoint windowPoint: NSPoint) -> PaneTabItem? {
        guard !isHidden else { return nil }
        for (idx, cell) in tabViews.enumerated() where idx < tabs.count {
            let pt = cell.convert(windowPoint, from: nil)
            if cell.bounds.contains(pt) {
                let item = tabs[idx]
                guard !item.isSharedView, item.tagName == nil, !item.isAllTagsMode else {
                    clearExternalDropHighlight()
                    return nil
                }
                for other in tabViews where other !== cell {
                    other.setExternalDropHighlighted(false)
                }
                cell.setExternalDropHighlighted(true)
                return item
            }
        }
        clearExternalDropHighlight()
        return nil
    }

    func clearExternalDropHighlight() {
        for cell in tabViews {
            cell.setExternalDropHighlighted(false)
        }
    }

    @objc private func addButtonClicked() {
        onActivate?()
        onNewTab?()
    }

    private func makeTabContextMenu(for id: UUID) -> NSMenu {
        let menu = NSMenu()
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return menu }
        let tab = tabs[idx]

        let newItem = NSMenuItem(title: "新建标签页".localized, action: #selector(ctxNewTab), keyEquivalent: "")
        newItem.target = self
        menu.addItem(newItem)

        let dupItem = NSMenuItem(title: "复制标签页".localized, action: #selector(ctxDuplicateTab(_:)), keyEquivalent: "")
        dupItem.target = self
        dupItem.representedObject = id
        menu.addItem(dupItem)

        let pinTitle = tab.isPinned ? "取消固定标签页".localized : "固定标签页".localized
        let pinItem = NSMenuItem(title: pinTitle, action: #selector(ctxTogglePin(_:)), keyEquivalent: "")
        pinItem.target = self
        pinItem.representedObject = id
        menu.addItem(pinItem)

        menu.addItem(.separator())

        let closeItem = NSMenuItem(title: "关闭标签页".localized, action: #selector(ctxCloseTab(_:)), keyEquivalent: "")
        closeItem.target = self
        closeItem.representedObject = id
        menu.addItem(closeItem)

        if tabs.count > 1 {
            let closeOthers = NSMenuItem(title: "关闭其他标签页".localized, action: #selector(ctxCloseOthers(_:)), keyEquivalent: "")
            closeOthers.target = self
            closeOthers.representedObject = id
            menu.addItem(closeOthers)
        }

        if idx < tabs.count - 1 {
            let closeRight = NSMenuItem(title: "关闭右侧标签页".localized, action: #selector(ctxCloseRight(_:)), keyEquivalent: "")
            closeRight.target = self
            closeRight.representedObject = id
            menu.addItem(closeRight)
        }

        return menu
    }

    @objc private func ctxNewTab() { onNewTab?() }
    @objc private func ctxDuplicateTab(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { onDuplicateTab?(id) }
    }
    @objc private func ctxTogglePin(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { onTogglePinTab?(id) }
    }
    @objc private func ctxCloseTab(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { onCloseTab?(id) }
    }
    @objc private func ctxCloseOthers(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { onCloseOtherTabs?(id) }
    }
    @objc private func ctxCloseRight(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { onCloseTabsToRight?(id) }
    }
}

private final class FlippedTabStripView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - 单个标签单元格

private final class PaneTabCellView: NSView {

    var onSelect: ((UUID) -> Void)?
    var onClose: ((UUID) -> Void)?
    var onContextMenu: ((UUID) -> NSMenu?)?
    var onDragHoverSelect: ((UUID) -> Void)?
    var onDropFiles: (([URL], UUID, Bool) -> Void)?

    private var item: PaneTabItem?
    private var isActive = false
    private var isHovered = false
    private var isDropHighlighted = false
    private var showTrailingSeparator = false
    private var hoverSwitchWorkItem: DispatchWorkItem?

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let pinBadge = NSImageView()
    private let closeButton = NSButton()
    private let trailingSep = NSView()
    private let activeTopAccent = NSView()
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupUI() {
        activeTopAccent.translatesAutoresizingMaskIntoConstraints = false
        activeTopAccent.wantsLayer = true
        addSubview(activeTopAccent)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        addSubview(iconView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(titleLabel)

        pinBadge.translatesAutoresizingMaskIntoConstraints = false
        pinBadge.image = Theme.symbol("pin.fill", size: 8.5, weight: .semibold)
        pinBadge.contentTintColor = .secondaryLabelColor
        pinBadge.isHidden = true
        addSubview(pinBadge)

        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.bezelStyle = .inline
        closeButton.isBordered = false
        closeButton.imagePosition = .imageOnly
        closeButton.image = Theme.symbol("xmark", size: 8.5, weight: .bold)
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.toolTip = "\("关闭标签页".localized) (⌘W)"
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.isHidden = true
        addSubview(closeButton)

        trailingSep.translatesAutoresizingMaskIntoConstraints = false
        trailingSep.wantsLayer = true
        addSubview(trailingSep)

        NSLayoutConstraint.activate([
            activeTopAccent.topAnchor.constraint(equalTo: topAnchor),
            activeTopAccent.leadingAnchor.constraint(equalTo: leadingAnchor),
            activeTopAccent.trailingAnchor.constraint(equalTo: trailingAnchor),
            activeTopAccent.heightAnchor.constraint(equalToConstant: 2),

            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 13),
            iconView.heightAnchor.constraint(equalToConstant: 13),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 5),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -3),

            pinBadge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            pinBadge.centerYAnchor.constraint(equalTo: centerYAnchor),
            pinBadge.widthAnchor.constraint(equalToConstant: 11),
            pinBadge.heightAnchor.constraint(equalToConstant: 11),

            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 16),
            closeButton.heightAnchor.constraint(equalToConstant: 16),

            trailingSep.trailingAnchor.constraint(equalTo: trailingAnchor),
            trailingSep.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            trailingSep.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
            trailingSep.widthAnchor.constraint(equalToConstant: 1)
        ])
    }

    func configure(item: PaneTabItem, isActive: Bool, showTrailingSeparator: Bool) {
        self.item = item
        self.isActive = isActive
        self.showTrailingSeparator = showTrailingSeparator

        titleLabel.stringValue = item.title
        titleLabel.font = .systemFont(ofSize: 11.5, weight: isActive ? .medium : .regular)
        titleLabel.textColor = isActive ? .labelColor : .secondaryLabelColor
        toolTip = item.isSharedView ? "共享".localized : (item.tagName ?? item.url.path)

        iconView.image = Self.icon(for: item)
        iconView.contentTintColor = Self.iconTint(for: item)

        refreshVisualState()
    }

    private static func icon(for item: PaneTabItem) -> NSImage? {
        if item.isSharedView {
            return Theme.symbol("folder.badge.person.crop", size: 11.5, weight: .regular)
        }
        if item.tagName != nil || item.isAllTagsMode {
            return Theme.symbol("circle.fill", size: 8, weight: .regular)
        }
        if FileItem.isTrash(url: item.url) {
            return Theme.symbol("trash", size: 11, weight: .regular)
        }
        let img = NSWorkspace.shared.icon(forFile: item.url.path)
        img.size = NSSize(width: 13, height: 13)
        return img
    }

    private static func iconTint(for item: PaneTabItem) -> NSColor? {
        if item.isSharedView {
            return SidebarCategory.icloud.iconTintColor
        }
        if let tagName = item.tagName {
            return Tags.color(named: tagName)
        }
        if item.isAllTagsMode {
            return .secondaryLabelColor
        }
        if FileItem.isTrash(url: item.url) {
            return .secondaryLabelColor
        }
        return nil
    }

    private func refreshVisualState() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isPinned = item?.isPinned ?? false
            pinBadge.isHidden = !isPinned
            closeButton.isHidden = isPinned || !isHovered
            trailingSep.isHidden = !showTrailingSeparator
            trailingSep.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
            activeTopAccent.layer?.backgroundColor = isActive
                ? NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor
                : NSColor.clear.cgColor
            titleLabel.textColor = isActive ? .labelColor : .secondaryLabelColor

            if isDropHighlighted {
                layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
            } else if isActive {
                layer?.backgroundColor = Theme.paneBackground.cgColor
            } else if isHovered {
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.055).cgColor
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshVisualState()
        needsDisplay = true
    }

    override func updateLayer() {
        super.updateLayer()
        refreshVisualState()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        refreshVisualState()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        refreshVisualState()
    }

    override func mouseDown(with event: NSEvent) {
        guard let id = item?.id else { return }
        onSelect?(id)
    }

    override func otherMouseDown(with event: NSEvent) {
        // 中键点击直接关闭标签页（非固定标签）
        if event.buttonNumber == 2, let item, !item.isPinned {
            onClose?(item.id)
            return
        }
        super.otherMouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let id = item?.id else { return nil }
        return onContextMenu?(id)
    }

    @objc private func closeClicked() {
        guard let id = item?.id else { return }
        onClose?(id)
    }

    // MARK: - 拖拽到标签页（悬停自动切换 / 直接放下移动或拷贝）

    func setExternalDropHighlighted(_ highlighted: Bool) {
        if highlighted {
            if !isDropHighlighted {
                isDropHighlighted = true
                refreshVisualState()
                if !isActive {
                    hoverSwitchWorkItem?.cancel()
                    let work = DispatchWorkItem { [weak self] in
                        guard let self, let id = self.item?.id else { return }
                        self.onDragHoverSelect?(id)
                    }
                    hoverSwitchWorkItem = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
                }
            }
        } else if isDropHighlighted || hoverSwitchWorkItem != nil {
            hoverSwitchWorkItem?.cancel()
            hoverSwitchWorkItem = nil
            isDropHighlighted = false
            refreshVisualState()
        }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let item, !item.isSharedView, item.tagName == nil, !item.isAllTagsMode,
              FileOperations.canAcceptDrop(from: sender) else { return [] }
        isDropHighlighted = true
        refreshVisualState()

        if !isActive {
            hoverSwitchWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, let id = self.item?.id else { return }
                self.onDragHoverSelect?(id)
            }
            hoverSwitchWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
        }
        return FileOperations.dragOperation(for: sender, destination: item.url)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let item, !item.isSharedView, item.tagName == nil, !item.isAllTagsMode,
              FileOperations.canAcceptDrop(from: sender) else { return [] }
        return FileOperations.dragOperation(for: sender, destination: item.url)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        hoverSwitchWorkItem?.cancel()
        hoverSwitchWorkItem = nil
        isDropHighlighted = false
        refreshVisualState()
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        hoverSwitchWorkItem?.cancel()
        hoverSwitchWorkItem = nil
        isDropHighlighted = false
        refreshVisualState()

        guard let item, !item.isSharedView, item.tagName == nil, !item.isAllTagsMode else { return false }
        let urls = FileOperations.readURLs(from: sender)
        guard !urls.isEmpty else { return false }
        let isCopy = FileOperations.shouldCopy(for: sender, destination: item.url)
        onDropFiles?(urls, item.id, isCopy)
        return true
    }
}
