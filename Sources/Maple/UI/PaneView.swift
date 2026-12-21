import AppKit
import Quartz
import UniformTypeIdentifiers

protocol PaneViewDelegate: AnyObject {
    func paneDidActivate(_ pane: PaneView)
    func pane(_ pane: PaneView, didNavigateTo url: URL)
    func pane(_ pane: PaneView, didChangeViewMode mode: ViewMode)
    func pane(_ pane: PaneView, didChangeGroupMode mode: GroupMode)
    func paneDidRequestQuickLook(_ pane: PaneView)
    func paneDidChangeSelection(_ pane: PaneView)
    func paneCanOpenInOtherPane(_ pane: PaneView) -> Bool
    func pane(_ pane: PaneView, openInOtherPane url: URL)
    /// 个人收藏内容发生变化（侧栏需要刷新）。
    func paneDidChangeFavorites(_ pane: PaneView)
}

/// 单个浏览窗格：顶部路径栏 + 中部列表/图标 + 底部状态栏。
final class PaneView: NSView, NSMenuDelegate {

    weak var delegate: PaneViewDelegate?

    private(set) var currentURL: URL {
        didSet {
            updateDirectoryWatcher()
        }
    }

    /// 当前操作的目标目录（列表/图标视图为 currentURL，分栏视图为当前选中/右键的列对应目录）。
    var activeDirectoryURL: URL {
        if viewMode == .columns {
            return columnView.activeColumnURL
        }
        return currentURL
    }
    private(set) var items: [FileItem] = []
    private(set) var sections: [FileSection] = []

    var sortField: SortField = .name {
        didSet { applyOrganization() }
    }
    var ascending: Bool = true {
        didSet { applyOrganization() }
    }
    var groupMode: GroupMode = .none {
        didSet {
            applyOrganization()
            if oldValue != groupMode {
                delegate?.pane(self, didChangeGroupMode: groupMode)
            }
        }
    }
    var viewMode: ViewMode = .icons {
        didSet {
            guard oldValue != viewMode else { return }
            // 标签视图展示期间切换显示方式不覆盖用户原本的全局默认显示方式
            if !isTagView, !isRestoringViewMode { AppSettings.viewMode = viewMode.rawValue }
            applyViewMode()
            delegate?.pane(self, didChangeViewMode: viewMode)
        }
    }
    /// 恢复上次状态时不再改写全局默认显示方式。
    private var isRestoringViewMode = false

    var isFocused: Bool = false {
        didSet {
            guard oldValue != isFocused else { return }
            updateFocusVisuals()
        }
    }

    func updateFocusVisuals() {
        let scheme = AppSettings.cornerScheme
        switch scheme {
        case .native:
            pathBar.isActive = isFocused && AppSettings.highlightPaneAddressBar
            headerTint.fillColor = (isFocused && AppSettings.highlightPaneAddressBar)
                ? NSColor.controlAccentColor.withAlphaComponent(0.18)
                : .clear
            headerSeparator.fillColor = isFocused
                ? NSColor.controlAccentColor.withAlphaComponent(0.85)
                : Theme.hairline
            focusRing.color = .clear
            previewButtonTrailingConstraint?.constant = -8
            wantsLayer = true
            layer?.cornerRadius = 0
            layer?.masksToBounds = false
            layer?.borderWidth = 0

        case .cards:
            pathBar.isActive = isFocused && AppSettings.highlightPaneAddressBar
            headerTint.fillColor = (isFocused && AppSettings.highlightPaneAddressBar)
                ? NSColor.controlAccentColor.withAlphaComponent(0.10)
                : .clear
            headerSeparator.fillColor = Theme.hairline
            focusRing.isCardMode = true
            focusRing.color = (isFocused && AppSettings.showPaneBorder)
                ? NSColor.controlAccentColor.withAlphaComponent(0.85)
                : .clear
            previewButtonTrailingConstraint?.constant = -10
            wantsLayer = true
            layer?.cornerRadius = 10
            layer?.masksToBounds = true
            layer?.borderWidth = 1
            layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor

        case .smart:
            pathBar.isActive = isFocused && AppSettings.highlightPaneAddressBar
            headerTint.fillColor = (isFocused && AppSettings.highlightPaneAddressBar)
                ? NSColor.controlAccentColor.withAlphaComponent(0.17)
                : .clear
            headerSeparator.fillColor = Theme.hairline
            focusRing.isCardMode = false
            focusRing.cornerRadii = (
                topLeft: 0,
                topRight: 0,
                bottomLeft: 0,
                bottomRight: isAtBottomRight ? 9.5 : 0
            )
            focusRing.color = (isFocused && AppSettings.showPaneBorder)
                ? NSColor.controlAccentColor.withAlphaComponent(0.85)
                : .clear
            previewButtonTrailingConstraint?.constant = isAtBottomRight ? -15 : -8
            wantsLayer = true
            layer?.cornerRadius = 0
            layer?.borderWidth = 0
            updateCornerMask()
        }

        iconView.isPaneActive = isFocused
        galleryView.isPaneActive = isFocused
        let hideStatus = AppSettings.hideBottomStatusBar
        statusBar.isHidden = hideStatus
        statusBarHeightConstraint?.constant = hideStatus ? 0 : Theme.statusHeight
        needsDisplay = true
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        updateCornerMask()
    }

    private func updateCornerMask() {
        guard AppSettings.cornerScheme == .smart, isAtBottomRight else {
            if layer?.mask != nil {
                layer?.mask = nil
            }
            return
        }
        wantsLayer = true
        let r: CGFloat = 10.5
        let rect = bounds
        guard rect.width > 0, rect.height > 0 else { return }

        let maskLayer = CAShapeLayer()
        maskLayer.frame = rect
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
                    tangent2End: CGPoint(x: rect.maxX - r, y: rect.maxY),
                    radius: r)
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()

        maskLayer.path = path
        layer?.mask = maskLayer
    }

    /// 后退 / 前进的历史：**以地址栏显示的地址为唯一依据**。
    /// 这样分栏模式下点开文件夹（地址栏随之变化）也会被记录，
    /// 点左箭头就能回到上一次的位置。
    private var backStack: [URL] = []
    private var forwardStack: [URL] = []
    /// 地址栏当前显示的地址（历史记录的比较基准）。
    private var displayedLocation: URL = URL(fileURLWithPath: NSHomeDirectory())
    /// 后退 / 前进过程中不写入历史（避免来回跳动时把历史搅乱）。
    private var suppressHistory = false

    /// 标签视图：显示所有带该标签的项目（来自 Spotlight 的平铺列表）。
    private let tagSearch = TagSearch()
    private(set) var tagName: String?
    private(set) var isAllTagsMode: Bool = false
    private var viewModeBeforeTag: ViewMode?
    var isTagView: Bool { tagName != nil || isAllTagsMode }
    /// iCloud「共享」虚拟视图：实时列出所有 iCloud 协作共享项目。
    private let sharedSearch = SharedFilesSearch()
    private var sharedRequestGeneration: Int = 0
    private(set) var isSharedView: Bool = false
    private let recentsSearch = RecentFilesSearch()
    private var recentsRequestGeneration: Int = 0
    private(set) var isRecentsView: Bool = false
    /// 是否处于被清空未选中状态（例如所选标签被删除）
    private(set) var isCleared: Bool = false
    /// 是否处于非真实目录的虚拟视图（标签 / 所有标签 / 共享 / 最近使用 / 已清空）
    var isVirtualView: Bool { isTagView || isSharedView || isRecentsView || isCleared }
    private var tagPopover: NSPopover?
    var onRequestDeleteTag: ((String) -> Void)?

    // MARK: - 文件操作撤销与重做栈
    struct FileActionRecord {
        enum ActionType {
            case moveToTrash(mapping: [(original: URL, trash: URL)])
            case rename(from: URL, to: URL)
            case move(pairs: [(from: URL, to: URL)])
            case copy(pairs: [(source: URL, created: URL)])
            case createFolder(url: URL)
            case createFile(url: URL)
        }
        let type: ActionType
    }
    private var undoStack: [FileActionRecord] = []
    private var redoStack: [FileActionRecord] = []

    // MARK: - 右键上下文目标与剪切标志
    private var contextTargetItems: [FileItem] = []
    private static let cutPasteboardType = NSPasteboard.PasteboardType("com.maple.cut-flag")
    private var effectiveContextItems: [FileItem] {
        if !contextTargetItems.isEmpty {
            return contextTargetItems
        }
        return currentSelection()
    }

    // MARK: - 视图与拓扑角位状态
    var isAtBottomRight: Bool = false
    var isAtBottomLeft: Bool = false
    var isAtTopRight: Bool = false
    var isAtTopLeft: Bool = false
    private var previewButtonTrailingConstraint: NSLayoutConstraint?
    private var statusBarHeightConstraint: NSLayoutConstraint?
    private let headerSeparator = Theme.backgroundView(Theme.hairline)

    private let tabBar = PaneTabBar()
    private var tabBarHeightConstraint: NSLayoutConstraint?
    private var tabs: [PaneTabItem] = []
    private var activeTabIndex: Int = 0
    private var closedTabHistory: [PaneTabItem] = []
    var tabCount: Int { tabs.count }

    private let header = Theme.backgroundView(Theme.paneBackground)
    private let headerTint = Theme.backgroundView(.clear)
    private let focusRing = FocusRingOverlay()
    private let content = NSView()
    private let statusBar = Theme.backgroundView(Theme.paneBackground)
    private let pathBar = PathBar()
    private let paneMenuButton = NSButton()
    private let backButton = NSButton()
    private let forwardButton = NSButton()
    private let statusLeft = NSTextField(labelWithString: "")
    private let statusRight = NSTextField(labelWithString: "")
    private let sizeSlider = DisplaySizeSliderControl()
    private let previewButton: SquareToolbarButton = {
        let btn = SquareToolbarButton(size: 20)
        btn.showsBackgroundWhenOn = false
        return btn
    }()
    private let emptyLabel = NSTextField(labelWithString: "文件夹为空".localized)
    private lazy var trashPermissionActionsStack: NSStackView = {
        let openSettingsBtn = NSButton(title: "打开系统设置".localized, target: self, action: #selector(openTrashPrivacySettings))
        openSettingsBtn.bezelStyle = .rounded
        openSettingsBtn.translatesAutoresizingMaskIntoConstraints = false

        let reloadBtn = NSButton(title: "重新加载".localized, target: self, action: #selector(reloadTrashAction))
        reloadBtn.bezelStyle = .rounded
        reloadBtn.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [openSettingsBtn, reloadBtn])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal
        stack.alignment = .firstBaseline
        stack.spacing = 10
        stack.isHidden = true
        return stack
    }()
    private let listView = FileListView()
    private let iconView = FileIconView()
    private let galleryView = FileGalleryView()
    private let columnView = ColumnBrowserView()

    // MARK: - 文件监视器与重命名态
    private var directoryWatcher: DirectoryWatcher?
    private let notifications = NotificationBag()
    private let directoryRefreshQueue = DispatchQueue(label: "com.maple.pane.refresh", qos: .utility)
    private var directoryRefreshGeneration: Int = 0
    var isInlineEditing: Bool {
        InlineRenameField.activeField != nil || pathBar.isInlineEditingPath || searchBar.isEditingSearchField
    }

    // MARK: - 窗格内联搜索栏（⌘F，仿 QSpace Pro）
    private let searchBar = PaneSearchBar()
    private var searchBarHeightConstraint: NSLayoutConstraint?
    private var isInlineSearchVisible = false
    private var inlineSearchWorkItem: DispatchWorkItem?
    private var inlineSearchRecursiveResults: [FileItem]?
    private var searchSnapshotsByPath: [String: InlineSearchSnapshot] = [:]

    // MARK: - 预览窗格与「所有标签…」左列
    private let allTagsColumn = AllTagsBrowserColumnView()
    private let listAndIconContainer = NSView()
    private let previewPane = FilePreviewPane()
    private let previewSplitter = SplitterView()
    private var previewWidthConstraint: NSLayoutConstraint?
    private var previewWidthAtDragStart: CGFloat = 260
    private var listAndIconLeadingToContent: NSLayoutConstraint?
    private var listAndIconLeadingToAllTagsColumn: NSLayoutConstraint?
    private var columnLeadingToContent: NSLayoutConstraint?
    private var columnLeadingToAllTagsColumn: NSLayoutConstraint?
    private var listAndIconTrailingToContent: NSLayoutConstraint?
    private var listAndIconTrailingToSplitter: NSLayoutConstraint?

    // MARK: - 生命周期

    init(startURL: URL) {
        self.currentURL = startURL
        self.displayedLocation = startURL.standardizedFileURL
        self.tabs = [PaneTabItem(url: startURL)]
        super.init(frame: .zero)
        wantsLayer = true
        // [排查验证] 仅由具体内容子视图注册拖拽目标，避免父子三层重复 registerForDraggedTypes 干扰 CoreDrag 状态机
        buildTabBar()
        buildHeader()
        buildContent()
        buildStatusBar()
        buildFocusRing()
        wireCallbacks()
        loadSettings()
        applyDisplayMetrics()
        // 首屏必须显式应用一次：若恢复的模式与默认值相同，didSet 不会触发，
        // 三个视图会全部叠在一起（最后加入的分栏视图盖住列表）。
        applyViewMode()
        reload()
        syncActiveTabState()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func loadSettings() {
        sortField = SortField(rawValue: AppSettings.sortField) ?? .name
        ascending = AppSettings.sortAscending
        restoreGroupModeForCurrentScope()
        viewMode = ViewMode(rawValue: AppSettings.viewMode) ?? .icons
    }

    // MARK: - 构建界面

    private func buildTabBar() {
        tabBar.translatesAutoresizingMaskIntoConstraints = false
        tabBar.isHidden = true
        addSubview(tabBar)

        tabBar.onActivate = { [weak self] in self?.activate() }
        tabBar.onSelectTab = { [weak self] id in self?.selectTab(id: id) }
        tabBar.onCloseTab = { [weak self] id in self?.closeTab(id: id) }
        tabBar.onNewTab = { [weak self] in self?.openNewTab() }
        tabBar.onDuplicateTab = { [weak self] id in self?.duplicateTab(id: id) }
        tabBar.onTogglePinTab = { [weak self] id in self?.togglePinTab(id: id) }
        tabBar.onCloseOtherTabs = { [weak self] id in self?.closeOtherTabs(keeping: id) }
        tabBar.onCloseTabsToRight = { [weak self] id in self?.closeTabsToRight(of: id) }
        tabBar.onDropFilesOnTab = { [weak self] urls, id, isCopy in
            guard let self, let tab = self.tabs.first(where: { $0.id == id }) else { return }
            self.handleDroppedFiles(urls, destinationDirectory: tab.url, isCopy: isCopy)
        }

        let h = tabBar.heightAnchor.constraint(equalToConstant: 0)
        h.isActive = true
        tabBarHeightConstraint = h
    }

    private func buildHeader() {
        addSubview(header)

        // 焦点窗格在标题条上叠一层强调色（QSpace 用整块高亮表示当前焦点）
        headerTint.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(headerTint)

        configure(backButton, symbol: "chevron.left", tooltip: "后退".localized, action: #selector(goBack))
        configure(forwardButton, symbol: "chevron.right", tooltip: "前进".localized, action: #selector(goForward))

        paneMenuButton.translatesAutoresizingMaskIntoConstraints = false
        paneMenuButton.bezelStyle = .inline
        paneMenuButton.isBordered = false
        paneMenuButton.imagePosition = .imageOnly
        paneMenuButton.image = Self.verticalEllipsisImage()
        paneMenuButton.toolTip = "窗格操作".localized
        paneMenuButton.target = self
        paneMenuButton.action = #selector(showPaneMenu(_:))
        paneMenuButton.widthAnchor.constraint(equalToConstant: 18).isActive = true
        paneMenuButton.heightAnchor.constraint(equalToConstant: 20).isActive = true

        pathBar.setURL(currentURL)
        pathBar.onActivate = { [weak self] in self?.activate() }
        pathBar.onNavigate = { [weak self] url, isDouble in
            guard let self else { return }
            // 分栏模式下双击面包屑：把该目录设为最左列并续上原来的展开链；
            // 其余情况（含分栏单击＝退回、其它模式单击＝切换）走原逻辑。
            if isDouble, self.viewMode == .columns {
                self.revealLocationAsRoot(url)
            } else {
                self.revealLocation(url)
            }
        }
        pathBar.onOpenItem = { url in NSWorkspace.shared.open(url) }
        pathBar.onEditingFinished = { [weak self] in self?.restoreFocusAfterPathEditing() }
        pathBar.onToggleFavorite = { [weak self] url in
            guard let self else { return }
            _ = AppSettings.toggleFavorite(url)
            self.pathBar.refreshFavoriteState()
            self.delegate?.paneDidChangeFavorites(self)
        }

        // 顺序：后退 / 前进 / 地址栏 / 省略号（更多功能放在地址栏右侧）
        let stack = NSStackView(views: [backButton, forwardButton, pathBar, paneMenuButton])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 3
        stack.setCustomSpacing(8, after: forwardButton)
        stack.setCustomSpacing(6, after: pathBar)
        header.addSubview(stack)

        header.addSubview(headerSeparator)

        NSLayoutConstraint.activate([
            headerTint.topAnchor.constraint(equalTo: header.topAnchor),
            headerTint.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            headerTint.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            headerTint.trailingAnchor.constraint(equalTo: header.trailingAnchor),

            stack.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -6),
            stack.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            stack.heightAnchor.constraint(equalToConstant: 24),

            headerSeparator.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            headerSeparator.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            headerSeparator.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            headerSeparator.heightAnchor.constraint(equalToConstant: 1)
        ])

        header.heightAnchor.constraint(equalToConstant: Theme.headerHeight).isActive = true
    }

    private func configure(_ button: NSButton, symbol: String, tooltip: String, action: Selector) {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.bezelStyle = .inline
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.image = Theme.symbol(symbol, size: 11, weight: .semibold)
        button.toolTip = tooltip.localized
        button.target = self
        button.action = action
        button.widthAnchor.constraint(equalToConstant: 20).isActive = true
        button.heightAnchor.constraint(equalToConstant: 20).isActive = true
    }

    /// QSpace 地址栏左侧的竖向省略号（模板图，自动适配明暗外观）。
    private static func verticalEllipsisImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in
            NSColor.black.setFill()
            for centerY in [4.0, 8.0, 12.0] {
                NSBezierPath(ovalIn: NSRect(x: 6.9, y: centerY - 1.1, width: 2.2, height: 2.2)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private func buildContent() {
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)

        // 1. 列表与图标的容器
        listAndIconContainer.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(listAndIconContainer)

        listView.translatesAutoresizingMaskIntoConstraints = false
        iconView.translatesAutoresizingMaskIntoConstraints = false
        galleryView.translatesAutoresizingMaskIntoConstraints = false
        listAndIconContainer.addSubview(listView)
        listAndIconContainer.addSubview(iconView)
        listAndIconContainer.addSubview(galleryView)

        for view in [listView, iconView, galleryView] {
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: listAndIconContainer.topAnchor),
                view.bottomAnchor.constraint(equalTo: listAndIconContainer.bottomAnchor),
                view.leadingAnchor.constraint(equalTo: listAndIconContainer.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: listAndIconContainer.trailingAnchor)
            ])
        }

        // 2. 分栏视图（独占整块窗格，自带内部多列与预览列）
        columnView.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(columnView)

        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.font = .systemFont(ofSize: 12.5)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true
        content.addSubview(emptyLabel)
        content.addSubview(trashPermissionActionsStack)

        let colLeadingToContent = columnView.leadingAnchor.constraint(equalTo: content.leadingAnchor)
        let colLeadingToAllTags = columnView.leadingAnchor.constraint(equalTo: allTagsColumn.trailingAnchor)
        columnLeadingToContent = colLeadingToContent
        columnLeadingToAllTagsColumn = colLeadingToAllTags

        NSLayoutConstraint.activate([
            columnView.topAnchor.constraint(equalTo: content.topAnchor),
            columnView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            colLeadingToContent,
            columnView.trailingAnchor.constraint(equalTo: content.trailingAnchor),

            emptyLabel.centerXAnchor.constraint(equalTo: listAndIconContainer.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: listAndIconContainer.centerYAnchor, constant: -10),
            trashPermissionActionsStack.centerXAnchor.constraint(equalTo: emptyLabel.centerXAnchor),
            trashPermissionActionsStack.topAnchor.constraint(equalTo: emptyLabel.bottomAnchor, constant: 12)
        ])

        // 3. 列表/图标模式下的右侧预览窗格与可拖动分割线
        previewSplitter.axis = .vertical
        previewSplitter.translatesAutoresizingMaskIntoConstraints = false
        previewSplitter.onDragBegan = { [weak self] in
            guard let self, let constraint = self.previewWidthConstraint else { return }
            self.previewWidthAtDragStart = constraint.constant
        }
        previewSplitter.onDrag = { [weak self] delta in
            guard let self, let constraint = self.previewWidthConstraint else { return }
            let newWidth = min(max(self.previewWidthAtDragStart - delta, 180), 600)
            constraint.constant = newWidth
        }
        previewSplitter.onDragEnd = { [weak self] in
            guard let constraint = self?.previewWidthConstraint else { return }
            AppSettings.previewPaneWidth = constraint.constant
        }
        content.addSubview(previewSplitter)

        previewPane.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(previewPane)

        allTagsColumn.translatesAutoresizingMaskIntoConstraints = false
        allTagsColumn.isHidden = true
        content.addSubview(allTagsColumn)

        let widthConstraint = previewPane.widthAnchor.constraint(equalToConstant: AppSettings.previewPaneWidth)
        previewWidthConstraint = widthConstraint

        let leadingToContent = listAndIconContainer.leadingAnchor.constraint(equalTo: content.leadingAnchor)
        let leadingToAllTags = listAndIconContainer.leadingAnchor.constraint(equalTo: allTagsColumn.trailingAnchor)
        listAndIconLeadingToContent = leadingToContent
        listAndIconLeadingToAllTagsColumn = leadingToAllTags

        let toContent = listAndIconContainer.trailingAnchor.constraint(equalTo: content.trailingAnchor)
        let toSplitter = listAndIconContainer.trailingAnchor.constraint(equalTo: previewSplitter.leadingAnchor)
        listAndIconTrailingToContent = toContent
        listAndIconTrailingToSplitter = toSplitter

        NSLayoutConstraint.activate([
            allTagsColumn.topAnchor.constraint(equalTo: content.topAnchor),
            allTagsColumn.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            allTagsColumn.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            allTagsColumn.widthAnchor.constraint(equalToConstant: 145),

            listAndIconContainer.topAnchor.constraint(equalTo: content.topAnchor),
            listAndIconContainer.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            leadingToContent,
            toContent,

            previewSplitter.topAnchor.constraint(equalTo: content.topAnchor),
            previewSplitter.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            previewSplitter.trailingAnchor.constraint(equalTo: previewPane.leadingAnchor),
            previewSplitter.widthAnchor.constraint(equalToConstant: 6),

            previewPane.topAnchor.constraint(equalTo: content.topAnchor),
            previewPane.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            previewPane.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            widthConstraint
        ])

        addSubview(searchBar)
        searchBar.translatesAutoresizingMaskIntoConstraints = false
        searchBar.isHidden = true
        searchBar.alphaValue = 0
        searchBar.onQueryChanged = { [weak self] query, options in
            self?.handleInlineSearchChanged(query: query, options: options)
        }
        searchBar.onCloseRequested = { [weak self] in
            self?.hideInlineSearch(animated: true)
        }
        searchBar.onFocusResultsRequested = { [weak self] in
            self?.focus()
        }
        let searchHeight = searchBar.heightAnchor.constraint(equalToConstant: 0)
        searchBarHeightConstraint = searchHeight

        addSubview(statusBar)
        statusBar.translatesAutoresizingMaskIntoConstraints = false

        statusLeft.translatesAutoresizingMaskIntoConstraints = false
        statusLeft.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        statusLeft.textColor = .secondaryLabelColor
        statusBar.addSubview(statusLeft)

        statusRight.translatesAutoresizingMaskIntoConstraints = false
        statusRight.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        statusRight.textColor = .tertiaryLabelColor
        statusRight.alignment = .right
        statusBar.addSubview(statusRight)

        sizeSlider.translatesAutoresizingMaskIntoConstraints = false
        sizeSlider.onSizeChanged = { [weak self] mode, value in
            guard let self else { return }
            switch mode {
            case .icons:
                AppSettings.gridIconSize = CGFloat(value)
                self.iconView.applyIconSize(CGFloat(value))
            case .list:
                AppSettings.listIconSize = CGFloat(value)
                AppSettings.listRowHeight = max(20, CGFloat(value) + 6)
                self.listView.applyListSize(iconSize: CGFloat(value))
            case .columns:
                AppSettings.browserColumnWidth = CGFloat(value)
                self.columnView.applyColumnWidth(CGFloat(value))
            case .gallery:
                AppSettings.galleryIconSize = CGFloat(value)
                self.galleryView.applyThumbnailSize(CGFloat(value))
            }
        }
        statusBar.addSubview(sizeSlider)

        // 4. 预览模式切换按钮（右下角，内置图标）
        previewButton.translatesAutoresizingMaskIntoConstraints = false
        previewButton.image = Theme.previewPaneIcon
        previewButton.toolTip = "\("显示/隐藏右侧预览窗格".localized) (⇧⌘P)"
        previewButton.target = self
        previewButton.action = #selector(previewButtonClicked)
        statusBar.addSubview(previewButton)

        let topLine = Theme.hairlineView()
        statusBar.addSubview(topLine)

        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: trailingAnchor),

            header.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),

            searchBar.topAnchor.constraint(equalTo: header.bottomAnchor),
            searchBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            searchBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            searchHeight,

            content.topAnchor.constraint(equalTo: searchBar.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.bottomAnchor.constraint(equalTo: statusBar.topAnchor),

            statusBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: bottomAnchor),

            topLine.topAnchor.constraint(equalTo: statusBar.topAnchor),
            topLine.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: statusBar.trailingAnchor),
            topLine.heightAnchor.constraint(equalToConstant: 1),

            statusLeft.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor, constant: 8),
            statusLeft.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor, constant: 0.5),

            previewButton.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),

            sizeSlider.trailingAnchor.constraint(equalTo: previewButton.leadingAnchor, constant: -6),
            sizeSlider.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),

            statusRight.trailingAnchor.constraint(equalTo: sizeSlider.leadingAnchor, constant: -12),
            statusRight.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor, constant: 0.5),
            statusRight.leadingAnchor.constraint(greaterThanOrEqualTo: statusLeft.trailingAnchor, constant: 8)
        ])
        let pbt = previewButton.trailingAnchor.constraint(equalTo: statusBar.trailingAnchor, constant: -8)
        pbt.isActive = true
        self.previewButtonTrailingConstraint = pbt
    }

    private func buildStatusBar() {
        let h = statusBar.heightAnchor.constraint(equalToConstant: AppSettings.hideBottomStatusBar ? 0 : Theme.statusHeight)
        h.isActive = true
        self.statusBarHeightConstraint = h
        statusBar.isHidden = AppSettings.hideBottomStatusBar
    }

    /// 焦点描边罩在整块之上（点击穿透），保证 2pt 边框不被内容视图盖住。
    private func buildFocusRing() {
        focusRing.translatesAutoresizingMaskIntoConstraints = false
        addSubview(focusRing)
        NSLayoutConstraint.activate([
            focusRing.topAnchor.constraint(equalTo: topAnchor),
            focusRing.bottomAnchor.constraint(equalTo: bottomAnchor),
            focusRing.leadingAnchor.constraint(equalTo: leadingAnchor),
            focusRing.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
    }

    private func wireCallbacks() {
        listView.onOpen = { [weak self] item in self?.open(item) }
        listView.onLocateItem = { [weak self] item in self?.locateContainingFolder(of: item) }
        listView.onSelectionChange = { [weak self] _ in self?.selectionChanged() }
        listView.onActivate = { [weak self] in self?.activate() }
        listView.keyHandler = { [weak self] event in self?.handleKey(event) ?? false }
        listView.menuProvider = { [weak self] item in self?.makeContextMenu(clickedItem: item) }
        listView.onSortChange = { [weak self] field in self?.toggleSort(field) }
        listView.canSwipeBack = { [weak self] in self?.canSwipeBackInIconView ?? false }
        listView.canSwipeForward = { [weak self] in self?.canGoForward ?? false }
        listView.onSwipeBack = { [weak self] in self?.swipeBackInIconView() }
        listView.onSwipeForward = { [weak self] in self?.goForward() }
        listView.onFileRenamed = { [weak self] oldURL, newURL in self?.handleFileRenamed(from: oldURL, to: newURL) }

        iconView.onOpen = { [weak self] item in self?.open(item) }
        iconView.onSelectionChange = { [weak self] _ in self?.selectionChanged() }
        iconView.onActivate = { [weak self] in self?.activate() }
        iconView.keyHandler = { [weak self] event in self?.handleKey(event) ?? false }
        iconView.menuProvider = { [weak self] item in self?.makeContextMenu(clickedItem: item) }
        iconView.canSwipeBack = { [weak self] in self?.canSwipeBackInIconView ?? false }
        iconView.canSwipeForward = { [weak self] in self?.canGoForward ?? false }
        iconView.onSwipeBack = { [weak self] in self?.swipeBackInIconView() }
        iconView.onSwipeForward = { [weak self] in self?.goForward() }
        iconView.onFileRenamed = { [weak self] oldURL, newURL in self?.handleFileRenamed(from: oldURL, to: newURL) }

        galleryView.onOpen = { [weak self] item in self?.open(item) }
        galleryView.onSelectionChange = { [weak self] _ in self?.selectionChanged() }
        galleryView.onActivate = { [weak self] in self?.activate() }
        galleryView.keyHandler = { [weak self] event in self?.handleKey(event) ?? false }
        galleryView.menuProvider = { [weak self] item in self?.makeContextMenu(clickedItem: item) }
        galleryView.onFileRenamed = { [weak self] oldURL, newURL in self?.handleFileRenamed(from: oldURL, to: newURL) }

        columnView.onOpen = { [weak self] item in self?.open(item) }
        columnView.onSelectionChange = { [weak self] _ in self?.selectionChanged() }
        columnView.onActivate = { [weak self] in self?.activate() }
        columnView.onLocationChange = { [weak self] _, _ in
            guard let self, self.viewMode == .columns, !self.isTagView else { return }
            self.refreshPathBar()
            self.updateNavigationButtons()
            // 分栏里换列也算「位置变了」，顶部标题要跟着更新
            self.delegate?.pane(self, didNavigateTo: self.currentURL)
        }
        columnView.keyHandler = { [weak self] event in self?.handleKey(event) ?? false }
        columnView.menuProvider = { [weak self] item in self?.makeContextMenu(clickedItem: item) }
        columnView.onFileRenamed = { [weak self] oldURL, newURL in self?.handleFileRenamed(from: oldURL, to: newURL) }

        listView.onDropFiles = { [weak self] urls, dest, isCopy in
            self?.handleDroppedFiles(urls, destinationDirectory: dest, isCopy: isCopy)
        }
        iconView.onDropFiles = { [weak self] urls, dest, isCopy in
            self?.handleDroppedFiles(urls, destinationDirectory: dest, isCopy: isCopy)
        }
        galleryView.onDropFiles = { [weak self] urls, dest, isCopy in
            self?.handleDroppedFiles(urls, destinationDirectory: dest, isCopy: isCopy)
        }
        columnView.onDropFiles = { [weak self] urls, dest, isCopy in
            self?.handleDroppedFiles(urls, destinationDirectory: dest, isCopy: isCopy)
        }

        allTagsColumn.onActivate = { [weak self] in
            self?.activate()
        }
        allTagsColumn.onSelectTag = { [weak self] name in
            self?.selectTagInAllTagsBrowser(name)
        }
        allTagsColumn.onRequestDeleteTag = { [weak self] name in
            self?.onRequestDeleteTag?(name)
        }
        allTagsColumn.onTagRenamed = { [weak self] oldName, newName in
            guard let self else { return }
            if self.tagName == oldName {
                self.selectTagInAllTagsBrowser(newName)
            }
        }

        notifications.observe(name: .tagsDidChange) { [weak self] _ in
            guard let self else { return }
            if self.isAllTagsMode {
                self.allTagsColumn.reload(selecting: self.tagName, forceSpotlightRefresh: true)
                if let currentSel = self.allTagsColumn.selectedTagName, currentSel != self.tagName {
                    self.selectTagInAllTagsBrowser(currentSel)
                    return
                }
            }
            if let activeTag = self.tagName {
                self.refreshPathBar()
                self.runTagSearch(activeTag)
            }
        }

        notifications.observe(name: .filesDidChangeOnDisk) { [weak self] _ in
            self?.reload()
        }

        notifications.observe(name: .showHiddenFilesDidChange) { [weak self] _ in
            self?.reload()
        }

        notifications.observe(name: .paneAppearanceDidChange) { [weak self] _ in
            self?.updateFocusVisuals()
        }

        notifications.observe(name: .bottomStatusBarDidChange) { [weak self] _ in
            self?.updateFocusVisuals()
        }

        notifications.observe(name: NSApplication.didBecomeActiveNotification) { [weak self] _ in
            guard let self, !self.isInlineEditing, NSEvent.pressedMouseButtons == 0 else { return }
            self.reloadIfDirectoryChanged()
        }
    }

    // MARK: - 焦点

    func activate() {
        delegate?.paneDidActivate(self)
    }

    override func mouseDown(with event: NSEvent) {
        activate()
        super.mouseDown(with: event)
    }

    /// 窗口未激活时的第一次点击也照常交给本视图处理（选中、切焦点一步到位）。
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Theme.paneBackground.setFill()
        bounds.fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        header.needsDisplay = true
        statusBar.needsDisplay = true
        pathBar.needsDisplay = true
        needsDisplay = true
    }

    // MARK: - 数据加载

    func navigate(to url: URL, recordHistory: Bool = true) {
        let wasVirtual = isVirtualView
        leaveTagMode()
        let target = url.standardizedFileURL
        guard wasVirtual || target.path != currentURL.standardizedFileURL.path || items.isEmpty else { return }
        // 历史由 refreshPathBar → applyPathBarLocation 统一记录，这里只负责切换目录
        let departing = currentURL.standardizedFileURL
        saveInlineSearchSnapshot(for: departing)
        if !recordHistory { suppressHistory = true }
        // 进入新目录时收起搜索栏（旧目录的搜索状态已保存，后退回来会自动恢复）
        if isInlineSearchVisible {
            hideInlineSearch(animated: false, clearSnapshotForCurrentURL: false)
        }
        currentURL = target
        restoreGroupModeForCurrentScope()
        reload()
        delegate?.pane(_:self, didNavigateTo: target)
        if !recordHistory { suppressHistory = false }
    }

    func reload() {
        directoryRefreshGeneration &+= 1
        if isSharedView || isRecentsView {
            return
        }
        if isCleared {
            items = []
            trashPermissionActionsStack.isHidden = true
            applyOrganization()
            updateDirectoryWatcher()
            return
        }
        if let tagName {
            emptyLabel.isHidden = false
            trashPermissionActionsStack.isHidden = true
            runTagSearch(tagName)
            updateDirectoryWatcher()
            return
        }
        let loaded = FileItem.contents(of: currentURL, showHidden: AppSettings.showHidden)
        applyLoadedItems(loaded)
    }

    private func updateDirectoryWatcher() {
        guard !isVirtualView, currentURL.isFileURL else {
            directoryWatcher?.stop()
            directoryWatcher = nil
            return
        }

        if let watcher = directoryWatcher, watcher.isWatching(url: currentURL) {
            return
        }

        directoryWatcher?.stop()
        directoryWatcher = DirectoryWatcher(url: currentURL) { [weak self] in
            guard let self else { return }
            guard !self.isInlineEditing, NSEvent.pressedMouseButtons == 0 else { return }
            self.reloadIfDirectoryChanged()
        }
    }

    /// 供后台目录监听与窗口切回前台调用：在后台串行队列扫描当前目录并与现有快照比对，
    /// 避免大目录同步 `getxattr` 阻塞主线程，同时仅在内容实际变化时才刷新 UI，不冲掉列表选中焦点。
    private func reloadIfDirectoryChanged() {
        guard !isVirtualView else { return }
        let targetURL = currentURL
        let targetPath = targetURL.standardizedFileURL.path
        let showHidden = AppSettings.showHidden
        let oldSnapshot = items
        directoryRefreshGeneration &+= 1
        let expectedGen = directoryRefreshGeneration

        directoryRefreshQueue.async { [weak self] in
            let fresh = FileItem.contents(of: targetURL, showHidden: showHidden)
            if Self.itemsHaveSameSnapshot(oldSnapshot, fresh) {
                return
            }
            DispatchQueue.main.async {
                guard let self,
                      !self.isVirtualView,
                      !self.isInlineEditing,
                      NSEvent.pressedMouseButtons == 0,
                      self.directoryRefreshGeneration == expectedGen,
                      self.currentURL.standardizedFileURL.path == targetPath else { return }
                self.applyLoadedItems(fresh)
            }
        }
    }

    private func applyLoadedItems(_ loadedItems: [FileItem]) {
        items = loadedItems
        applyOrganization()
        updateDirectoryWatcher()
        pathBar.invalidateFolderCache()
        refreshPathBar()
        if items.isEmpty {
            var showTrashActions = false
            if FileItem.isTrash(url: currentURL) {
                if !FileItem.checkTrashPermission() {
                    emptyLabel.stringValue = "未能读取废纸篓内容\n请在「系统设置」>「隐私与安全性」授予 Maple 权限".localized
                    showTrashActions = true
                    promptTrashPermissionIfNeeded()
                } else {
                    emptyLabel.stringValue = "废纸篓为空".localized
                }
            } else {
                emptyLabel.stringValue = "文件夹为空".localized
            }
            emptyLabel.isHidden = false
            trashPermissionActionsStack.isHidden = !showTrashActions
        } else {
            emptyLabel.isHidden = true
            trashPermissionActionsStack.isHidden = true
        }
        updateNavigationButtons()
        updateStatus()
        updatePreviewContent()
    }

    private static func itemsHaveSameSnapshot(_ lhs: [FileItem], _ rhs: [FileItem]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var map: [String: (Int64, Int64, Bool, [String])] = Dictionary(minimumCapacity: lhs.count)
        for item in lhs {
            map[item.url.standardizedFileURL.path] = (
                item.size,
                Int64(item.modified.timeIntervalSince1970),
                item.isDirectory,
                item.tags
            )
        }
        for item in rhs {
            let key = item.url.standardizedFileURL.path
            guard let prev = map[key],
                  prev.0 == item.size,
                  prev.1 == Int64(item.modified.timeIntervalSince1970),
                  prev.2 == item.isDirectory,
                  prev.3 == item.tags else {
                return false
            }
        }
        return true
    }

    private static var hasPromptedTrashAlert = false

    @objc private func openTrashPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func reloadTrashAction() {
        reload()
    }

    private func promptTrashPermissionIfNeeded() {
        guard !Self.hasPromptedTrashAlert else { return }
        Self.hasPromptedTrashAlert = true

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, FileItem.isTrash(url: self.currentURL), self.items.isEmpty else { return }
            let alert = NSAlert()
            alert.messageText = "需要废纸篓访问权限".localized
            alert.informativeText = "由于 macOS 隐私安全保护机制，浏览“废纸篓”需要授予 Maple「完全磁盘访问权限」或允许控制「访达」。\n\n点击「打开系统设置」前往开启权限后即可正常浏览。".localized
            alert.alertStyle = .informational
            alert.addButton(withTitle: "打开系统设置".localized)
            alert.addButton(withTitle: "好".localized)

            if alert.runModal() == .alertFirstButtonReturn {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }

    /// 顶栏面包屑跟随当前视图的「显示位置」：分栏模式下是选中的文件夹/文件，
    /// 列表与图标模式下就是窗格所在目录。
    private func refreshPathBar() {
        defer { syncActiveTabState() }
        if isRecentsView {
            pathBar.setBadge(title: "最近使用".localized, color: SidebarCategory.favorites.iconTintColor)
            return
        }
        if isSharedView {
            pathBar.setBadge(title: "共享".localized, color: SidebarCategory.icloud.iconTintColor)
            return
        }
        if let tagName {
            pathBar.setBadge(title: tagName, color: Tags.color(named: tagName))
            return
        }
        if isCleared || isAllTagsMode {
            pathBar.clearBadge()
            pathBar.setBlank()
            return
        }
        guard viewMode == .columns else {
            applyPathBarLocation(currentURL, trailing: nil)
            return
        }
        if let item = columnView.displayItem {
            applyPathBarLocation(columnView.displayURL,
                                 trailing: PathBar.Trailing(name: item.name, url: item.url))
        } else {
            applyPathBarLocation(columnView.displayURL, trailing: nil)
        }
    }

    /// 设置地址栏显示的地址，并据此维护后退 / 前进历史。
    ///
    /// 历史只认「地址栏显示的地址变了」这一件事，所以无论是列表模式换目录、
    /// 分栏模式点开下一列、还是点地址栏上的某一级，都会留下一条可回退的记录。
    private func applyPathBarLocation(_ url: URL, trailing item: PathBar.Trailing?) {
        let target = url.standardizedFileURL
        if !suppressHistory, target.path != displayedLocation.path {
            backStack.append(displayedLocation)
            forwardStack.removeAll()
        }
        displayedLocation = target
        pathBar.setURL(url, trailing: item)
    }

    // MARK: - 标签视图

    private func syncAllTagsColumnVisibility() {
        let showColumn = isAllTagsMode
        allTagsColumn.isHidden = !showColumn
        if showColumn {
            listAndIconLeadingToContent?.isActive = false
            listAndIconLeadingToAllTagsColumn?.isActive = true
            columnLeadingToContent?.isActive = false
            columnLeadingToAllTagsColumn?.isActive = true
        } else {
            listAndIconLeadingToAllTagsColumn?.isActive = false
            listAndIconLeadingToContent?.isActive = true
            columnLeadingToAllTagsColumn?.isActive = false
            columnLeadingToContent?.isActive = true
        }
    }

    /// 侧栏点击「所有标签…」：仿访达显示左侧全部标签分栏 + 右侧对应标签文件视图
    func showAllTags(selecting initialTag: String? = nil) {
        leaveSharedMode()
        isCleared = false
        if tagName == nil && !isAllTagsMode {
            viewModeBeforeTag = viewMode
        }
        isAllTagsMode = true
        if viewMode == .columns { viewMode = .list }
        syncAllTagsColumnVisibility()
        allTagsColumn.reload(selecting: initialTag ?? tagName, forceSpotlightRefresh: true)
        if let selected = allTagsColumn.selectedTagName {
            selectTagInAllTagsBrowser(selected)
        } else {
            tagName = nil
            items = []
            emptyLabel.stringValue = "暂无标签".localized
            emptyLabel.isHidden = false
            applyOrganization()
            refreshPathBar()
            updateNavigationButtons()
            updateStatus()
        }
        activate()
        allTagsColumn.focus()
    }

    private func selectTagInAllTagsBrowser(_ name: String) {
        isCleared = false
        tagName = name
        items = []
        emptyLabel.stringValue = String(format: "正在查找带有「%@」标签的项目…".localized, name)
        emptyLabel.isHidden = false
        applyOrganization()
        refreshPathBar()
        updateNavigationButtons()
        updateStatus()
        delegate?.paneDidActivate(self)
        runTagSearch(name)
    }

    /// 侧栏点击标签：平铺列出所有带该标签的项目（与访达一致）。
    func showTag(_ name: String) {
        leaveSharedMode()
        isCleared = false
        isAllTagsMode = false
        syncAllTagsColumnVisibility()
        // 先落状态再 activate：焦点回调要靠 tagName 把侧栏切到对应的标签行
        if tagName == nil { viewModeBeforeTag = viewMode }
        tagName = name
        if viewMode == .columns { viewMode = .list }
        activate()
        items = []
        emptyLabel.stringValue = String(format: "正在查找带有「%@」标签的项目…".localized, name)
        emptyLabel.isHidden = false
        applyOrganization()
        refreshPathBar()
        updateNavigationButtons()
        updateStatus()
        runTagSearch(name)
    }

    private func runTagSearch(_ name: String) {
        tagSearch.search(tag: name) { [weak self] urls in
            guard let self, self.tagName == name else { return }
            self.items = urls.compactMap { FileItem(url: $0) }
            self.emptyLabel.stringValue = String(format: "没有带「%@」标签的项目".localized, name)
            self.emptyLabel.isHidden = !self.items.isEmpty
            self.applyOrganization()
            self.updateStatus()
        }
    }

    /// 清空标签视图并置于未选中状态（当浏览的标签被删除时调用）
    func clearTagView() {
        guard tagName != nil || isTagView else { return }
        if isAllTagsMode {
            allTagsColumn.reload(forceSpotlightRefresh: true)
            if let nextTag = allTagsColumn.selectedTagName {
                selectTagInAllTagsBrowser(nextTag)
                return
            }
        }
        tagSearch.cancel()
        tagName = nil
        isAllTagsMode = false
        syncAllTagsColumnVisibility()
        isCleared = true
        if let previous = viewModeBeforeTag {
            viewModeBeforeTag = nil
            viewMode = previous
        }
        items = []
        emptyLabel.stringValue = ""
        emptyLabel.isHidden = true
        pathBar.clearBadge()
        pathBar.setBlank()
        applyOrganization()
        updateStatus()
        updateNavigationButtons()
        delegate?.paneDidActivate(self)
    }

    /// 侧栏点击 iCloud「共享」：实时列出所有共享项目（与访达一致）。
    func showShared() {
        leaveTagMode()
        isCleared = false
        isSharedView = true
        updateDirectoryWatcher()
        restoreGroupModeForCurrentScope()
        activate()
        items = []
        emptyLabel.stringValue = "正在查找共享项目…".localized
        emptyLabel.isHidden = false
        applyOrganization()
        refreshPathBar()
        updateNavigationButtons()
        updateStatus()
        sharedRequestGeneration &+= 1
        let expectedGen = sharedRequestGeneration
        sharedSearch.start { [weak self] found in
            guard let self, self.isSharedView, self.sharedRequestGeneration == expectedGen else { return }
            self.items = found
            self.emptyLabel.stringValue = "没有共享项目".localized
            self.emptyLabel.isHidden = !self.items.isEmpty
            self.applyOrganization()
            self.updateStatus()
        }
    }

    private func leaveSharedMode() {
        guard isSharedView else { return }
        sharedRequestGeneration &+= 1
        sharedSearch.stop()
        isSharedView = false
        pathBar.clearBadge()
        emptyLabel.stringValue = "文件夹为空".localized
        emptyLabel.isHidden = true
    }

    /// 侧栏点击「最近使用」：实时列出最近打开/使用过的文件。
    func showRecents() {
        leaveTagMode()
        isCleared = false
        isRecentsView = true
        updateDirectoryWatcher()
        restoreGroupModeForCurrentScope()
        activate()
        items = []
        emptyLabel.stringValue = "正在查找最近使用的项目…".localized
        emptyLabel.isHidden = false
        applyOrganization()
        refreshPathBar()
        updateNavigationButtons()
        updateStatus()
        recentsRequestGeneration &+= 1
        let expectedGen = recentsRequestGeneration
        recentsSearch.start { [weak self] found in
            guard let self, self.isRecentsView, self.recentsRequestGeneration == expectedGen else { return }
            self.items = found
            self.emptyLabel.stringValue = "没有最近使用的项目".localized
            self.emptyLabel.isHidden = !self.items.isEmpty
            self.applyOrganization()
            self.updateStatus()
        }
    }

    private func leaveRecentsMode() {
        guard isRecentsView else { return }
        recentsRequestGeneration &+= 1
        recentsSearch.stop()
        isRecentsView = false
        pathBar.clearBadge()
        emptyLabel.stringValue = "文件夹为空".localized
        emptyLabel.isHidden = true
    }

    /// 离开标签视图：恢复进入前的显示方式，地址栏回到真实目录。
    private func leaveTagMode() {
        leaveSharedMode()
        leaveRecentsMode()
        isCleared = false
        guard tagName != nil || isAllTagsMode else { return }
        tagSearch.cancel()
        tagName = nil
        isAllTagsMode = false
        syncAllTagsColumnVisibility()
        emptyLabel.stringValue = "文件夹为空"
        emptyLabel.isHidden = true
        if let previous = viewModeBeforeTag {
            viewModeBeforeTag = nil
            viewMode = previous
        }
        refreshPathBar()
        updateNavigationButtons()
        updateStatus()
    }

    /// 点击表头排序：同一列再次点击切换升降序
    private func toggleSort(_ field: SortField) {
        if sortField == field {
            ascending.toggle()
            AppSettings.sortAscending = ascending
        } else {
            applySort(field)
        }
    }

    private func applyOrganization() {
        listView.sortField = sortField
        listView.ascending = ascending
        listView.currentFolderURL = currentURL
        listView.showPathBaseURL = (isInlineSearchVisible && searchBar.options.showPath) ? activeDirectoryURL : nil
        listView.showLocateButtonOnHover = isInlineSearchVisible || isTagView || isSharedView || isRecentsView
        iconView.currentFolderURL = currentURL
        galleryView.currentFolderURL = currentURL

        let activeItems = effectiveDisplayedItems()
        let isFiltering = isInlineSearchActiveFilter

        sections = FileOrganizer.sections(items: activeItems,
                                          sort: sortField,
                                          ascending: ascending,
                                          group: groupMode)
        // 仅刷新当前可见的视图模式，避免后台隐藏视图重复读取磁盘或重排大量单元格
        switch viewMode {
        case .list:
            listView.update(sections: sections)
        case .icons:
            iconView.update(sections: sections)
        case .gallery:
            galleryView.update(sections: sections)
        case .columns:
            if isFiltering || isTagView || isSharedView || isRecentsView || isCleared {
                columnView.refreshWithCustomItems(activeItems, sort: sortField, ascending: ascending, group: groupMode)
            } else {
                columnView.refresh(root: currentURL, sort: sortField, ascending: ascending, group: groupMode)
            }
        }
        updateStatus()
    }

    // MARK: - 窗格内联搜索（⌘F）

    private var isInlineSearchActiveFilter: Bool {
        guard isInlineSearchVisible else { return false }
        return !searchBar.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func effectiveDisplayedItems() -> [FileItem] {
        guard isInlineSearchActiveFilter else { return items }
        let opts = searchBar.options
        if opts.searchSubfolders, let cached = inlineSearchRecursiveResults {
            return cached
        }
        let matcher = opts.matchMode.makeMatcher(pattern: searchBar.query)
        return items.filter { matcher($0.name) }
    }

    func showInlineSearch() {
        activate()
        if isInlineSearchVisible {
            hideInlineSearch(animated: true)
            return
        }
        isInlineSearchVisible = true
        searchBar.isHidden = false
        layoutSubtreeIfNeeded()

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            ctx.allowsImplicitAnimation = true
            self.searchBarHeightConstraint?.animator().constant = PaneSearchBar.barHeight
            self.searchBar.animator().alphaValue = 1.0
            self.layoutSubtreeIfNeeded()
        }, completionHandler: { [weak self] in
            self?.searchBar.focusField()
        })
    }

    func hideInlineSearch(animated: Bool, clearSnapshotForCurrentURL: Bool = true) {
        if clearSnapshotForCurrentURL {
            searchSnapshotsByPath.removeValue(forKey: activeDirectoryURL.standardizedFileURL.path)
        }
        guard isInlineSearchVisible else { return }
        inlineSearchWorkItem?.cancel()
        inlineSearchWorkItem = nil
        inlineSearchRecursiveResults = nil
        isInlineSearchVisible = false
        searchBar.reset()
        applyOrganization()

        if animated {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                ctx.allowsImplicitAnimation = true
                self.searchBarHeightConstraint?.animator().constant = 0
                self.searchBar.animator().alphaValue = 0.0
                self.layoutSubtreeIfNeeded()
            }, completionHandler: { [weak self] in
                guard let self, !self.isInlineSearchVisible else { return }
                self.searchBar.isHidden = true
                self.focus()
            })
        } else {
            searchBarHeightConstraint?.constant = 0
            searchBar.alphaValue = 0
            searchBar.isHidden = true
        }
    }

    private func handleInlineSearchChanged(query: String, options: PaneSearchBar.Options) {
        inlineSearchWorkItem?.cancel()
        inlineSearchWorkItem = nil

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchBar.setSearching(false)
            inlineSearchRecursiveResults = nil
            applyOrganization()
            return
        }

        if !options.searchSubfolders {
            searchBar.setSearching(false)
            inlineSearchRecursiveResults = nil
            applyOrganization()
            return
        }

        // 预编译一次匹配闭包（避免通配符/正则在遍历数万个文件时反复编译 NSRegularExpression）
        let matcher = options.matchMode.makeMatcher(pattern: trimmed)
        let instantLocal = items.filter { matcher($0.name) }
        inlineSearchRecursiveResults = instantLocal
        applyOrganization()
        searchBar.setSearching(true)

        // 再走 FileSearchEngine（内存索引毫秒级首屏 + C 层 POSIX fts 极速实时扫描）
        let rootURL = activeDirectoryURL
        let showHidden = AppSettings.showHidden
        var workItem: DispatchWorkItem!
        workItem = DispatchWorkItem { [weak self] in
            FileSearchEngine.shared.quickSearchInFolder(
                rootURL: rootURL,
                showHidden: showHidden,
                limit: 400,
                matcher: matcher,
                shouldAbort: { workItem.isCancelled },
                onPartial: { [weak self] partial in
                    guard let self, self.isInlineSearchVisible, self.inlineSearchWorkItem === workItem else { return }
                    self.inlineSearchRecursiveResults = partial
                    self.applyOrganization()
                },
                onComplete: { [weak self] finalItems in
                    guard let self, self.isInlineSearchVisible, self.inlineSearchWorkItem === workItem else { return }
                    self.inlineSearchRecursiveResults = finalItems
                    self.searchBar.setSearching(false)
                    self.applyOrganization()
                }
            )
        }
        inlineSearchWorkItem = workItem
        DispatchQueue.global(qos: .userInitiated).async(execute: workItem)
    }

    private func handleDroppedFiles(_ urls: [URL], destinationDirectory: URL, isCopy: Bool) {
        // 等待 CoreDrag 完成 concludeDragOperation 与 draggingEnded 后，在后台线程执行磁盘拷贝/移动，完成后回到主线程刷新界面。
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.08) { [weak self] in
            let pairs = FileOperations.transferWithMapping(urls: urls, to: destinationDirectory, isCopy: isCopy)
            let created = pairs.map(\.destination)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if !pairs.isEmpty {
                    if isCopy {
                        self.recordUndoAction(.copy(pairs: pairs.map { (source: $0.source, created: $0.destination) }))
                    } else {
                        self.recordUndoAction(.move(pairs: pairs.map { (from: $0.source, to: $0.destination) }))
                    }
                    FileOperations.playFileAddedSound()
                }
                NotificationCenter.default.post(name: .filesDidChangeOnDisk, object: nil)
                if !created.isEmpty {
                    DispatchQueue.main.async { [weak self] in
                        self?.select(urls: Set(created))
                    }
                }
            }
        }
    }

    // MARK: - 窗口级统一拖拽分发接口

    private func resolveDropURL(atWindowPoint windowPoint: NSPoint, showHighlight: Bool) -> URL? {
        guard !isVirtualView else {
            handleWindowDragExited()
            return nil
        }

        // 1. 若悬停在窗格标签栏上，优先落盘到对应标签页目录（并支持悬停 0.45s 自动切换标签）
        if !tabBar.isHidden {
            let ptInTabBar = tabBar.convert(windowPoint, from: nil)
            if tabBar.bounds.contains(ptInTabBar) {
                clearContentDropHighlight()
                if let tab = tabBar.resolveDropTab(atWindowPoint: windowPoint) {
                    return tab.url
                }
                return nil
            }
        }
        tabBar.clearExternalDropHighlight()

        // 2. 分发给当前可见的文件视图定位子文件夹或当前目录
        switch viewMode {
        case .list:
            return listView.resolveDropDestination(atWindowPoint: windowPoint, showHighlight: showHighlight)
        case .icons:
            return iconView.resolveDropDestination(atWindowPoint: windowPoint, showHighlight: showHighlight)
        case .columns:
            return columnView.resolveDropDestination(atWindowPoint: windowPoint, showHighlight: showHighlight)
        case .gallery:
            return galleryView.resolveDropDestination(atWindowPoint: windowPoint, showHighlight: showHighlight)
        }
    }

    private func clearContentDropHighlight() {
        listView.clearExternalDropHighlight()
        iconView.clearExternalDropHighlight()
        columnView.clearExternalDropHighlight()
        galleryView.clearExternalDropHighlight()
    }

    func handleWindowDragUpdated(_ sender: any NSDraggingInfo, windowPoint: NSPoint) -> NSDragOperation {
        guard FileOperations.canAcceptDrop(from: sender),
              let destURL = resolveDropURL(atWindowPoint: windowPoint, showHighlight: true) else {
            handleWindowDragExited()
            return []
        }
        let op = FileOperations.dragOperation(for: sender, destination: destURL)
        if op.isEmpty {
            handleWindowDragExited()
        }
        return op
    }

    func handleWindowDragExited() {
        tabBar.clearExternalDropHighlight()
        clearContentDropHighlight()
    }

    func handleWindowPerformDrop(_ sender: any NSDraggingInfo, windowPoint: NSPoint) -> Bool {
        let destURL = resolveDropURL(atWindowPoint: windowPoint, showHighlight: false)
        handleWindowDragExited()
        guard let destURL else { return false }

        let urls = FileOperations.readURLs(from: sender)
        if !urls.isEmpty {
            let isCopy = FileOperations.shouldCopy(for: sender, destination: destURL)
            handleDroppedFiles(urls, destinationDirectory: destURL, isCopy: isCopy)
            return true
        }
        return FileOperations.receiveFilePromises(from: sender, into: destURL) { [weak self] received in
            guard let self, !received.isEmpty else { return }
            self.reload()
            self.select(urls: Set(received))
        }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard FileOperations.canAcceptDrop(from: sender) else { return [] }
        return FileOperations.dragOperation(for: sender, destination: currentURL)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        draggingEntered(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = FileOperations.readURLs(from: sender)
        if !urls.isEmpty {
            let isCopy = FileOperations.shouldCopy(for: sender, destination: currentURL)
            handleDroppedFiles(urls, destinationDirectory: currentURL, isCopy: isCopy)
            return true
        }
        return FileOperations.receiveFilePromises(from: sender, into: currentURL) { [weak self] received in
            guard let self, !received.isEmpty else { return }
            self.reload()
            self.select(urls: Set(received))
        }
    }

    private func applyViewMode() {
        listView.isHidden = viewMode != .list
        iconView.isHidden = viewMode != .icons
        galleryView.isHidden = viewMode != .gallery
        columnView.isHidden = viewMode != .columns
        listAndIconContainer.isHidden = viewMode == .columns
        syncAllTagsColumnVisibility()
        pathBar.isColumnMode = viewMode == .columns && !isVirtualView
        sizeSlider.configure(for: viewMode)
        switch viewMode {
        case .list:
            listView.update(sections: sections)
            listView.focus()
        case .icons:
            iconView.update(sections: sections)
            iconView.focus()
        case .gallery:
            galleryView.update(sections: sections)
            galleryView.focus()
        case .columns:
            if isVirtualView || isInlineSearchActiveFilter {
                columnView.refreshWithCustomItems(effectiveDisplayedItems(), sort: sortField, ascending: ascending, group: groupMode)
            } else {
                columnView.refresh(root: currentURL, sort: sortField, ascending: ascending, group: groupMode)
            }
            columnView.focus()
        }
        refreshPathBar()
        updateNavigationButtons()
        updateStatus()
        syncPreviewPaneState()
    }

    /// 导航按钮的依据：分栏模式下取「当前显示位置」。
    private var navigationBaseURL: URL {
        viewMode == .columns ? columnView.displayURL : currentURL
    }

    private func updateNavigationButtons() {
        // 不用 NSButton.isEnabled 表达历史状态：inline 无边框按钮在禁用时会
        // 把模板图标画得近乎透明，看起来像箭头消失。始终保持图标可见，
        // 仅降低透明度；动作本身仍会检查是否有可导航的位置。
        updateNavigationButton(backButton, available: canGoBack)
        updateNavigationButton(forwardButton, available: canGoForward)
    }

    private func updateNavigationButton(_ button: NSButton, available: Bool) {
        button.isEnabled = available
        button.alphaValue = available ? 1 : 0.35
    }

    private func updateStatus() {
        // 分栏模式下统计当前活动列（虚拟视图或搜索过滤下直接统计可见条目数）
        let count = (viewMode == .columns && !isVirtualView && !isInlineSearchActiveFilter) ? columnView.activeColumnItemCount : effectiveDisplayedItems().count
        let selection = currentSelection()
        let selected = selection.count
        if selected > 0 {
            var totalBytes: Int64 = 0
            var hasKnownSize = false
            for item in selection {
                if !item.isDirectory {
                    if item.size >= 0 {
                        totalBytes += item.size
                        hasKnownSize = true
                    }
                } else if let cached = BundleSizeCache.shared.size(for: item.url) {
                    totalBytes += cached
                    hasKnownSize = true
                }
            }
            if hasKnownSize {
                statusLeft.stringValue = String(format: "%1$d 个项目，已选 %2$d 个（%3$@）".localized, count, selected, Format.bytes(totalBytes))
            } else {
                statusLeft.stringValue = String(format: "%1$d 个项目，已选 %2$d 个".localized, count, selected)
            }
        } else {
            statusLeft.stringValue = String(format: "%d 个项目".localized, count)
        }

        if let values = try? currentURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let capacity = values.volumeAvailableCapacityForImportantUsage, capacity > 0 {
            statusRight.stringValue = String(format: "可用 %@".localized, Format.bytes(capacity))
        } else {
            statusRight.stringValue = ""
        }
    }

    // MARK: - 选中

    func currentSelection() -> [FileItem] {
        switch viewMode {
        case .list: return listView.selectedItems
        case .icons: return iconView.selectedItems
        case .gallery: return galleryView.selectedItems
        case .columns: return columnView.selectedItems
        }
    }

    private var selectedURLs: Set<URL> {
        Set(currentSelection().map { $0.url })
    }

    private func selectionChanged() {
        contextTargetItems.removeAll()
        refreshPathBar()
        updateStatus()
        activate()
        updatePreviewContent()
        delegate?.paneDidChangeSelection(self)
    }

    // MARK: - 预览模式控制

    @objc private func previewButtonClicked() {
        togglePreviewPane()
    }

    @objc func togglePreviewPane() {
        let current = AppSettings.isPreviewPaneVisible(for: viewMode)
        let newVisible = !current
        AppSettings.setPreviewPaneVisible(newVisible, for: viewMode)
        syncPreviewPaneState()
    }

    func prepareForRemoval() {
        directoryWatcher?.stop()
        directoryWatcher = nil
        previewPane.closePreviewView()
        galleryView.closePreviewView()
    }

    private func syncPreviewPaneState() {
        let isVisible = AppSettings.isPreviewPaneVisible(for: viewMode)
        previewButton.isOn = isVisible
        previewButton.contentTintColor = isVisible ? .controlAccentColor : .secondaryLabelColor

        if viewMode == .columns {
            previewPane.closePreviewView()
            previewPane.isHidden = true
            previewSplitter.isHidden = true
            listAndIconTrailingToSplitter?.isActive = false
            listAndIconTrailingToContent?.isActive = true
            previewWidthConstraint?.isActive = false
            columnView.isPreviewEnabled = isVisible
        } else {
            if isVisible {
                previewPane.isHidden = false
                previewSplitter.isHidden = false
                listAndIconTrailingToContent?.isActive = false
                listAndIconTrailingToSplitter?.isActive = true
                previewWidthConstraint?.isActive = true
                updatePreviewContent()
            } else {
                previewPane.closePreviewView()
                previewPane.isHidden = true
                previewSplitter.isHidden = true
                listAndIconTrailingToSplitter?.isActive = false
                listAndIconTrailingToContent?.isActive = true
                previewWidthConstraint?.isActive = false
            }
        }
    }

    private func updatePreviewContent() {
        guard !previewPane.isHidden, viewMode != .columns else { return }
        let selection = currentSelection()
        if selection.count == 1 {
            previewPane.configure(with: selection[0])
        } else if selection.count > 1 {
            previewPane.configure(with: selection)
        } else {
            previewPane.configureEmpty(folder: currentURL, itemsCount: items.count)
        }
    }

    // MARK: - 打开

    func open(_ item: FileItem) {
        if item.isNavigable {
            if NSEvent.modifierFlags.contains(.command) {
                openNewTab(url: item.url, select: true)
            } else {
                navigate(to: item.url)
            }
            return
        }
        // 若是 macOS 替身文件（Finder Alias）且指向普通文件夹，直接在 Maple 中进入目标目录
        if let vals = try? item.url.resourceValues(forKeys: [.isAliasFileKey]),
           vals.isAliasFile == true,
           let resolved = try? URL(resolvingAliasFileAt: item.url, options: .withoutUI),
           let targetVals = try? resolved.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
           targetVals.isDirectory == true,
           targetVals.isPackage != true {
            if NSEvent.modifierFlags.contains(.command) {
                openNewTab(url: resolved, select: true)
            } else {
                navigate(to: resolved)
            }
            return
        }
        NSWorkspace.shared.open(item.url)
    }

    // MARK: - 窗格内多标签页（方案 B：每窗格独立标签）

    private func snapshotCurrentStateIntoActiveTab() {
        guard tabs.indices.contains(activeTabIndex) else { return }
        let baseURL = (viewMode == .columns && !isTagView && !isSharedView && !isRecentsView)
            ? columnView.displayURL.standardizedFileURL
            : currentURL.standardizedFileURL
        tabs[activeTabIndex].url = baseURL
        tabs[activeTabIndex].title = PaneTabItem.displayTitle(
            for: baseURL,
            tagName: tagName,
            isAllTagsMode: isAllTagsMode,
            isSharedView: isSharedView,
            isRecentsView: isRecentsView
        )
        tabs[activeTabIndex].backStack = backStack
        tabs[activeTabIndex].forwardStack = forwardStack
        tabs[activeTabIndex].displayedLocation = displayedLocation
        tabs[activeTabIndex].tagName = tagName
        tabs[activeTabIndex].isAllTagsMode = isAllTagsMode
        tabs[activeTabIndex].isSharedView = isSharedView
        tabs[activeTabIndex].isRecentsView = isRecentsView
        tabs[activeTabIndex].isSearchVisible = isInlineSearchVisible
        tabs[activeTabIndex].searchQuery = searchBar.query
        tabs[activeTabIndex].searchOptions = searchBar.options
        tabs[activeTabIndex].searchSnapshotsByPath = searchSnapshotsByPath
    }

    private func syncActiveTabState() {
        snapshotCurrentStateIntoActiveTab()
        refreshTabBarUI()
    }

    private func refreshTabBarUI() {
        let shouldShow = tabs.count > 1
        tabBar.isHidden = !shouldShow
        tabBarHeightConstraint?.constant = shouldShow ? PaneTabBar.barHeight : 0
        let activeID = tabs.indices.contains(activeTabIndex) ? tabs[activeTabIndex].id : nil
        tabBar.update(tabs: tabs, activeID: activeID)
    }

    private func applyTabState(_ tab: PaneTabItem) {
        backStack = tab.backStack
        forwardStack = tab.forwardStack
        displayedLocation = tab.displayedLocation

        if tab.isRecentsView {
            showRecents()
        } else if tab.isSharedView {
            showShared()
        } else if tab.isAllTagsMode {
            showAllTags(selecting: tab.tagName)
        } else if let tag = tab.tagName {
            showTag(tag)
        } else {
            leaveTagMode()
            suppressHistory = true
            currentURL = tab.url
            restoreGroupModeForCurrentScope()
            reload()
            suppressHistory = false
            delegate?.pane(self, didNavigateTo: currentURL)
        }
        applyTabSearchState(tab)
        refreshTabBarUI()
    }

    private func saveInlineSearchSnapshot(for url: URL) {
        let key = url.standardizedFileURL.path
        if isInlineSearchVisible {
            searchSnapshotsByPath[key] = InlineSearchSnapshot(
                isVisible: true,
                query: searchBar.query,
                options: searchBar.options
            )
        } else {
            searchSnapshotsByPath.removeValue(forKey: key)
        }
    }

    private func restoreInlineSearchIfNeeded(for url: URL) {
        let key = url.standardizedFileURL.path
        guard let snap = searchSnapshotsByPath[key], snap.isVisible else {
            if isInlineSearchVisible {
                hideInlineSearch(animated: false, clearSnapshotForCurrentURL: false)
            }
            return
        }
        inlineSearchWorkItem?.cancel()
        inlineSearchWorkItem = nil
        inlineSearchRecursiveResults = nil
        isInlineSearchVisible = true
        searchBar.applyState(query: snap.query, options: snap.options)
        searchBarHeightConstraint?.constant = PaneSearchBar.barHeight
        searchBar.alphaValue = 1.0
        searchBar.isHidden = false
        if !snap.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            handleInlineSearchChanged(query: snap.query, options: snap.options)
        } else {
            applyOrganization()
        }
    }

    private func applyTabSearchState(_ tab: PaneTabItem) {
        inlineSearchWorkItem?.cancel()
        inlineSearchWorkItem = nil
        inlineSearchRecursiveResults = nil

        searchSnapshotsByPath = tab.searchSnapshotsByPath
        isInlineSearchVisible = tab.isSearchVisible
        searchBar.applyState(query: tab.searchQuery, options: tab.searchOptions)
        if tab.isSearchVisible {
            searchBarHeightConstraint?.constant = PaneSearchBar.barHeight
            searchBar.alphaValue = 1.0
            searchBar.isHidden = false
            if !tab.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                handleInlineSearchChanged(query: tab.searchQuery, options: tab.searchOptions)
            } else {
                applyOrganization()
            }
        } else {
            searchBarHeightConstraint?.constant = 0
            searchBar.alphaValue = 0.0
            searchBar.isHidden = true
            applyOrganization()
        }
    }

    func openNewTab(url: URL? = nil, select: Bool = true) {
        snapshotCurrentStateIntoActiveTab()
        let targetURL = (url ?? activeDirectoryURL).standardizedFileURL
        let newTab = PaneTabItem(url: targetURL)
        let insertIndex = min(activeTabIndex + 1, tabs.count)
        tabs.insert(newTab, at: insertIndex)
        if select {
            activeTabIndex = insertIndex
            applyTabState(newTab)
        } else {
            refreshTabBarUI()
        }
        activate()
    }

    func duplicateTab(id: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        if idx == activeTabIndex { snapshotCurrentStateIntoActiveTab() }
        let src = tabs[idx]
        let copy = PaneTabItem(
            url: src.url,
            title: src.title,
            backStack: src.backStack,
            forwardStack: src.forwardStack,
            displayedLocation: src.displayedLocation,
            tagName: src.tagName,
            isAllTagsMode: src.isAllTagsMode,
            isSharedView: src.isSharedView,
            isPinned: false
        )
        let insertIndex = idx + 1
        tabs.insert(copy, at: insertIndex)
        activeTabIndex = insertIndex
        applyTabState(copy)
        activate()
    }

    func selectTab(id: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        selectTab(at: idx)
    }

    func selectTab(at index: Int) {
        guard tabs.indices.contains(index), index != activeTabIndex else {
            activate()
            return
        }
        snapshotCurrentStateIntoActiveTab()
        activeTabIndex = index
        applyTabState(tabs[index])
        activate()
    }

    func selectNextTab() {
        guard tabs.count > 1 else { return }
        let next = (activeTabIndex + 1) % tabs.count
        selectTab(at: next)
    }

    func selectPreviousTab() {
        guard tabs.count > 1 else { return }
        let prev = (activeTabIndex - 1 + tabs.count) % tabs.count
        selectTab(at: prev)
    }

    /// 关闭当前标签页。若仅剩最后一个标签则返回 false，由调用方决定是否关闭窗口。
    @discardableResult
    func closeCurrentTab() -> Bool {
        guard tabs.count > 1, tabs.indices.contains(activeTabIndex) else { return false }
        let id = tabs[activeTabIndex].id
        closeTab(id: id)
        return true
    }

    func closeTab(id: UUID) {
        guard tabs.count > 1, let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        if idx == activeTabIndex { snapshotCurrentStateIntoActiveTab() }
        let removed = tabs.remove(at: idx)
        closedTabHistory.append(removed)
        if closedTabHistory.count > 20 { closedTabHistory.removeFirst() }

        if idx < activeTabIndex {
            activeTabIndex -= 1
            refreshTabBarUI()
        } else if idx == activeTabIndex {
            activeTabIndex = min(idx, tabs.count - 1)
            applyTabState(tabs[activeTabIndex])
        } else {
            refreshTabBarUI()
        }
    }

    func closeOtherTabs(keeping id: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        snapshotCurrentStateIntoActiveTab()
        let keep = tabs[idx]
        let removed = tabs.enumerated().filter { $0.offset != idx && !$0.element.isPinned }.map(\.element)
        closedTabHistory.append(contentsOf: removed)
        if closedTabHistory.count > 20 { closedTabHistory.removeFirst(closedTabHistory.count - 20) }

        tabs = tabs.filter { $0.id == id || $0.isPinned }
        activeTabIndex = tabs.firstIndex(where: { $0.id == keep.id }) ?? 0
        applyTabState(tabs[activeTabIndex])
    }

    func closeTabsToRight(of id: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }), idx + 1 < tabs.count else { return }
        snapshotCurrentStateIntoActiveTab()
        let activeID = tabs[activeTabIndex].id
        let toRemove = tabs[(idx + 1)...].filter { !$0.isPinned }
        closedTabHistory.append(contentsOf: toRemove)
        if closedTabHistory.count > 20 { closedTabHistory.removeFirst(closedTabHistory.count - 20) }

        tabs = Array(tabs[...idx]) + tabs[(idx + 1)...].filter(\.isPinned)
        if let newActiveIdx = tabs.firstIndex(where: { $0.id == activeID }) {
            activeTabIndex = newActiveIdx
            refreshTabBarUI()
        } else {
            activeTabIndex = min(idx, tabs.count - 1)
            applyTabState(tabs[activeTabIndex])
        }
    }

    func togglePinTab(id: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        snapshotCurrentStateIntoActiveTab()
        let activeID = tabs[activeTabIndex].id
        tabs[idx].isPinned.toggle()
        // 固定标签保持在最左侧
        let pinned = tabs.filter(\.isPinned)
        let regular = tabs.filter { !$0.isPinned }
        tabs = pinned + regular
        activeTabIndex = tabs.firstIndex(where: { $0.id == activeID }) ?? 0
        refreshTabBarUI()
    }

    func reopenClosedTab() {
        guard let restored = closedTabHistory.popLast() else { return }
        snapshotCurrentStateIntoActiveTab()
        let insertIndex = min(activeTabIndex + 1, tabs.count)
        tabs.insert(restored, at: insertIndex)
        activeTabIndex = insertIndex
        applyTabState(restored)
        activate()
    }

    func openSelection() {
        for item in currentSelection() {
            open(item)
            break
        }
    }

    // MARK: - 导航动作

    /// 顶部工具栏标题用的文件夹名（分栏模式下取当前显示位置）。
    var displayedFolderName: String {
        if isCleared { return "" }
        if isRecentsView { return "最近使用".localized }
        if isSharedView { return "共享".localized }
        let base = viewMode == .columns ? columnView.displayURL : currentURL
        if let tagName { return tagName }
        let name = FileManager.default.displayName(atPath: base.path)
        return name.isEmpty ? base.lastPathComponent : name
    }

    /// 是否还有可后退的位置（工具栏箭头用；标签视图、所有标签视图与共享视图无地址位置，不提供前进后退）。
    var canGoBack: Bool { !isVirtualView && !backStack.isEmpty }
    /// 是否还有可前进的位置（工具栏箭头用；标签视图、所有标签视图与共享视图无地址位置，不提供前进后退）。
    var canGoForward: Bool { !isVirtualView && !forwardStack.isEmpty }

    /// 恢复上次的显示方式（不改写全局默认）。
    func restoreViewMode(_ mode: ViewMode) {
        guard viewMode != mode else { return }
        isRestoringViewMode = true
        viewMode = mode
        isRestoringViewMode = false
    }

    /// 定位到某个文件：进入它所在的目录并选中它（搜索结果用）。
    func reveal(_ url: URL) {
        let target = url.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target.path, isDirectory: &isDirectory) else { return }
        activate()
        leaveTagMode()
        if viewMode == .columns {
            columnView.locate(at: target)
            currentURL = columnView.rootURL
            refreshPathBar()
            updateNavigationButtons()
            updateStatus()
        } else {
            if isDirectory.boolValue {
                navigate(to: target)
            } else {
                navigate(to: target.deletingLastPathComponent())
                select(urls: [target])
            }
        }
    }

    /// 定位到某文件/子文件夹所在的父目录并高亮选中它（搜索/最近使用/标签结果用）。
    func locateContainingFolder(of item: FileItem) {
        locate(item.url)
    }

    /// 定位到任意文件或文件夹：切到其所在父目录并高亮选中它（用于搜索/清理/标签跳转）。
    func locate(_ url: URL) {
        let target = url.standardizedFileURL
        let parent = target.deletingLastPathComponent().standardizedFileURL
        guard FileManager.default.fileExists(atPath: target.path) else { return }
        activate()
        leaveTagMode()
        if viewMode == .columns {
            saveInlineSearchSnapshot(for: displayedLocation)
            if isInlineSearchVisible {
                hideInlineSearch(animated: false, clearSnapshotForCurrentURL: false)
            }
            columnView.locate(at: target)
            currentURL = columnView.rootURL
            refreshPathBar()
            updateNavigationButtons()
            updateStatus()
            syncActiveTabState()
            return
        }
        if parent.path == currentURL.standardizedFileURL.path {
            saveInlineSearchSnapshot(for: currentURL)
            if isInlineSearchVisible {
                hideInlineSearch(animated: false, clearSnapshotForCurrentURL: false)
            }
            applyOrganization()
            select(urls: [target])
            syncActiveTabState()
        } else {
            navigate(to: parent)
            select(urls: [target])
        }
    }

    @objc func goBack() {
        guard canGoBack, let previous = backStack.popLast() else { return }
        activate()
        leaveTagMode()
        let departing = displayedLocation
        saveInlineSearchSnapshot(for: departing)
        forwardStack.append(departing)
        goToLocation(previous, record: false)
        restoreInlineSearchIfNeeded(for: previous)
        // 若退回的是上一级父目录，自动高亮刚刚退出的子文件夹，方便定位
        if departing.deletingLastPathComponent().standardizedFileURL.path == previous.standardizedFileURL.path {
            select(urls: [departing])
        }
    }

    @objc func goForward() {
        guard canGoForward, let next = forwardStack.popLast() else { return }
        activate()
        leaveTagMode()
        let departing = displayedLocation
        saveInlineSearchSnapshot(for: departing)
        backStack.append(departing)
        goToLocation(next, record: false)
        restoreInlineSearchIfNeeded(for: next)
    }

    /// 图标/列表视图下是否允许右滑回退：标签视图下始终禁止；常规目录下优先走后退历史，若无历史但非根目录则可右滑回到上一级父目录。
    private var canSwipeBackInIconView: Bool {
        guard !isVirtualView else { return false }
        if canGoBack { return true }
        let base = currentURL.standardizedFileURL
        let parentPath = (base.path as NSString).deletingLastPathComponent
        return !parentPath.isEmpty && parentPath != base.path
    }

    /// 图标/列表视图触摸板右滑回退：有后退历史时执行浏览器式后退；无后退历史时直接退回上一级父文件夹（并将原目录压入前进栈，支持左滑前进回来）。
    private func swipeBackInIconView() {
        guard !isVirtualView else { return }
        if canGoBack {
            goBack()
            return
        }
        let departing = currentURL.standardizedFileURL
        let parentPath = (departing.path as NSString).deletingLastPathComponent
        guard !parentPath.isEmpty, parentPath != departing.path else { return }
        let parent = URL(fileURLWithPath: parentPath).standardizedFileURL

        activate()
        leaveTagMode()
        saveInlineSearchSnapshot(for: departing)
        forwardStack.append(departing)
        goToLocation(parent, record: false)
        restoreInlineSearchIfNeeded(for: parent)
        select(urls: [departing])
    }

    /// 点地址栏上的某一级 / 选下拉里的文件夹 / 点击末段文件。
    ///
    /// 分栏模式下「点某一级」退到那一级（收掉它右侧的列），不保留右侧旧展开目录；
    /// 点击末段文件时，在分栏中高亮选中并定位该文件。
    private func revealLocation(_ url: URL) {
        activate()
        leaveTagMode()
        let target = url.standardizedFileURL

        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir)
        let isDirectory = exists && isDir.boolValue

        if !isDirectory {
            // 点击的是文件：高亮选中并定位到该文件
            let parent = target.deletingLastPathComponent().standardizedFileURL
            if viewMode == .columns {
                if columnView.displayURL.standardizedFileURL.path == parent.path {
                    columnView.select(urls: [target])
                } else {
                    columnView.locate(at: target)
                }
                refreshPathBar()
                updateNavigationButtons()
                updateStatus()
            } else {
                if currentURL.standardizedFileURL.path != parent.path {
                    navigate(to: parent)
                }
                select(urls: [target])
            }
            return
        }

        guard viewMode == .columns else {
            goToLocation(target)
            return
        }

        // 分栏模式：如果在当前列链内，回退到该级并收掉它右侧的所有列
        if columnView.rewind(to: target) {
            refreshPathBar()
            updateNavigationButtons()
            updateStatus()
            return
        }

        // 不在展开链里（如点击了根之上的祖先目录）：以该目录为新的起点，
        // 绝不重新展开右侧旧目录链（与访达一致）
        currentURL = target
        columnView.setRoot(target)
        refreshPathBar()
        updateNavigationButtons()
        updateStatus()
    }

    /// 分栏模式下双击面包屑：把该目录设为最左列（新的根），再把原来的展开链续回去。
    ///
    /// 与单击「退回」不同，双击不改变列的前后顺序、只是把整条链平移到以它为起点。
    private func revealLocationAsRoot(_ url: URL) {
        activate()
        leaveTagMode()
        guard viewMode == .columns else {
            // 非分栏模式没有「最左列」概念，双击等同于普通切换
            goToLocation(url.standardizedFileURL)
            return
        }
        let target = url.standardizedFileURL
        // 先记下当前最深处（双击之前整条链还在），把它作为续接目标
        let keep = columnView.deepestURL.standardizedFileURL
        columnView.setRoot(target)
        columnView.locate(at: keep)
        refreshPathBar()
        updateNavigationButtons()
        updateStatus()
    }

    /// 定位到某个地址。分栏模式下把整条展开链恢复到该地址，
    /// 其它模式直接切换窗格目录。record 为 false 时不写入历史。
    private func goToLocation(_ url: URL, record: Bool = true) {
        let target = url.standardizedFileURL
        guard viewMode == .columns else {
            navigate(to: target, recordHistory: record)
            return
        }
        if record {
            saveInlineSearchSnapshot(for: displayedLocation)
            if isInlineSearchVisible {
                hideInlineSearch(animated: false, clearSnapshotForCurrentURL: false)
            }
        }
        if !record { suppressHistory = true }
        columnView.locate(at: target)
        refreshPathBar()
        updateNavigationButtons()
        if !record { suppressHistory = false }
    }

    @objc func goUp() {
        activate()
        leaveTagMode()
        // 分栏模式下「上一层」从当前显示位置算起（选中的文件夹 / 文件所在列）
        let base = navigationBaseURL
        let parentPath = (base.path as NSString).deletingLastPathComponent
        guard parentPath != base.path else { return }
        let parent = URL(fileURLWithPath: parentPath)

        if parent.standardizedFileURL.path == currentURL.standardizedFileURL.path {
            // 上一层就是窗格根目录：只把分栏展开链收回，不重新导航
            if viewMode == .columns {
                columnView.setRoot(currentURL)
                refreshPathBar()
                updateNavigationButtons()
            }
            return
        }
        navigate(to: parent)
    }

    /// 进入路径编辑（菜单「前往 → 编辑路径」与 ⌘L）。
    @objc func beginEditingPath() {
        activate()
        pathBar.beginEditingPath()
    }

    /// 恢复文件列表的键盘焦点，避免快捷键失效。
    func focus() {
        switch viewMode {
        case .list: listView.focus()
        case .icons: iconView.focus()
        case .gallery: galleryView.focus()
        case .columns: columnView.focus()
        }
    }

    private func restoreFocusAfterPathEditing() {
        focus()
    }

    // MARK: - 排序 / 分组 / 显示选项（由顶部「更多」菜单调用）

    /// 菜单里选排序字段：只切字段，不改升降序（升降序由单独的命令控制）。
    func applySort(_ field: SortField) {
        if sortField != field {
            sortField = field
            ascending = (field == .name)
        }
        AppSettings.sortField = sortField.rawValue
        AppSettings.sortAscending = ascending
    }

    func applyAscending(_ value: Bool) {
        ascending = value
        AppSettings.sortAscending = value
    }

    private var currentGroupScopeKey: String {
        if isRecentsView { return "__virtual__::recents" }
        if isSharedView { return "__virtual__::shared" }
        if isAllTagsMode { return "__virtual__::allTags" }
        if let tag = tagName { return "__virtual__::tag::\(tag)" }
        return currentURL.standardizedFileURL.path
    }

    private func restoreGroupModeForCurrentScope() {
        let fallback: GroupMode = isRecentsView ? .modified : .none
        let resolved = AppSettings.groupMode(forKey: currentGroupScopeKey, default: fallback)
        if groupMode != resolved {
            groupMode = resolved
        } else {
            delegate?.pane(self, didChangeGroupMode: groupMode)
        }
    }

    func applyGroup(_ mode: GroupMode) {
        groupMode = mode
        AppSettings.setGroupMode(mode, forKey: currentGroupScopeKey)
    }

    @objc func refresh() { reload() }

    func toggleHiddenFiles() {
        AppSettings.showHidden.toggle()
        reload()
    }

    /// 「查看显示选项」实时生效。
    func applyDisplayMetrics() {
        iconView.applyIconSize(AppSettings.gridIconSize)
        listView.rowHeight = AppSettings.listRowHeight
        sizeSlider.configure(for: viewMode)
    }

    func updateIconSize(_ size: CGFloat) {
        iconView.applyIconSize(size)
        sizeSlider.configure(for: viewMode)
    }

    func updateRowHeight(_ height: CGFloat) {
        let iconSz = max(16, min(32, height - 6))
        AppSettings.listIconSize = iconSz
        listView.iconSize = iconSz
        listView.rowHeight = height
        sizeSlider.configure(for: viewMode)
    }

    /// 菜单里「显示简介 / 快速查看」的对象名：有选中取选中项，否则取当前目录。
    var menuTargetName: String {
        if let item = currentSelection().first { return item.name }
        if let tagName { return tagName }
        let name = FileManager.default.displayName(atPath: navigationBaseURL.path)
        return name.isEmpty ? navigationBaseURL.lastPathComponent : name
    }

    func requestQuickLook() {
        delegate?.paneDidRequestQuickLook(self)
    }

    // MARK: - 键盘

    private func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chars = event.charactersIgnoringModifiers ?? ""

        if (flags.contains(.command) || flags.contains(.control)) && chars.lowercased() == "z" {
            if flags.contains(.shift) {
                redoAction()
            } else {
                undoAction()
            }
            return true
        }

        if flags == [.command, .option] && (event.keyCode == 51 || event.keyCode == 117) {  // ⌥⌘⌫ / ⌥⌘⌦
            permanentDeleteSelected()
            return true
        }

        if (flags == .command || flags == [.command, .shift]) && chars == "f" {
            return false
        }

        if flags == [] && event.keyCode == 53 && isInlineSearchVisible {
            hideInlineSearch(animated: true)
            return true
        }

        if flags == .command {
            switch chars {
            case "q":
                NSApp.terminate(nil)
                return true
            case "a":
                selectAll()
                return true
            case "c":
                copySelection()
                return true
            case "v":
                paste()
                return true
            case "x":
                cutSelection()
                return true
            case "d":
                contextDuplicate()
                return true
            case "f":
                return false
            case "w":
                if !closeCurrentTab() {
                    window?.performClose(nil)
                }
                return true
            case "[":
                goBack()
                return true
            case "]":
                goForward()
                return true
            default:
                break
            }
            if event.keyCode == 51 || event.keyCode == 117 {  // ⌫ / ⌦
                trashSelected()
                return true
            }
            if event.keyCode == 126 {  // ↑
                goUp()
                return true
            }
            if event.keyCode == 125 {  // ↓
                openSelection()
                return true
            }
        }

        switch event.keyCode {
        case 36, 76:  // Return / Enter
            renameSelected()
            return true
        case 49:  // Space
            delegate?.paneDidRequestQuickLook(self)
            return true
        case 53:  // Escape: 若空格预览窗口打开则关闭它
            if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
                panel.orderOut(nil)
                return true
            }
            return false
        default:
            return false
        }
    }

    func selectAll() {
        switch viewMode {
        case .list: listView.selectAll()
        case .icons: iconView.selectAll()
        case .gallery: galleryView.selectAll()
        case .columns: columnView.selectAll()
        }
        updateStatus()
    }

    func clearSelection() {
        switch viewMode {
        case .list: listView.deselectAll()
        case .icons: iconView.deselectAll()
        case .gallery: galleryView.deselectAll()
        case .columns: columnView.clearSelection()
        }
        updateStatus()
    }

    // MARK: - 地址栏「窗格操作」菜单

    @objc private func showPaneMenu(_ sender: NSButton) {
        activate()
        let menu = makePaneMenu()
        menu.popUp(positioning: nil,
                   at: NSPoint(x: 0, y: sender.bounds.height + 4),
                   in: sender)
    }

    /// 当前窗格目录的常用操作，以及该窗格自己的显示方式、分组和排序。
    private func makePaneMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let currentTerm = TerminalManager.shared.currentTerminal()
        add(menu, String(format: "在“%@”中打开".localized, currentTerm.displayName), #selector(openCurrentDirectoryInTerminal))
        add(menu, "显示简介", #selector(showPaneInfo))
        let otherPane = add(menu, "在其他窗格中显示", #selector(openPaneInOtherPane))
        otherPane.isEnabled = delegate?.paneCanOpenInOtherPane(self) ?? false
        add(menu, "在访达中显示", #selector(revealPaneInFinder))

        menu.addItem(.separator())
        add(menu, "拷贝路径", #selector(copyPanePath))
        let pasteItem = add(menu, "粘贴", #selector(paste(_:)))
        pasteItem.isEnabled = hasPasteableFiles

        menu.addItem(.separator())
        let newFolder = add(menu, "新建文件夹", #selector(createFolder))
        newFolder.isEnabled = !isVirtualView
        let newFile = add(menu, "新建文件", #selector(createFile))
        newFile.isEnabled = !isVirtualView

        menu.addItem(.separator())

        let viewItem = NSMenuItem(title: "显示方式".localized, action: nil, keyEquivalent: "")
        let viewMenu = NSMenu()
        viewMenu.autoenablesItems = false
        for mode in ViewMode.allCases {
            let item = add(viewMenu, mode.title, #selector(paneViewModePicked(_:)))
            item.representedObject = mode.rawValue
            item.state = mode == viewMode ? .on : .off
            item.isEnabled = !isTagView
        }
        viewItem.submenu = viewMenu
        menu.addItem(viewItem)

        let groupItem = NSMenuItem(title: "分组方式".localized, action: nil, keyEquivalent: "")
        let groupMenu = NSMenu()
        groupMenu.autoenablesItems = false
        for (idx, mode) in GroupMode.allCases.enumerated() {
            if idx == 1 { groupMenu.addItem(.separator()) }
            let item = add(groupMenu, mode.title, #selector(paneGroupPicked(_:)))
            item.representedObject = mode.rawValue
            item.state = mode == groupMode ? .on : .off
        }
        groupItem.submenu = groupMenu
        menu.addItem(groupItem)

        let sortItem = NSMenuItem(title: "排序".localized, action: nil, keyEquivalent: "")
        let sortMenu = NSMenu()
        sortMenu.autoenablesItems = false
        for field in SortField.allCases {
            let item = add(sortMenu, field.title, #selector(paneSortPicked(_:)))
            item.representedObject = field.rawValue
            item.state = field == sortField ? .on : .off
        }
        sortMenu.addItem(.separator())
        let asc = add(sortMenu, "升序", #selector(paneOrderPicked(_:)))
        asc.representedObject = "asc"
        asc.state = ascending ? .on : .off
        let desc = add(sortMenu, "降序", #selector(paneOrderPicked(_:)))
        desc.representedObject = "desc"
        desc.state = ascending ? .off : .on
        sortItem.submenu = sortMenu
        menu.addItem(sortItem)

        menu.addItem(.separator())
        add(menu, AppSettings.showHidden ? "隐藏隐藏文件" : "显示隐藏文件", #selector(togglePaneHiddenFiles))
        add(menu, "刷新", #selector(refresh))
        return menu
    }

    @objc private func paneViewModePicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = ViewMode(rawValue: raw) else { return }
        viewMode = mode
    }

    @objc private func paneGroupPicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = GroupMode(rawValue: raw) else { return }
        applyGroup(mode)
    }

    @objc private func paneSortPicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let field = SortField(rawValue: raw) else { return }
        applySort(field)
    }

    @objc private func paneOrderPicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        applyAscending(raw == "asc")
    }

    @objc private func openPaneInOtherPane() {
        delegate?.pane(self, openInOtherPane: currentURL)
    }

    @objc private func togglePaneHiddenFiles() {
        toggleHiddenFiles()
    }

    // MARK: - 文件操作

    @objc func createFolder() {
        guard !isVirtualView else { NSSound.beep(); return }
        let dir = activeDirectoryURL
        let base = "未命名文件夹"
        var candidate = base
        var index = 2
        let fileManager = FileManager.default
        while fileManager.fileExists(atPath: dir.appendingPathComponent(candidate).path) {
            candidate = "\(base) \(index)"
            index += 1
        }
        let target = dir.appendingPathComponent(candidate, isDirectory: true).standardizedFileURL
        do {
            try fileManager.createDirectory(at: target, withIntermediateDirectories: false)
            recordUndoAction(.createFolder(url: target))
            FileOperations.playFileAddedSound()
            reload()
            focus()
            select(urls: [target])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                guard let self else { return }
                self.focus()
                self.select(urls: [target])
                self.renameSelected()
            }
        } catch {
            presentError(error, title: "无法新建文件夹".localized)
        }
    }

    @objc func createFile() {
        guard !isVirtualView else { NSSound.beep(); return }
        let target = uniqueDestination(for: "未命名文件.txt").standardizedFileURL
        do {
            try Data().write(to: target)
            recordUndoAction(.createFile(url: target))
            FileOperations.playFileAddedSound()
            reload()
            focus()
            select(urls: [target])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                guard let self else { return }
                self.focus()
                self.select(urls: [target])
                self.renameSelected()
            }
        } catch {
            presentError(error, title: "无法新建文件".localized)
        }
    }

    private func handleFileRenamed(from oldURL: URL, to newURL: URL) {
        undoStack.append(FileActionRecord(type: .rename(from: oldURL, to: newURL)))
        redoStack.removeAll()
        reload()
        select(urls: [newURL])
        selectionChanged()
    }

    @objc func renameSelected() {
        switch viewMode {
        case .list:
            listView.startRenameSelected()
        case .icons:
            iconView.startRenameSelected()
        case .gallery:
            galleryView.startRenameSelected()
        case .columns:
            columnView.startRenameOnActiveColumn()
        }
    }

    @objc func trashSelected() {
        let targets = effectiveContextItems
        let urls = targets.map { $0.url }
        guard !urls.isEmpty else { return }
        FileOperations.playTrashSound()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            var trashedMapping: [(original: URL, trash: URL)] = []
            var firstError: Error?

            for url in urls {
                var resultingURL: NSURL?
                do {
                    try FileManager.default.trashItem(at: url, resultingItemURL: &resultingURL)
                    if let inTrash = resultingURL as URL? {
                        trashedMapping.append((original: url, trash: inTrash))
                    }
                } catch {
                    // 若系统 API 因文件夹内含受保护/锁定项而失败，回退通过 Finder 移入废纸篓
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
                    if FileManager.default.fileExists(atPath: url.path) {
                        if firstError == nil { firstError = error }
                    }
                }
            }

            DispatchQueue.main.async {
                if !trashedMapping.isEmpty {
                    self.undoStack.append(FileActionRecord(type: .moveToTrash(mapping: trashedMapping)))
                    self.redoStack.removeAll()
                }
                if let firstError, trashedMapping.isEmpty {
                    self.presentError(firstError, title: "无法移到废纸篓".localized)
                } else {
                    self.contextTargetItems.removeAll()
                    if self.viewMode != .columns {
                        self.clearSelection()
                    }
                    self.reload()
                    self.refreshPathBar()
                    self.selectionChanged()
                    self.focus()
                    NotificationCenter.default.post(name: .filesDidChangeOnDisk, object: nil)
                }
            }
        }
    }

    /// 立即永久删除（`⌥⌘⌫`，跳过废纸篓，带二次确认弹窗，与访达行为一致）。
    @objc func permanentDeleteSelected() {
        let targets = effectiveContextItems
        let urls = targets.map { $0.url }
        guard !urls.isEmpty else { return }

        let alert = NSAlert()
        alert.alertStyle = .warning
        if urls.count == 1, let first = urls.first {
            alert.messageText = String(format: "确定要立即删除“%@”吗？".localized, first.lastPathComponent)
        } else {
            alert.messageText = String(format: "确定要立即删除所选的 %d 个项目吗？".localized, urls.count)
        }
        alert.informativeText = "此项目将被立即删除。此操作无法撤销。".localized
        let deleteBtn = alert.addButton(withTitle: "删除".localized)
        deleteBtn.hasDestructiveAction = true
        let cancelBtn = alert.addButton(withTitle: "取消".localized)
        cancelBtn.keyEquivalent = "\u{1b}"

        let runDelete: () -> Void = { [weak self] in
            guard let self else { return }
            FileOperations.playTrashSound()
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                var deletedCount = 0
                var firstError: Error?
                for url in urls {
                    do {
                        try FileManager.default.removeItem(at: url)
                        deletedCount += 1
                    } catch {
                        if firstError == nil { firstError = error }
                    }
                }
                DispatchQueue.main.async {
                    if let firstError, deletedCount == 0 {
                        self.presentError(firstError, title: "无法删除项目".localized)
                    } else {
                        self.contextTargetItems.removeAll()
                        if self.viewMode != .columns {
                            self.clearSelection()
                        }
                        self.reload()
                        self.refreshPathBar()
                        self.selectionChanged()
                        self.focus()
                        NotificationCenter.default.post(name: .filesDidChangeOnDisk, object: nil)
                    }
                }
            }
        }

        if let window {
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn {
                    runDelete()
                }
            }
        } else if alert.runModal() == .alertFirstButtonReturn {
            runDelete()
        }
    }

    // MARK: - 撤销与重做

    private func recordUndoAction(_ type: FileActionRecord.ActionType) {
        undoStack.append(FileActionRecord(type: type))
        redoStack.removeAll()
    }

    private func finishFileUndoRedo(select urls: [URL]? = nil) {
        reload()
        if let urls, !urls.isEmpty {
            select(urls: Set(urls))
        } else if viewMode != .columns {
            clearSelection()
        }
        refreshPathBar()
        selectionChanged()
        NotificationCenter.default.post(name: .filesDidChangeOnDisk, object: nil)
    }

    @objc func undo(_ sender: Any?) {
        undoAction()
    }

    @objc func redo(_ sender: Any?) {
        redoAction()
    }

    @objc func undoAction() {
        guard let record = undoStack.popLast() else {
            NSSound.beep()
            return
        }

        switch record.type {
        case .moveToTrash(let mapping):
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                var restoredURLs: [URL] = []
                var redoMapping: [(original: URL, trash: URL)] = []

                for (original, inTrash) in mapping {
                    guard FileManager.default.fileExists(atPath: inTrash.path) else { continue }
                    let parent = original.deletingLastPathComponent()
                    guard FileManager.default.fileExists(atPath: parent.path) else { continue }

                    var dest = original
                    if FileManager.default.fileExists(atPath: dest.path) {
                        dest = self.uniqueDestination(for: original.lastPathComponent, in: parent)
                    }

                    do {
                        try FileManager.default.moveItem(at: inTrash, to: dest)
                        restoredURLs.append(dest)
                        redoMapping.append((original: dest, trash: inTrash))
                    } catch {
                        print("Failed to restore \(inTrash) to \(dest): \(error)")
                    }
                }

                DispatchQueue.main.async {
                    if !restoredURLs.isEmpty {
                        FileOperations.playFileAddedSound()
                        self.redoStack.append(FileActionRecord(type: .moveToTrash(mapping: redoMapping)))
                        self.finishFileUndoRedo(select: restoredURLs)
                    } else {
                        NSSound.beep()
                    }
                }
            }

        case .rename(let fromURL, let toURL):
            if FileManager.default.fileExists(atPath: toURL.path) && !FileManager.default.fileExists(atPath: fromURL.path) {
                do {
                    try FileManager.default.moveItem(at: toURL, to: fromURL)
                    redoStack.append(FileActionRecord(type: .rename(from: toURL, to: fromURL)))
                    finishFileUndoRedo(select: [fromURL])
                } catch {
                    NSSound.beep()
                }
            } else {
                NSSound.beep()
            }

        case .move(let pairs):
            let fm = FileManager.default
            var restored: [URL] = []
            var redoPairs: [(from: URL, to: URL)] = []
            for (originalFrom, movedTo) in pairs.reversed() {
                guard fm.fileExists(atPath: movedTo.path) else { continue }
                let parent = originalFrom.deletingLastPathComponent()
                guard fm.fileExists(atPath: parent.path) else { continue }
                let dest = fm.fileExists(atPath: originalFrom.path)
                    ? uniqueDestination(for: originalFrom.lastPathComponent, in: parent)
                    : originalFrom
                do {
                    try fm.moveItem(at: movedTo, to: dest)
                    restored.append(dest)
                    redoPairs.append((from: dest, to: movedTo))
                } catch { }
            }
            if !restored.isEmpty {
                FileOperations.playFileAddedSound()
                redoStack.append(FileActionRecord(type: .move(pairs: redoPairs.reversed())))
                finishFileUndoRedo(select: restored)
            } else {
                NSSound.beep()
            }

        case .copy(let pairs):
            let fm = FileManager.default
            var trashedPairs: [(source: URL, created: URL)] = []
            for pair in pairs.reversed() {
                guard fm.fileExists(atPath: pair.created.path) else { continue }
                do {
                    try fm.trashItem(at: pair.created, resultingItemURL: nil)
                    trashedPairs.append(pair)
                } catch { }
            }
            if !trashedPairs.isEmpty {
                FileOperations.playTrashSound()
                redoStack.append(FileActionRecord(type: .copy(pairs: trashedPairs.reversed())))
                finishFileUndoRedo()
            } else {
                NSSound.beep()
            }

        case .createFolder(let url):
            let fm = FileManager.default
            guard fm.fileExists(atPath: url.path) else { NSSound.beep(); return }
            do {
                try fm.trashItem(at: url, resultingItemURL: nil)
                FileOperations.playTrashSound()
                redoStack.append(FileActionRecord(type: .createFolder(url: url)))
                finishFileUndoRedo()
            } catch {
                NSSound.beep()
            }

        case .createFile(let url):
            let fm = FileManager.default
            guard fm.fileExists(atPath: url.path) else { NSSound.beep(); return }
            do {
                try fm.trashItem(at: url, resultingItemURL: nil)
                FileOperations.playTrashSound()
                redoStack.append(FileActionRecord(type: .createFile(url: url)))
                finishFileUndoRedo()
            } catch {
                NSSound.beep()
            }
        }
    }

    @objc func redoAction() {
        guard let record = redoStack.popLast() else {
            NSSound.beep()
            return
        }

        switch record.type {
        case .moveToTrash(let mapping):
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                var trashedMapping: [(original: URL, trash: URL)] = []

                for (urlToTrash, _) in mapping {
                    guard FileManager.default.fileExists(atPath: urlToTrash.path) else { continue }
                    var resultingURL: NSURL?
                    do {
                        try FileManager.default.trashItem(at: urlToTrash, resultingItemURL: &resultingURL)
                        if let inTrash = resultingURL as URL? {
                            trashedMapping.append((original: urlToTrash, trash: inTrash))
                        }
                    } catch { }
                }

                DispatchQueue.main.async {
                    if !trashedMapping.isEmpty {
                        FileOperations.playTrashSound()
                        self.undoStack.append(FileActionRecord(type: .moveToTrash(mapping: trashedMapping)))
                        self.finishFileUndoRedo()
                    }
                }
            }

        case .rename(let fromURL, let toURL):
            if FileManager.default.fileExists(atPath: fromURL.path) && !FileManager.default.fileExists(atPath: toURL.path) {
                do {
                    try FileManager.default.moveItem(at: fromURL, to: toURL)
                    undoStack.append(FileActionRecord(type: .rename(from: fromURL, to: toURL)))
                    finishFileUndoRedo(select: [toURL])
                } catch {
                    NSSound.beep()
                }
            } else {
                NSSound.beep()
            }

        case .move(let pairs):
            let fm = FileManager.default
            var movedURLs: [URL] = []
            var undoPairs: [(from: URL, to: URL)] = []
            for (fromURL, toURL) in pairs {
                guard fm.fileExists(atPath: fromURL.path) else { continue }
                let parent = toURL.deletingLastPathComponent()
                guard fm.fileExists(atPath: parent.path) else { continue }
                let dest = fm.fileExists(atPath: toURL.path)
                    ? uniqueDestination(for: toURL.lastPathComponent, in: parent)
                    : toURL
                do {
                    try fm.moveItem(at: fromURL, to: dest)
                    movedURLs.append(dest)
                    undoPairs.append((from: fromURL, to: dest))
                } catch { }
            }
            if !movedURLs.isEmpty {
                FileOperations.playFileAddedSound()
                undoStack.append(FileActionRecord(type: .move(pairs: undoPairs)))
                finishFileUndoRedo(select: movedURLs)
            } else {
                NSSound.beep()
            }

        case .copy(let pairs):
            let fm = FileManager.default
            var copiedURLs: [URL] = []
            var undoPairs: [(source: URL, created: URL)] = []
            for (sourceURL, targetURL) in pairs {
                guard fm.fileExists(atPath: sourceURL.path) else { continue }
                let parent = targetURL.deletingLastPathComponent()
                guard fm.fileExists(atPath: parent.path) else { continue }
                let dest = fm.fileExists(atPath: targetURL.path)
                    ? uniqueDestination(for: targetURL.lastPathComponent, in: parent)
                    : targetURL
                do {
                    try fm.copyItem(at: sourceURL, to: dest)
                    copiedURLs.append(dest)
                    undoPairs.append((source: sourceURL, created: dest))
                } catch { }
            }
            if !copiedURLs.isEmpty {
                FileOperations.playFileAddedSound()
                undoStack.append(FileActionRecord(type: .copy(pairs: undoPairs)))
                finishFileUndoRedo(select: copiedURLs)
            } else {
                NSSound.beep()
            }

        case .createFolder(let url):
            let fm = FileManager.default
            let parent = url.deletingLastPathComponent()
            guard fm.fileExists(atPath: parent.path) else { NSSound.beep(); return }
            let dest = fm.fileExists(atPath: url.path)
                ? uniqueDestination(for: url.lastPathComponent, in: parent)
                : url
            do {
                try fm.createDirectory(at: dest, withIntermediateDirectories: false)
                FileOperations.playFileAddedSound()
                undoStack.append(FileActionRecord(type: .createFolder(url: dest)))
                finishFileUndoRedo(select: [dest])
            } catch {
                NSSound.beep()
            }

        case .createFile(let url):
            let fm = FileManager.default
            let parent = url.deletingLastPathComponent()
            guard fm.fileExists(atPath: parent.path) else { NSSound.beep(); return }
            let dest = fm.fileExists(atPath: url.path)
                ? uniqueDestination(for: url.lastPathComponent, in: parent)
                : url
            do {
                try Data().write(to: dest)
                FileOperations.playFileAddedSound()
                undoStack.append(FileActionRecord(type: .createFile(url: dest)))
                finishFileUndoRedo(select: [dest])
            } catch {
                NSSound.beep()
            }
        }
    }

    func pasteboardFileURLs() -> [URL] {
        let pb = NSPasteboard.general
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty {
            return urls
        }
        if let filenames = pb.propertyList(forType: .init("NSFilenamesPboardType")) as? [String], !filenames.isEmpty {
            return filenames.map { URL(fileURLWithPath: $0) }
        }
        return []
    }

    var hasPasteableFiles: Bool {
        guard !isVirtualView else { return false }
        return !pasteboardFileURLs().isEmpty || FileOperations.hasPasteboardImage()
    }

    @objc func cutSelection() {
        let targets = effectiveContextItems
        contextTargetItems.removeAll()
        let urls = targets.map { $0.url }
        guard !urls.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
        pasteboard.setString("cut", forType: Self.cutPasteboardType)
    }

    @objc func copySelection() {
        let targets = effectiveContextItems
        contextTargetItems.removeAll()
        let urls = targets.map { $0.url }
        guard !urls.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
        pasteboard.setString("copy", forType: Self.cutPasteboardType)
    }

    @objc func paste(_ sender: Any? = nil) {
        guard !isVirtualView else { NSSound.beep(); return }
        let urls = pasteboardFileURLs()
        let targetDir = activeDirectoryURL

        // 1. 剪贴板无文件 URL 时，检查是否包含图片并自动保存为图片文件
        if urls.isEmpty {
            guard let imagePayload = FileOperations.readPasteboardImageData() else { return }
            let fileName = FileOperations.defaultPastedImageName(ext: imagePayload.ext)
            let destination = uniqueDestination(for: fileName, in: targetDir)
            do {
                try imagePayload.data.write(to: destination, options: .atomic)
                recordUndoAction(.createFile(url: destination.standardizedFileURL))
                NotificationCenter.default.post(name: .filesDidChangeOnDisk, object: nil)
                reload()
                FileOperations.playFileAddedSound()
                select(urls: [destination.standardizedFileURL])
            } catch {
                presentError(error, title: "粘贴失败".localized)
            }
            return
        }

        // 2. 剪贴板包含文件 URL：按原逻辑执行拷贝/移动粘贴
        let isCut = NSPasteboard.general.string(forType: Self.cutPasteboardType) == "cut"

        var createdURLs: [URL] = []
        var transferredPairs: [(source: URL, destination: URL)] = []
        for source in urls {
            let destination = uniqueDestination(for: source.lastPathComponent, in: targetDir)
            do {
                if isCut {
                    try FileManager.default.moveItem(at: source, to: destination)
                } else {
                    try FileManager.default.copyItem(at: source, to: destination)
                }
                createdURLs.append(destination)
                transferredPairs.append((source: source.standardizedFileURL, destination: destination.standardizedFileURL))
            } catch {
                presentError(error, title: "粘贴失败".localized)
                return
            }
        }
        if isCut {
            NSPasteboard.general.setString("", forType: Self.cutPasteboardType)
        }
        if !transferredPairs.isEmpty {
            if isCut {
                recordUndoAction(.move(pairs: transferredPairs.map { (from: $0.source, to: $0.destination) }))
            } else {
                recordUndoAction(.copy(pairs: transferredPairs.map { (source: $0.source, created: $0.destination) }))
            }
        }
        NotificationCenter.default.post(name: .filesDidChangeOnDisk, object: nil)
        reload()
        if !createdURLs.isEmpty {
            FileOperations.playFileAddedSound()
            select(urls: Set(createdURLs))
        }
    }

    // MARK: - 响应链通用标准动作

    @objc func copy(_ sender: Any?) {
        copySelection()
    }

    @objc func cut(_ sender: Any?) {
        cutSelection()
    }

    @objc func duplicate(_ sender: Any?) {
        contextDuplicate()
    }

    override func selectAll(_ sender: Any?) {
        selectAll()
    }

    private func uniqueDestination(for name: String, in directory: URL? = nil) -> URL {
        let dir = directory ?? activeDirectoryURL
        var candidate = dir.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: candidate.path) else { return candidate }

        let nsName = name as NSString
        let base = nsName.deletingPathExtension
        let ext = nsName.pathExtension
        var index = 2
        while true {
            let fileName = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
            candidate = dir.appendingPathComponent(fileName)
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            index += 1
        }
    }

    @objc func copyPath() {
        let targets = effectiveContextItems
        let urls = targets.isEmpty ? [activeDirectoryURL] : targets.map { $0.url }
        copyPathsToPasteboard(urls)
    }

    /// 地址栏菜单始终拷贝当前活动目录，不受文件列表选中项影响。
    @objc private func copyPanePath() {
        copyPathsToPasteboard([activeDirectoryURL])
    }

    private func copyPathsToPasteboard(_ urls: [URL]) {
        let text = urls.map { $0.path }.joined(separator: "\n")
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// 复制副本（Duplicate）
    @objc func contextDuplicate() {
        let targets = effectiveContextItems
        contextTargetItems.removeAll()
        let urls = targets.map { $0.url }
        guard !urls.isEmpty else { return }
        let created = FileOperations.duplicate(urls: urls)
        if !created.isEmpty {
            reload()
            select(urls: Set(created))
        }
    }

    @objc func contextMakeAlias() {
        let targets = effectiveContextItems
        contextTargetItems.removeAll()
        let urls = targets.map { $0.url }
        guard !urls.isEmpty else { return }
        let created = FileOperations.makeAlias(urls: urls)
        if !created.isEmpty {
            reload()
            select(urls: Set(created))
        }
    }

    /// 压缩选中的文件/文件夹
    @objc func contextCompress() {
        let targets = effectiveContextItems
        let urls = targets.map { $0.url }
        guard !urls.isEmpty else { return }
        FileOperations.compress(urls: urls) { [weak self] created in
            self?.reload()
            if let first = created.first {
                self?.select(urls: Set([first]))
            }
        }
    }

    /// 解压缩归档文件
    @objc func contextDecompress() {
        let targets = effectiveContextItems
        let urls = targets.map { $0.url }
        guard !urls.isEmpty else { return }
        FileOperations.decompress(urls: urls) { [weak self] in
            self?.reload()
        }
    }

    /// 直接永久删除（不进废纸篓）
    @objc func deleteImmediately() {
        let targets = effectiveContextItems
        let urls = targets.map { $0.url }
        guard !urls.isEmpty else { return }
        FileOperations.deleteImmediately(urls: urls, window: window) { [weak self] _ in
            guard let self else { return }
            self.contextTargetItems.removeAll()
            if self.viewMode != .columns {
                self.clearSelection()
            }
            self.reload()
            self.refreshPathBar()
            self.selectionChanged()
            self.focus()
            NotificationCenter.default.post(name: .filesDidChangeOnDisk, object: nil)
        }
    }

    /// 清倒废纸篓
    @objc func emptyTrashAction() {
        FileOperations.emptyTrash(window: window) { [weak self] in
            guard let self else { return }
            self.contextTargetItems.removeAll()
            self.clearSelection()
            self.reload()
            self.refreshPathBar()
        }
    }

    /// 查看 App / 包内容
    @objc private func showPackageContents() {
        guard let item = effectiveContextItems.first, item.isPackage else { return }
        navigate(to: item.url)
    }

    @objc func revealInFinder() {
        let targets = effectiveContextItems
        let urls = targets.isEmpty ? [activeDirectoryURL] : targets.map { $0.url }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    @objc private func revealPaneInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([activeDirectoryURL])
    }

    @objc func openInTerminal() {
        let targetURL: URL
        if let target = effectiveContextItems.first {
            targetURL = target.isDirectory ? target.url : activeDirectoryURL
        } else {
            targetURL = activeDirectoryURL
        }
        TerminalManager.shared.open(directoryURL: targetURL)
    }

    /// 无论当前选中了什么文件，必定在当前目录打开终端
    @objc func openCurrentDirectoryInTerminal() {
        TerminalManager.shared.open(directoryURL: activeDirectoryURL)
    }

    func launchInTerminal(_ terminal: InstalledTerminal) {
        let targetURL: URL
        if let target = effectiveContextItems.first {
            targetURL = target.isDirectory ? target.url : activeDirectoryURL
        } else {
            targetURL = activeDirectoryURL
        }
        TerminalManager.shared.open(directoryURL: targetURL, using: terminal)
    }

    @objc func openInSpecificTerminalClicked(_ sender: NSMenuItem) {
        guard let term = sender.representedObject as? InstalledTerminal else { return }
        launchInTerminal(term)
    }

    @objc func openTerminalPreferencesClicked() {
        NotificationCenter.default.post(name: .openTerminalSettingsRequested, object: nil)
    }

    @objc func showInfo() {
        let targets = effectiveContextItems
        let urls = targets.isEmpty ? [navigationBaseURL] : targets.map { $0.url }
        presentInfo(for: urls)
    }

    /// 地址栏菜单显示当前目录简介，而不是列表里恰好选中的项目。
    @objc private func showPaneInfo() {
        presentInfo(for: [navigationBaseURL])
    }

    private func presentInfo(for urls: [URL]) {
        guard !urls.isEmpty else { return }
        FileInfoWindowController.show(for: urls, relativeTo: window)
    }

    private func presentError(_ error: Error, title: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        alert.beginSheetModal(for: window)
    }

    // MARK: - 选中同步

    func select(urls: Set<URL>) {
        switch viewMode {
        case .list: listView.select(urls: urls)
        case .icons: iconView.select(urls: urls)
        case .gallery: galleryView.select(urls: urls)
        case .columns: columnView.select(urls: urls)
        }
        updateStatus()
    }

    // MARK: - 右键菜单

    private func makeContextMenu(clickedItem: FileItem?) -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false

        let selection = currentSelection()
        let targetItems: [FileItem]
        if let clickedItem {
            if selection.contains(where: { $0.url == clickedItem.url }) {
                targetItems = selection
            } else {
                targetItems = [clickedItem]
            }
        } else {
            targetItems = []
        }
        self.contextTargetItems = targetItems
        let hasSelection = !targetItems.isEmpty
        let inTrash = FileItem.isTrash(url: currentURL)

        if hasSelection {
            if inTrash {
                add(menu, "直接删除", #selector(deleteImmediately))
                #if !APP_STORE
                add(menu, "清倒废纸篓", #selector(emptyTrashAction))
                #endif
                menu.addItem(.separator())
            }

            // 1. 打开 / 在新窗格中打开（仅针对文件夹） / 在新窗口定位
            add(menu, "打开", #selector(contextOpen))
            let isFolder = targetItems.count == 1 && targetItems[0].isNavigable
            if isFolder {
                add(menu, "在新标签页中打开", #selector(contextOpenInNewTab))
                add(menu, "在新窗格中打开", #selector(contextOpenInOtherPane))
                if !inTrash {
                    add(menu, "清理此文件夹…", #selector(contextCleanFolder))
                }
            }
            if targetItems.count == 1 {
                let targetItem = targetItems[0]
                let isInDifferentFolder = targetItem.url.deletingLastPathComponent().standardizedFileURL.path != activeDirectoryURL.standardizedFileURL.path
                if (isInlineSearchVisible && isInDifferentFolder) || isTagView || isSharedView || isRecentsView {
                    add(menu, "定位到所在文件夹", #selector(contextLocateContainingFolder))
                }
                add(menu, "在新窗口定位", #selector(contextLocateInOtherPane))
            }

            // 打开方式（仅对单选有效）
            if targetItems.count == 1, let openWithSub = makeOpenWithSubmenu(for: targetItems[0]) {
                let openWithItem = NSMenuItem(title: "打开方式".localized, action: nil, keyEquivalent: "")
                openWithItem.submenu = openWithSub
                menu.addItem(openWithItem)
            }

            // 查看包内容（单选且为 App/Bundle 格式）
            if targetItems.count == 1 && targetItems[0].isPackage {
                add(menu, "查看包内容", #selector(showPackageContents))
            }

            menu.addItem(.separator())

            // 2. 快速查看 & 显示简介
            let qlTitle = targetItems.count == 1
                ? String(format: "快速查看“%@”".localized, targetItems[0].name)
                : String(format: "快速查看 %d 项".localized, targetItems.count)
            let qlItem = add(menu, qlTitle, #selector(contextQuickLook))
            qlItem.keyEquivalent = " "

            let infoItem = add(menu, "显示简介", #selector(showInfo))
            infoItem.keyEquivalent = "i"
            infoItem.keyEquivalentModifierMask = [.command]

            menu.addItem(.separator())

            // 3. 剪切、拷贝、拷贝路径、复制
            let cutTitle = targetItems.count == 1
                ? String(format: "剪切“%@”".localized, targetItems[0].name)
                : String(format: "剪切 %d 项".localized, targetItems.count)
            let cutItem = add(menu, cutTitle, #selector(cutSelection))
            cutItem.keyEquivalent = "x"
            cutItem.keyEquivalentModifierMask = [.command]

            let copyTitle = targetItems.count == 1
                ? String(format: "拷贝“%@”".localized, targetItems[0].name)
                : String(format: "拷贝 %d 项".localized, targetItems.count)
            let copyItem = add(menu, copyTitle, #selector(copySelection))
            copyItem.keyEquivalent = "c"
            copyItem.keyEquivalentModifierMask = [.command]

            let copyPathItem = add(menu, "拷贝路径", #selector(copyPath))
            copyPathItem.keyEquivalent = "c"
            copyPathItem.keyEquivalentModifierMask = [.command, .option]

            if !inTrash {
                let dupItem = add(menu, "复制", #selector(contextDuplicate))
                dupItem.keyEquivalent = "d"
                dupItem.keyEquivalentModifierMask = [.command]

                let aliasItem = add(menu, "制作替身", #selector(contextMakeAlias))
                aliasItem.keyEquivalent = "a"
                aliasItem.keyEquivalentModifierMask = [.control, .command]
            }

            menu.addItem(.separator())

            // 4. 重命名
            if targetItems.count == 1 {
                let renameItem = add(menu, "重命名", #selector(renameSelected))
                renameItem.keyEquivalent = "\r"
            }

            // 5. 压缩 / 解压缩
            if !inTrash {
                let allArchives = targetItems.allSatisfy { FileOperations.isArchive(url: $0.url) }
                if allArchives {
                    let title = targetItems.count == 1 ? String(format: "解压缩“%@”".localized, targetItems[0].name) : String(format: "解压缩 %d 个归档".localized, targetItems.count)
                    add(menu, title, #selector(contextDecompress))
                } else {
                    let title = targetItems.count == 1 ? String(format: "压缩“%@”".localized, targetItems[0].name) : String(format: "压缩 %d 个项目".localized, targetItems.count)
                    add(menu, title, #selector(contextCompress))
                }

                menu.addItem(.separator())
            }

            // 6. 标记（高保真横排颜色打勾圆点 + 右侧 "..." 按钮弹出图2气泡弹窗）
            let colorPickerItem = TagColorPickerMenuItem(targetURLs: targetItems.map { $0.url })
            colorPickerItem.onShowPopover = { [weak self] urls, screenRect in
                DispatchQueue.main.async {
                    self?.showTagPopover(for: urls, screenRect: screenRect)
                }
            }
            menu.addItem(colorPickerItem)

            menu.addItem(.separator())

            // 7. 移到废纸篓 & 直接删除…（废纸篓内已在顶部提供直接删除与清倒废纸篓）
            if !inTrash {
                let trashTitle = targetItems.count == 1 ? "移到废纸篓".localized : String(format: "将 %d 项移到废纸篓".localized, targetItems.count)
                let trashItem = add(menu, trashTitle, #selector(trashSelected))
                trashItem.keyEquivalent = "\u{08}"
                trashItem.keyEquivalentModifierMask = [.command]

                let deleteItem = add(menu, "直接删除…", #selector(deleteImmediately))
                deleteItem.keyEquivalent = "\u{08}"
                deleteItem.keyEquivalentModifierMask = [.command, .option]

                menu.addItem(.separator())
            }

            // 8. 终端 & 访达
            let currentTerm = TerminalManager.shared.currentTerminal()
            add(menu, String(format: "在“%@”中打开".localized, currentTerm.displayName), #selector(openInTerminal))
            appendOtherTerminalsMenu(to: menu, currentTerm: currentTerm)
            add(menu, "在 Finder 中显示", #selector(revealInFinder))
        } else {
            // 空白处右键
            if inTrash {
                #if !APP_STORE
                add(menu, "清倒废纸篓", #selector(emptyTrashAction))
                menu.addItem(.separator())
                #endif
            } else if !isVirtualView {
                add(menu, "新建文件夹", #selector(createFolder))
                add(menu, "新建文件", #selector(createFile))
                menu.addItem(.separator())
                let pasteItem = add(menu, "粘贴", #selector(paste(_:)))
                pasteItem.isEnabled = hasPasteableFiles
                menu.addItem(.separator())
            }
            let currentTerm = TerminalManager.shared.currentTerminal()
            add(menu, String(format: "在“%@”中打开".localized, currentTerm.displayName), #selector(openCurrentDirectoryInTerminal))
            appendOtherTerminalsMenu(to: menu, currentTerm: currentTerm)
            add(menu, "在 Finder 中显示", #selector(revealInFinder))
            menu.addItem(.separator())
            add(menu, "刷新", #selector(refresh))
        }

        return menu
    }

    private func appendOtherTerminalsMenu(to menu: NSMenu, currentTerm: InstalledTerminal) {
        let otherTerms = TerminalManager.shared.scanInstalledTerminals().filter { $0.id != currentTerm.id }
        guard !otherTerms.isEmpty else { return }
        let otherMenu = NSMenu()
        otherMenu.autoenablesItems = false
        for term in otherTerms {
            let item = NSMenuItem(title: term.displayName, action: #selector(openInSpecificTerminalClicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = term
            item.image = term.icon
            otherMenu.addItem(item)
        }
        otherMenu.addItem(.separator())
        let prefItem = NSMenuItem(title: "设置默认终端…".localized, action: #selector(openTerminalPreferencesClicked), keyEquivalent: "")
        prefItem.target = self
        otherMenu.addItem(prefItem)

        let otherItem = NSMenuItem(title: "其他终端".localized, action: nil, keyEquivalent: "")
        otherItem.submenu = otherMenu
        menu.addItem(otherItem)
    }

    func menuDidClose(_ menu: NSMenu) {
        contextTargetItems.removeAll()
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title.localized, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    private func makeOpenWithSubmenu(for item: FileItem) -> NSMenu? {
        let appURLs: [URL]
        if #available(macOS 12.0, *) {
            appURLs = NSWorkspace.shared.urlsForApplications(toOpen: item.url)
        } else {
            appURLs = (LSCopyApplicationURLsForURL(item.url as CFURL, .all)?.takeRetainedValue() as? [URL]) ?? []
        }
        guard !appURLs.isEmpty else { return nil }
        let submenu = NSMenu(title: "打开方式".localized)
        submenu.autoenablesItems = false

        let defaultApp = NSWorkspace.shared.urlForApplication(toOpen: item.url)

        for appURL in appURLs.prefix(10) {
            let appName = FileManager.default.displayName(atPath: appURL.path)
            let isDefault = (appURL.standardizedFileURL.path == defaultApp?.standardizedFileURL.path)
            let title = isDefault ? "\(appName)" + " (默认)".localized : appName
            let m = NSMenuItem(title: title, action: #selector(openWithAppMenuItemClicked(_:)), keyEquivalent: "")
            m.target = self
            m.representedObject = (appURL: appURL, fileURL: item.url)
            let icon = NSWorkspace.shared.icon(forFile: appURL.path)
            icon.size = NSSize(width: 16, height: 16)
            m.image = icon
            submenu.addItem(m)
        }

        submenu.addItem(.separator())
        let otherItem = NSMenuItem(title: "其他…".localized, action: #selector(openWithOtherAppClicked(_:)), keyEquivalent: "")
        otherItem.target = self
        otherItem.representedObject = item.url
        submenu.addItem(otherItem)

        return submenu
    }

    @objc private func openWithAppMenuItemClicked(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? (appURL: URL, fileURL: URL) else { return }
        let config = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open([pair.fileURL], withApplicationAt: pair.appURL, configuration: config, completionHandler: nil)
    }

    @objc private func openWithOtherAppClicked(_ sender: NSMenuItem) {
        guard let fileURL = sender.representedObject as? URL else { return }
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if #available(macOS 11.0, *) {
            panel.allowedContentTypes = [.application]
        } else {
            panel.allowedFileTypes = ["app"]
        }
        panel.message = String(format: "选取用于打开“%@”的应用程序".localized, fileURL.lastPathComponent)
        panel.prompt = "打开".localized
        if let window {
            panel.beginSheetModal(for: window) { resp in
                if resp == .OK, let appURL = panel.url {
                    let config = NSWorkspace.OpenConfiguration()
                    NSWorkspace.shared.open([fileURL], withApplicationAt: appURL, configuration: config, completionHandler: nil)
                }
            }
        } else if panel.runModal() == .OK, let appURL = panel.url {
            let config = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open([fileURL], withApplicationAt: appURL, configuration: config, completionHandler: nil)
        }
    }

    @objc private func contextQuickLook() {
        delegate?.paneDidRequestQuickLook(self)
    }

    @objc private func contextOpen() {
        let targets = effectiveContextItems
        for item in targets {
            open(item)
            break
        }
    }

    @objc private func contextOpenInNewTab() {
        guard let item = effectiveContextItems.first, item.isNavigable else { return }
        openNewTab(url: item.url, select: true)
    }

    @objc private func contextOpenInOtherPane() {
        guard let item = effectiveContextItems.first else { return }
        NotificationCenter.default.post(name: .openInOtherPane, object: item.url)
    }

    @objc private func contextLocateInOtherPane() {
        guard let item = effectiveContextItems.first else { return }
        NotificationCenter.default.post(name: .locateInOtherPane, object: item.url)
    }

    @objc private func contextLocateContainingFolder() {
        guard let item = effectiveContextItems.first else { return }
        locateContainingFolder(of: item)
    }

    @objc private func contextCleanFolder() {
        guard let item = effectiveContextItems.first, item.isNavigable else { return }
        CleanerWindowController.shared.show(targetFolder: item.url) { [weak self] url in
            guard let self else { return }
            self.window?.makeKeyAndOrderFront(nil)
            self.locate(url)
        }
    }

    @objc private func toggleTagFromMenu(_ sender: NSMenuItem) {
        guard let tagName = sender.representedObject as? String else { return }
        let selected = effectiveContextItems
        for item in selected {
            Tags.toggleTag(on: item.url, tag: tagName)
        }
        refresh()
    }

    func showTagPopover(for urls: [URL], screenRect: NSRect) {
        guard !urls.isEmpty else { return }
        tagPopover?.close()

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        let vc = TagPopoverViewController(targetURLs: urls)
        vc.onClose = { [weak popover] in
            popover?.close()
        }
        popover.contentViewController = vc
        self.tagPopover = popover

        var anchorRect: NSRect
        if let window = self.window {
            let windowRect = window.convertFromScreen(screenRect)
            anchorRect = self.convert(windowRect, from: nil)
        } else {
            anchorRect = NSRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1)
        }

        if !self.bounds.intersects(anchorRect) {
            anchorRect = NSRect(x: self.bounds.midX, y: self.bounds.midY, width: 1, height: 1)
        }

        popover.show(relativeTo: anchorRect, of: self, preferredEdge: .maxY)
    }
}

extension Notification.Name {
    static let openInOtherPane = Notification.Name("MapleOpenInOtherPane")
    static let locateInOtherPane = Notification.Name("MapleLocateInOtherPane")
}
