import AppKit

/// 独立「Maple 空间清理」窗口控制器：
/// - 顶部无边框大号胶囊范围切换轨道（当前目录 · 主目录 · 全盘），打开不自动开扫，点击即进入全局防误触毛玻璃扫描遮罩
/// - 智能冷热清理规则：近期活跃热缓存保留加速不默认勾选，核心聚焦已卸载残留、崩溃报告、超 30 天冷缓存、久未使用独立软件与陈年大文件
/// - 左侧全树形 `NSOutlineView`（7 大分类 × 20+ 子维度，支持拖拽宽度、悬停全文、右键直接清理任意分类/子节点）
final class CleanerWindowController: NSObject, NSWindowDelegate, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {

    static let shared = CleanerWindowController()

    private final class SidebarNode: NSObject {
        enum Kind: Equatable {
            case category(Int)
            case subGroup(categoryIndex: Int, groupID: String)
        }
        let kind: Kind
        init(_ kind: Kind) { self.kind = kind }
    }

    private enum DetailRow {
        case duplicateGroupCollection(catIdx: Int, groupID: Int, itemIndices: [Int], isExpanded: Bool, isCaution: Bool)
        case subSectionHeader(catIdx: Int, title: String, itemIndices: [Int], totalSize: Int64, accent: NSColor, symbol: String, appBundlePath: String?)
        case item(catIdx: Int, itemIdx: Int)
    }

    private enum CleanerDetailFilter: String {
        case recommended
        case safeOnly
        case rebuildable
        case review
        case protectedHidden
        case all
    }

    private enum ScopeButtonSlot {
        case currentFolder
        case home
        case fullDisk
    }

    private var window: NSWindow?
    private var onLocateInMaple: ((URL) -> Void)?

    private var initialFolderURL: URL = FileManager.default.homeDirectoryForCurrentUser
    private var activeScopeSlot: ScopeButtonSlot?
    private var activeScope: CleanerScanScope?
    private var hasScannedOnce = false

    private var results: [CleanerCategoryResult] = []
    private var cachedSubGroupsByCat: [Int: [CleanerSubGroup]] = [:]
    private var sidebarCategoryNodes: [SidebarNode] = []
    private var sidebarSubNodesByCat: [Int: [SidebarNode]] = [:]
    private var selectedNodeKind: SidebarNode.Kind = .category(0)
    private var activeDetailFilter: CleanerDetailFilter = .recommended
    private var expandedDuplicateGroupIDs = Set<Int>()
    private var detailRows: [DetailRow] = []

    private var scanToken: CleanerCancellationToken?
    private var scanStartTime: CFAbsoluteTime = 0
    private var liveFoundBytes: Int64 = 0
    private var lastScanDuration: TimeInterval?
    private var elapsedTimer: Timer?
    private var isScanning = false
    private var isCleaning = false
    private var activePeersPopover: NSPopover?
    private let notifications = NotificationBag()

    private var sidebarWidthConstraint: NSLayoutConstraint?
    private var sidebarWidthAtDragStart: CGFloat = 278
    private static let defaultSidebarWidth: CGFloat = 278
    private static let minSidebarWidth: CGFloat = 220
    private static let maxSidebarWidth: CGFloat = 410
    private static let sidebarWidthPrefKey = "MapleCleanerSidebarWidth"

    // MARK: - 顶部模式切换与应用卸载视图
    private let modeSegment = CleanerModeSegmentView(items: [
        ("空间扫描".localized, "sparkles"),
        ("应用卸载".localized, "app.badge")
    ])
    private let spaceScanContainer = NSView()
    private let uninstallerView = CleanerUninstallerView()

    // MARK: - UI 控件（统一无边框现代胶囊语言）
    private let heroTitleLabel = NSTextField(labelWithString: "")
    private let elapsedBadge = CleanerPillBadge()
    private let heroSubtitleLabel = NSTextField(labelWithString: "")
    private let currentFolderButton = CleanerScopeActionButton(title: "当前目录".localized, symbolName: "folder.fill")
    private let homeButton = CleanerScopeActionButton(title: "主目录".localized, symbolName: "house.fill")
    private let fullDiskButton = CleanerScopeActionButton(title: "全盘".localized, symbolName: "internaldrive.fill")
    private let storageBar = CleanerStorageBarView()
    private let cleanProgressBar = NSProgressIndicator()

    private let sidebarOutline = NSOutlineView()
    private let sidebarContextMenu = NSMenu()
    private var contextMenuTargetKind: SidebarNode.Kind?

    private let detailHeaderTitle = NSTextField(labelWithString: "")
    private let detailHeaderSubtitle = NSTextField(labelWithString: "")
    private let detailFilterBar = CleanerFilterBarView()
    private var detailFilterHeightConstraint: NSLayoutConstraint?
    private let smartActionButton = CleanerPillButton(title: "一键保留 1 份并清理".localized, style: .primary, height: 26, horizontalPadding: 11, fontSize: 11.5)
    private let toggleAllButton = CleanerPillButton(title: "全选".localized, style: .soft, height: 26, horizontalPadding: 11, fontSize: 11.5)
    private let permissionButton = CleanerPillButton(title: "打开系统设置".localized, style: .soft, height: 26, horizontalPadding: 11, fontSize: 11.5)
    private let detailTable = NSTableView()
    private let detailEmptyLabel = NSTextField(labelWithString: "")

    private let idleOverlay = CleanerIdleOverlayView()
    private let scanningOverlay = CleanerScanningOverlayView()

    private let footerSummaryLabel = NSTextField(labelWithString: "")
    private let clearMapleCacheButton = CleanerPillButton(title: "清除 Maple 缓存".localized, style: .ghost, height: 28, horizontalPadding: 10, fontSize: 11.5)
    private let permanentDeleteButton = CleanerPillButton(title: "彻底删除…".localized, style: .destructive, height: 32, horizontalPadding: 15, fontSize: 12.5)
    private let trashCleanButton = CleanerPillButton(title: "移到废纸篓".localized, style: .primary, height: 32, horizontalPadding: 18, fontSize: 12.5)

    private override init() {
        super.init()
        notifications.observe(name: .languageDidChange) { [weak self] _ in
            self?.applyLocalizedStaticStrings()
        }
    }

    private func applyLocalizedStaticStrings() {
        guard let win = window else { return }
        win.title = "空间清理".localized
        modeSegment.updateTitles(["空间扫描".localized, "应用卸载".localized])
        idleOverlay.refreshLocalizedStrings()
        scanningOverlay.refreshLocalizedStrings()
        updateScopeButtonLabels()
        smartActionButton.title = "一键保留 1 份并清理".localized
        permissionButton.title = "打开系统设置".localized
        clearMapleCacheButton.title = "清除 Maple 缓存".localized
        permanentDeleteButton.title = "彻底删除…".localized
        detailTable.menu = makeDetailContextMenu()
        uninstallerView.refreshLocalizedStrings()
        refreshAllUI()
    }

    func show(targetFolder: URL?, onLocateInMaple: @escaping (URL) -> Void) {
        self.onLocateInMaple = onLocateInMaple
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        var folder = (targetFolder ?? home).standardizedFileURL
        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir) || !isDir.boolValue {
            folder = home
        }
        self.initialFolderURL = folder

        if window == nil {
            buildWindow()
        }
        updateScopeButtonLabels()

        if !hasScannedOnce && !isScanning && !isCleaning {
            idleOverlay.isHidden = false
            refreshHeroAndFooter()
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - 窗口构建

    private func buildWindow() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 630),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "空间清理".localized
        win.minSize = NSSize(width: 780, height: 520)
        win.center()
        win.isReleasedWhenClosed = false
        win.delegate = self
        self.window = win

        let root = NSView()
        root.wantsLayer = true
        win.contentView = root

        // 0. 顶层双模式切换栏（空间扫描 | 应用卸载）
        let modeBar = NSView()
        modeBar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(modeBar)

        modeSegment.translatesAutoresizingMaskIntoConstraints = false
        modeSegment.onSelect = { [weak self] idx in
            guard let self else { return }
            let showUninstaller = (idx == 1)
            self.spaceScanContainer.isHidden = showUninstaller
            self.uninstallerView.isHidden = !showUninstaller
            if showUninstaller {
                self.uninstallerView.ensureLoaded()
            }
        }
        modeBar.addSubview(modeSegment)

        let modeDivider = Theme.hairlineView()
        root.addSubview(modeDivider)

        spaceScanContainer.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(spaceScanContainer)

        uninstallerView.translatesAutoresizingMaskIntoConstraints = false
        uninstallerView.isHidden = true
        uninstallerView.hostWindowProvider = { [weak self] in self?.window }
        uninstallerView.onLocateInMaple = { [weak self] url in self?.onLocateInMaple?(url) }
        root.addSubview(uninstallerView)

        NSLayoutConstraint.activate([
            modeBar.topAnchor.constraint(equalTo: root.topAnchor),
            modeBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            modeBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            modeBar.heightAnchor.constraint(equalToConstant: 44),

            modeSegment.centerXAnchor.constraint(equalTo: modeBar.centerXAnchor),
            modeSegment.centerYAnchor.constraint(equalTo: modeBar.centerYAnchor),

            modeDivider.topAnchor.constraint(equalTo: modeBar.bottomAnchor),
            modeDivider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            modeDivider.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            modeDivider.heightAnchor.constraint(equalToConstant: 1),

            spaceScanContainer.topAnchor.constraint(equalTo: modeDivider.bottomAnchor),
            spaceScanContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            spaceScanContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            spaceScanContainer.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            uninstallerView.topAnchor.constraint(equalTo: modeDivider.bottomAnchor),
            uninstallerView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            uninstallerView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            uninstallerView.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])

        // 1. 顶部总览与无边框胶囊范围切换轨道
        let headerView = NSView()
        headerView.translatesAutoresizingMaskIntoConstraints = false
        spaceScanContainer.addSubview(headerView)

        let badgeView = NSBox()
        badgeView.translatesAutoresizingMaskIntoConstraints = false
        badgeView.boxType = .custom
        badgeView.borderWidth = 0
        badgeView.cornerRadius = 11
        badgeView.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.14)
        badgeView.contentViewMargins = .zero
        headerView.addSubview(badgeView)

        let broomView = NSImageView()
        broomView.translatesAutoresizingMaskIntoConstraints = false
        broomView.image = Theme.broomImage(size: 22)
        broomView.contentTintColor = .controlAccentColor
        (badgeView.contentView ?? badgeView).addSubview(broomView)

        heroTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        heroTitleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        heroTitleLabel.textColor = .labelColor
        heroTitleLabel.lineBreakMode = .byTruncatingTail
        heroTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        heroTitleLabel.setContentHuggingPriority(.required, for: .horizontal)
        headerView.addSubview(heroTitleLabel)

        elapsedBadge.translatesAutoresizingMaskIntoConstraints = false
        elapsedBadge.isHidden = true
        elapsedBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
        headerView.addSubview(elapsedBadge)

        heroSubtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        heroSubtitleLabel.font = .systemFont(ofSize: 11.5)
        heroSubtitleLabel.textColor = .secondaryLabelColor
        heroSubtitleLabel.lineBreakMode = .byTruncatingMiddle
        heroSubtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        headerView.addSubview(heroSubtitleLabel)

        // 无边框统一浅底胶囊轨道（容纳 当前目录 · 主目录 · 全盘）
        let scopeTrack = NSBox()
        scopeTrack.translatesAutoresizingMaskIntoConstraints = false
        scopeTrack.boxType = .custom
        scopeTrack.borderWidth = 0
        scopeTrack.cornerRadius = 11.5
        scopeTrack.fillColor = NSColor.labelColor.withAlphaComponent(0.055)
        scopeTrack.contentViewMargins = .zero
        headerView.addSubview(scopeTrack)

        currentFolderButton.translatesAutoresizingMaskIntoConstraints = false
        currentFolderButton.onClick = { [weak self] in
            guard let self else { return }
            self.startScan(slot: .currentFolder, scope: .currentFolder(self.initialFolderURL))
        }
        currentFolderButton.onPickFolder = { [weak self] in
            self?.chooseCurrentFolderAndScan()
        }

        homeButton.translatesAutoresizingMaskIntoConstraints = false
        homeButton.onClick = { [weak self] in
            self?.startScan(slot: .home, scope: .home)
        }

        fullDiskButton.translatesAutoresizingMaskIntoConstraints = false
        fullDiskButton.onClick = { [weak self] in
            self?.startScan(slot: .fullDisk, scope: .fullDisk)
        }

        let scopeStack = NSStackView(views: [currentFolderButton, homeButton, fullDiskButton])
        scopeStack.translatesAutoresizingMaskIntoConstraints = false
        scopeStack.orientation = .horizontal
        scopeStack.alignment = .centerY
        scopeStack.spacing = 4
        scopeStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        (scopeTrack.contentView ?? scopeTrack).addSubview(scopeStack)

        storageBar.translatesAutoresizingMaskIntoConstraints = false
        storageBar.onSelectCategory = { [weak self] category in
            self?.selectCategoryInSidebar(category)
        }
        headerView.addSubview(storageBar)

        cleanProgressBar.translatesAutoresizingMaskIntoConstraints = false
        cleanProgressBar.style = .bar
        cleanProgressBar.isIndeterminate = false
        cleanProgressBar.minValue = 0
        cleanProgressBar.maxValue = 1
        cleanProgressBar.controlSize = .small
        cleanProgressBar.isHidden = true
        spaceScanContainer.addSubview(cleanProgressBar)

        let topDivider = Theme.hairlineView()
        spaceScanContainer.addSubview(topDivider)

        // 2. 主体左右可拖拽双栏
        let bodyView = NSView()
        bodyView.translatesAutoresizingMaskIntoConstraints = false
        spaceScanContainer.addSubview(bodyView)

        let sidebarBg = NSVisualEffectView()
        sidebarBg.translatesAutoresizingMaskIntoConstraints = false
        sidebarBg.material = .sidebar
        sidebarBg.blendingMode = .withinWindow
        sidebarBg.state = .followsWindowActiveState
        bodyView.addSubview(sidebarBg)

        let catScroll = OverlayScrollView()
        catScroll.translatesAutoresizingMaskIntoConstraints = false
        catScroll.drawsBackground = false
        catScroll.borderType = .noBorder
        catScroll.hasVerticalScroller = true
        catScroll.autohidesScrollers = true

        let catCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("cat"))
        catCol.resizingMask = .autoresizingMask
        sidebarOutline.addTableColumn(catCol)
        sidebarOutline.outlineTableColumn = catCol
        sidebarOutline.headerView = nil
        sidebarOutline.backgroundColor = .clear
        sidebarOutline.rowHeight = 44
        sidebarOutline.intercellSpacing = NSSize(width: 0, height: 2)
        sidebarOutline.indentationPerLevel = 14
        sidebarOutline.style = .sourceList
        sidebarOutline.wantsLayer = true
        sidebarOutline.dataSource = self
        sidebarOutline.delegate = self
        sidebarContextMenu.delegate = self
        sidebarOutline.menu = sidebarContextMenu
        catScroll.documentView = sidebarOutline
        sidebarBg.addSubview(catScroll)

        let midDivider = Theme.hairlineView()
        bodyView.addSubview(midDivider)

        let detailArea = NSView()
        detailArea.translatesAutoresizingMaskIntoConstraints = false
        bodyView.addSubview(detailArea)

        let splitter = SplitterView()
        splitter.axis = .vertical
        splitter.translatesAutoresizingMaskIntoConstraints = false
        splitter.onDragBegan = { [weak self] in
            guard let self, let constraint = self.sidebarWidthConstraint else { return }
            self.sidebarWidthAtDragStart = constraint.constant
        }
        splitter.onDrag = { [weak self] delta in
            guard let self, let constraint = self.sidebarWidthConstraint else { return }
            constraint.constant = min(max(self.sidebarWidthAtDragStart + delta, Self.minSidebarWidth), Self.maxSidebarWidth)
        }
        splitter.onDragEnd = { [weak self] in
            guard let constraint = self?.sidebarWidthConstraint else { return }
            UserDefaults.standard.set(Double(constraint.constant), forKey: Self.sidebarWidthPrefKey)
        }
        bodyView.addSubview(splitter)

        // 右侧子标题栏
        let detailTop = NSView()
        detailTop.translatesAutoresizingMaskIntoConstraints = false
        detailArea.addSubview(detailTop)

        detailHeaderTitle.translatesAutoresizingMaskIntoConstraints = false
        detailHeaderTitle.font = .systemFont(ofSize: 14, weight: .semibold)
        detailHeaderTitle.textColor = .labelColor
        detailHeaderTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailTop.addSubview(detailHeaderTitle)

        detailHeaderSubtitle.translatesAutoresizingMaskIntoConstraints = false
        detailHeaderSubtitle.font = .systemFont(ofSize: 11.5)
        detailHeaderSubtitle.textColor = .secondaryLabelColor
        detailHeaderSubtitle.lineBreakMode = .byTruncatingTail
        detailHeaderSubtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailTop.addSubview(detailHeaderSubtitle)

        smartActionButton.translatesAutoresizingMaskIntoConstraints = false
        smartActionButton.isHidden = true
        smartActionButton.onClick = { [weak self] in self?.oneClickDeduplicateVisibleClicked() }

        toggleAllButton.translatesAutoresizingMaskIntoConstraints = false
        toggleAllButton.onClick = { [weak self] in self?.toggleAllInCurrentSelection() }

        permissionButton.translatesAutoresizingMaskIntoConstraints = false
        permissionButton.isHidden = true
        permissionButton.onClick = { [weak self] in self?.openFullDiskAccessSettings() }

        let detailActionStack = NSStackView(views: [smartActionButton, toggleAllButton, permissionButton])
        detailActionStack.translatesAutoresizingMaskIntoConstraints = false
        detailActionStack.orientation = .horizontal
        detailActionStack.alignment = .centerY
        detailActionStack.spacing = 8
        detailTop.addSubview(detailActionStack)

        detailFilterBar.translatesAutoresizingMaskIntoConstraints = false
        detailFilterBar.onSelect = { [weak self] id in
            guard let self, let filter = CleanerDetailFilter(rawValue: id) else { return }
            self.activeDetailFilter = filter
            self.refreshDetailPanel()
            self.refreshHeroAndFooter()
        }
        detailArea.addSubview(detailFilterBar)

        let detailDivider = Theme.hairlineView()
        detailArea.addSubview(detailDivider)

        let detailScroll = OverlayScrollView()
        detailScroll.translatesAutoresizingMaskIntoConstraints = false
        detailScroll.drawsBackground = true
        detailScroll.backgroundColor = .controlBackgroundColor
        detailScroll.borderType = .noBorder
        detailScroll.hasVerticalScroller = true
        detailScroll.autohidesScrollers = true

        let detailCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item"))
        detailCol.resizingMask = .autoresizingMask
        detailTable.addTableColumn(detailCol)
        detailTable.headerView = nil
        detailTable.backgroundColor = .controlBackgroundColor
        detailTable.rowHeight = 46
        detailTable.intercellSpacing = NSSize(width: 0, height: 1)
        detailTable.usesAlternatingRowBackgroundColors = false
        detailTable.selectionHighlightStyle = .regular
        detailTable.wantsLayer = true
        detailTable.dataSource = self
        detailTable.delegate = self
        detailTable.doubleAction = #selector(detailTableDoubleClicked)
        detailTable.target = self
        detailTable.menu = makeDetailContextMenu()
        detailScroll.documentView = detailTable
        detailArea.addSubview(detailScroll)

        detailEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        detailEmptyLabel.font = .systemFont(ofSize: 12.5)
        detailEmptyLabel.textColor = .secondaryLabelColor
        detailEmptyLabel.alignment = .center
        detailEmptyLabel.maximumNumberOfLines = 3
        detailEmptyLabel.isHidden = true
        detailArea.addSubview(detailEmptyLabel)

        idleOverlay.translatesAutoresizingMaskIntoConstraints = false
        bodyView.addSubview(idleOverlay)

        scanningOverlay.translatesAutoresizingMaskIntoConstraints = false
        scanningOverlay.isHidden = true
        scanningOverlay.onCancel = { [weak self] in self?.cancelActiveScan() }
        bodyView.addSubview(scanningOverlay)

        // 3. 底部操作栏（统一无边框胶囊按钮）
        let bottomDivider = Theme.hairlineView()
        spaceScanContainer.addSubview(bottomDivider)

        let footerView = NSView()
        footerView.translatesAutoresizingMaskIntoConstraints = false
        spaceScanContainer.addSubview(footerView)

        footerSummaryLabel.translatesAutoresizingMaskIntoConstraints = false
        footerSummaryLabel.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        footerSummaryLabel.textColor = .labelColor
        footerSummaryLabel.lineBreakMode = .byTruncatingMiddle
        footerSummaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        footerView.addSubview(footerSummaryLabel)

        clearMapleCacheButton.translatesAutoresizingMaskIntoConstraints = false
        clearMapleCacheButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        clearMapleCacheButton.onClick = { [weak self] in self?.clearMapleOwnCacheClicked() }
        footerView.addSubview(clearMapleCacheButton)

        permanentDeleteButton.translatesAutoresizingMaskIntoConstraints = false
        permanentDeleteButton.onClick = { [weak self] in self?.permanentDeleteClicked() }
        footerView.addSubview(permanentDeleteButton)

        trashCleanButton.translatesAutoresizingMaskIntoConstraints = false
        trashCleanButton.onClick = { [weak self] in self?.trashCleanClicked() }
        footerView.addSubview(trashCleanButton)

        let savedWidth = UserDefaults.standard.double(forKey: Self.sidebarWidthPrefKey)
        let initialWidth: CGFloat = savedWidth >= Double(Self.minSidebarWidth) && savedWidth <= Double(Self.maxSidebarWidth)
            ? CGFloat(savedWidth)
            : Self.defaultSidebarWidth
        let widthConstraint = sidebarBg.widthAnchor.constraint(equalToConstant: initialWidth)
        sidebarWidthConstraint = widthConstraint

        let filterHeightConstraint = detailFilterBar.heightAnchor.constraint(equalToConstant: 0)
        detailFilterHeightConstraint = filterHeightConstraint

        NSLayoutConstraint.activate([
            headerView.topAnchor.constraint(equalTo: spaceScanContainer.topAnchor),
            headerView.leadingAnchor.constraint(equalTo: spaceScanContainer.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: spaceScanContainer.trailingAnchor),
            headerView.heightAnchor.constraint(equalToConstant: 108),

            badgeView.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 16),
            badgeView.topAnchor.constraint(equalTo: headerView.topAnchor, constant: 15),
            badgeView.widthAnchor.constraint(equalToConstant: 40),
            badgeView.heightAnchor.constraint(equalToConstant: 40),

            broomView.centerXAnchor.constraint(equalTo: badgeView.centerXAnchor),
            broomView.centerYAnchor.constraint(equalTo: badgeView.centerYAnchor),
            broomView.widthAnchor.constraint(equalToConstant: 22),
            broomView.heightAnchor.constraint(equalToConstant: 22),

            heroTitleLabel.leadingAnchor.constraint(equalTo: badgeView.trailingAnchor, constant: 12),
            heroTitleLabel.topAnchor.constraint(equalTo: headerView.topAnchor, constant: 15),

            elapsedBadge.leadingAnchor.constraint(equalTo: heroTitleLabel.trailingAnchor, constant: 8),
            elapsedBadge.centerYAnchor.constraint(equalTo: heroTitleLabel.centerYAnchor),
            elapsedBadge.trailingAnchor.constraint(lessThanOrEqualTo: scopeTrack.leadingAnchor, constant: -10),

            heroSubtitleLabel.leadingAnchor.constraint(equalTo: heroTitleLabel.leadingAnchor),
            heroSubtitleLabel.topAnchor.constraint(equalTo: heroTitleLabel.bottomAnchor, constant: 3),
            heroSubtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: scopeTrack.leadingAnchor, constant: -12),

            scopeTrack.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -16),
            scopeTrack.centerYAnchor.constraint(equalTo: badgeView.centerYAnchor),

            scopeStack.topAnchor.constraint(equalTo: scopeTrack.topAnchor, constant: 4),
            scopeStack.bottomAnchor.constraint(equalTo: scopeTrack.bottomAnchor, constant: -4),
            scopeStack.leadingAnchor.constraint(equalTo: scopeTrack.leadingAnchor, constant: 4),
            scopeStack.trailingAnchor.constraint(equalTo: scopeTrack.trailingAnchor, constant: -4),

            currentFolderButton.widthAnchor.constraint(lessThanOrEqualToConstant: 186),

            storageBar.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 16),
            storageBar.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -16),
            storageBar.bottomAnchor.constraint(equalTo: headerView.bottomAnchor, constant: -8),
            storageBar.heightAnchor.constraint(equalToConstant: 28),

            cleanProgressBar.topAnchor.constraint(equalTo: headerView.bottomAnchor, constant: -2),
            cleanProgressBar.leadingAnchor.constraint(equalTo: spaceScanContainer.leadingAnchor),
            cleanProgressBar.trailingAnchor.constraint(equalTo: spaceScanContainer.trailingAnchor),
            cleanProgressBar.heightAnchor.constraint(equalToConstant: 3),

            topDivider.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            topDivider.leadingAnchor.constraint(equalTo: spaceScanContainer.leadingAnchor),
            topDivider.trailingAnchor.constraint(equalTo: spaceScanContainer.trailingAnchor),
            topDivider.heightAnchor.constraint(equalToConstant: 1),

            bodyView.topAnchor.constraint(equalTo: topDivider.bottomAnchor),
            bodyView.leadingAnchor.constraint(equalTo: spaceScanContainer.leadingAnchor),
            bodyView.trailingAnchor.constraint(equalTo: spaceScanContainer.trailingAnchor),
            bodyView.bottomAnchor.constraint(equalTo: bottomDivider.topAnchor),

            sidebarBg.topAnchor.constraint(equalTo: bodyView.topAnchor),
            sidebarBg.leadingAnchor.constraint(equalTo: bodyView.leadingAnchor),
            sidebarBg.bottomAnchor.constraint(equalTo: bodyView.bottomAnchor),
            widthConstraint,

            catScroll.topAnchor.constraint(equalTo: sidebarBg.topAnchor, constant: 6),
            catScroll.leadingAnchor.constraint(equalTo: sidebarBg.leadingAnchor),
            catScroll.trailingAnchor.constraint(equalTo: sidebarBg.trailingAnchor),
            catScroll.bottomAnchor.constraint(equalTo: sidebarBg.bottomAnchor, constant: -6),

            midDivider.topAnchor.constraint(equalTo: bodyView.topAnchor),
            midDivider.bottomAnchor.constraint(equalTo: bodyView.bottomAnchor),
            midDivider.leadingAnchor.constraint(equalTo: sidebarBg.trailingAnchor),
            midDivider.widthAnchor.constraint(equalToConstant: 1),

            splitter.centerXAnchor.constraint(equalTo: midDivider.centerXAnchor),
            splitter.topAnchor.constraint(equalTo: bodyView.topAnchor),
            splitter.bottomAnchor.constraint(equalTo: bodyView.bottomAnchor),
            splitter.widthAnchor.constraint(equalToConstant: 7),

            detailArea.topAnchor.constraint(equalTo: bodyView.topAnchor),
            detailArea.leadingAnchor.constraint(equalTo: midDivider.trailingAnchor),
            detailArea.trailingAnchor.constraint(equalTo: bodyView.trailingAnchor),
            detailArea.bottomAnchor.constraint(equalTo: bodyView.bottomAnchor),

            detailTop.topAnchor.constraint(equalTo: detailArea.topAnchor),
            detailTop.leadingAnchor.constraint(equalTo: detailArea.leadingAnchor),
            detailTop.trailingAnchor.constraint(equalTo: detailArea.trailingAnchor),
            detailTop.heightAnchor.constraint(equalToConstant: 56),

            detailHeaderTitle.leadingAnchor.constraint(equalTo: detailTop.leadingAnchor, constant: 16),
            detailHeaderTitle.topAnchor.constraint(equalTo: detailTop.topAnchor, constant: 9),
            detailHeaderTitle.trailingAnchor.constraint(lessThanOrEqualTo: detailActionStack.leadingAnchor, constant: -10),

            detailHeaderSubtitle.leadingAnchor.constraint(equalTo: detailHeaderTitle.leadingAnchor),
            detailHeaderSubtitle.topAnchor.constraint(equalTo: detailHeaderTitle.bottomAnchor, constant: 3),
            detailHeaderSubtitle.trailingAnchor.constraint(lessThanOrEqualTo: detailActionStack.leadingAnchor, constant: -10),

            detailActionStack.trailingAnchor.constraint(equalTo: detailTop.trailingAnchor, constant: -14),
            detailActionStack.centerYAnchor.constraint(equalTo: detailTop.centerYAnchor),

            detailFilterBar.topAnchor.constraint(equalTo: detailTop.bottomAnchor),
            detailFilterBar.leadingAnchor.constraint(equalTo: detailArea.leadingAnchor),
            detailFilterBar.trailingAnchor.constraint(equalTo: detailArea.trailingAnchor),
            filterHeightConstraint,

            detailDivider.topAnchor.constraint(equalTo: detailFilterBar.bottomAnchor),
            detailDivider.leadingAnchor.constraint(equalTo: detailArea.leadingAnchor),
            detailDivider.trailingAnchor.constraint(equalTo: detailArea.trailingAnchor),
            detailDivider.heightAnchor.constraint(equalToConstant: 1),

            detailScroll.topAnchor.constraint(equalTo: detailDivider.bottomAnchor),
            detailScroll.leadingAnchor.constraint(equalTo: detailArea.leadingAnchor),
            detailScroll.trailingAnchor.constraint(equalTo: detailArea.trailingAnchor),
            detailScroll.bottomAnchor.constraint(equalTo: detailArea.bottomAnchor),

            detailEmptyLabel.centerXAnchor.constraint(equalTo: detailScroll.centerXAnchor),
            detailEmptyLabel.centerYAnchor.constraint(equalTo: detailScroll.centerYAnchor),
            detailEmptyLabel.widthAnchor.constraint(lessThanOrEqualTo: detailScroll.widthAnchor, constant: -48),

            idleOverlay.topAnchor.constraint(equalTo: bodyView.topAnchor),
            idleOverlay.leadingAnchor.constraint(equalTo: bodyView.leadingAnchor),
            idleOverlay.trailingAnchor.constraint(equalTo: bodyView.trailingAnchor),
            idleOverlay.bottomAnchor.constraint(equalTo: bodyView.bottomAnchor),

            scanningOverlay.topAnchor.constraint(equalTo: bodyView.topAnchor),
            scanningOverlay.leadingAnchor.constraint(equalTo: bodyView.leadingAnchor),
            scanningOverlay.trailingAnchor.constraint(equalTo: bodyView.trailingAnchor),
            scanningOverlay.bottomAnchor.constraint(equalTo: bodyView.bottomAnchor),

            bottomDivider.leadingAnchor.constraint(equalTo: spaceScanContainer.leadingAnchor),
            bottomDivider.trailingAnchor.constraint(equalTo: spaceScanContainer.trailingAnchor),
            bottomDivider.bottomAnchor.constraint(equalTo: footerView.topAnchor),
            bottomDivider.heightAnchor.constraint(equalToConstant: 1),

            footerView.leadingAnchor.constraint(equalTo: spaceScanContainer.leadingAnchor),
            footerView.trailingAnchor.constraint(equalTo: spaceScanContainer.trailingAnchor),
            footerView.bottomAnchor.constraint(equalTo: spaceScanContainer.bottomAnchor),
            footerView.heightAnchor.constraint(equalToConstant: 56),

            footerSummaryLabel.leadingAnchor.constraint(equalTo: footerView.leadingAnchor, constant: 16),
            footerSummaryLabel.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),

            clearMapleCacheButton.leadingAnchor.constraint(equalTo: footerSummaryLabel.trailingAnchor, constant: 12),
            clearMapleCacheButton.trailingAnchor.constraint(lessThanOrEqualTo: permanentDeleteButton.leadingAnchor, constant: -12),
            clearMapleCacheButton.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),

            trashCleanButton.trailingAnchor.constraint(equalTo: footerView.trailingAnchor, constant: -16),
            trashCleanButton.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),

            permanentDeleteButton.trailingAnchor.constraint(equalTo: trashCleanButton.leadingAnchor, constant: -10),
            permanentDeleteButton.centerYAnchor.constraint(equalTo: footerView.centerYAnchor)
        ])

        updateScopeButtonLabels()
        refreshHeroAndFooter()
    }

    private func updateScopeButtonLabels() {
        let folderName = initialFolderURL.lastPathComponent.isEmpty ? "/" : initialFolderURL.lastPathComponent
        let homeName = FileManager.default.homeDirectoryForCurrentUser.lastPathComponent

        currentFolderButton.update(title: "当前目录".localized, subtitle: folderName)
        currentFolderButton.toolTip = (initialFolderURL.path as NSString).abbreviatingWithTildeInPath

        homeButton.update(title: "主目录".localized, subtitle: homeName)
        homeButton.toolTip = FileManager.default.homeDirectoryForCurrentUser.path

        fullDiskButton.update(title: "全盘".localized, subtitle: "此 Mac".localized)
        fullDiskButton.toolTip = "扫描本机内置磁盘（主目录与系统缓存，跳过只读系统卷与外接盘）".localized

        currentFolderButton.isSelectedScope = (activeScopeSlot == .currentFolder)
        homeButton.isSelectedScope = (activeScopeSlot == .home)
        fullDiskButton.isSelectedScope = (activeScopeSlot == .fullDisk)
    }

    private func setInteractiveControlsLocked(_ locked: Bool) {
        let enabled = !locked
        currentFolderButton.isEnabled = enabled
        homeButton.isEnabled = enabled
        fullDiskButton.isEnabled = enabled
        clearMapleCacheButton.isEnabled = enabled
        if locked {
            trashCleanButton.isEnabled = false
            permanentDeleteButton.isEnabled = false
        }
    }

    // MARK: - 扫描、计时与防误触 Loading 控制

    private func startElapsedTimer() {
        elapsedTimer?.invalidate()
        scanStartTime = CFAbsoluteTimeGetCurrent()
        updateElapsedUI(seconds: 0, scanning: true)
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            guard let self, self.isScanning else { return }
            let elapsed = CFAbsoluteTimeGetCurrent() - self.scanStartTime
            self.updateElapsedUI(seconds: elapsed, scanning: true)
            self.scanningOverlay.updateElapsedOnly(foundBytes: self.liveFoundBytes, elapsedText: Self.formatDuration(elapsed))
        }
    }

    private func stopElapsedTimer(finalSeconds: TimeInterval?) {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        lastScanDuration = finalSeconds
        if let sec = finalSeconds {
            updateElapsedUI(seconds: sec, scanning: false)
        } else {
            elapsedBadge.isHidden = true
        }
    }

    private func updateElapsedUI(seconds: TimeInterval, scanning: Bool) {
        elapsedBadge.isHidden = false
        let formatted = Self.formatDuration(seconds)
        let text = scanning
            ? String(format: "已耗时 %@".localized, formatted)
            : String(format: "用时 %@".localized, formatted)
        elapsedBadge.configure(text: text, color: scanning ? .controlAccentColor : .secondaryLabelColor)
    }

    private static func formatDuration(_ seconds: TimeInterval) -> String {
        if seconds < 1.0 {
            return String(format: "%.2f s", max(0.01, seconds))
        } else if seconds < 60.0 {
            return String(format: "%.1f s", seconds)
        } else {
            let mins = Int(seconds) / 60
            let rem = Int(seconds) % 60
            return "\(mins)m \(rem)s"
        }
    }

    private func chooseCurrentFolderAndScan() {
        guard !isScanning && !isCleaning, let win = window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = initialFolderURL
        panel.prompt = "扫描此文件夹".localized
        panel.beginSheetModal(for: win) { [weak self] resp in
            guard let self, resp == .OK, let url = panel.url?.standardizedFileURL else { return }
            self.initialFolderURL = url
            self.updateScopeButtonLabels()
            self.startScan(slot: .currentFolder, scope: .currentFolder(url))
        }
    }

    private func startScan(slot: ScopeButtonSlot, scope: CleanerScanScope) {
        guard !isScanning && !isCleaning else { return }
        activePeersPopover?.close()
        activeScopeSlot = slot
        activeScope = scope
        updateScopeButtonLabels()

        scanToken?.cancel()
        let token = CleanerCancellationToken()
        scanToken = token
        isScanning = true
        liveFoundBytes = 0
        lastScanDuration = nil

        idleOverlay.isHidden = true
        setInteractiveControlsLocked(true)
        storageBar.update(segments: [])
        heroTitleLabel.stringValue = "正在分析空间占用…".localized
        heroSubtitleLabel.stringValue = scope.displayDescription
        footerSummaryLabel.stringValue = "正在扫描，请稍候…".localized

        scanningOverlay.showLoading(scopeTitle: scope.displayDescription)
        startElapsedTimer()

        CleanerEngine.shared.scan(
            scope: scope,
            token: token,
            onProgress: { [weak self] prog in
                guard let self, self.scanToken === token else { return }
                self.liveFoundBytes = prog.accumulatedBytes
                let elapsedStr = Self.formatDuration(prog.elapsedSeconds)
                self.scanningOverlay.updateProgress(
                    fraction: prog.fraction,
                    category: prog.currentCategoryTitle,
                    path: prog.currentPath,
                    foundBytes: prog.accumulatedBytes,
                    elapsedText: elapsedStr
                )
            },
            onComplete: { [weak self] report in
                guard let self, self.scanToken === token else { return }
                self.isScanning = false
                self.hasScannedOnce = true
                self.results = report.results
                self.expandedDuplicateGroupIDs.removeAll()
                self.stopElapsedTimer(finalSeconds: report.elapsedSeconds)
                self.scanningOverlay.hideLoading()
                self.setInteractiveControlsLocked(false)

                if let firstNonEmpty = report.results.firstIndex(where: { !$0.items.isEmpty }) {
                    self.selectedNodeKind = .category(firstNonEmpty)
                } else {
                    self.selectedNodeKind = .category(0)
                }

                self.rebuildSidebarNodes()
                self.resetDetailFilterForCurrentNode()
                self.sidebarOutline.reloadData()
                for node in self.sidebarCategoryNodes {
                    if case let .category(idx) = node.kind,
                       self.results.indices.contains(idx),
                       self.results[idx].category.expandByDefault,
                       !(self.sidebarSubNodesByCat[idx]?.isEmpty ?? true) {
                        self.sidebarOutline.expandItem(node)
                    }
                }
                self.syncSidebarSelection()
                self.refreshDetailPanel()
                self.refreshHeroAndFooter()
                self.refreshStorageBar()
            }
        )
    }

    private func cancelActiveScan() {
        guard isScanning else { return }
        scanToken?.cancel()
        scanToken = nil
        isScanning = false
        stopElapsedTimer(finalSeconds: hasScannedOnce ? lastScanDuration : nil)
        scanningOverlay.hideLoading()
        setInteractiveControlsLocked(false)
        if !hasScannedOnce {
            activeScopeSlot = nil
            activeScope = nil
            updateScopeButtonLabels()
            idleOverlay.isHidden = false
            refreshHeroAndFooter()
        } else {
            refreshAllUI()
        }
    }

    // MARK: - 侧边栏与明细状态同步

    private func rebuildSidebarNodes() {
        sidebarCategoryNodes = results.indices.map { SidebarNode(.category($0)) }
        cachedSubGroupsByCat.removeAll(keepingCapacity: true)
        sidebarSubNodesByCat.removeAll(keepingCapacity: true)

        for idx in results.indices {
            let subs = results[idx].subGroups()
            if !subs.isEmpty {
                cachedSubGroupsByCat[idx] = subs
                sidebarSubNodesByCat[idx] = subs.map { SidebarNode(.subGroup(categoryIndex: idx, groupID: $0.id)) }
            }
        }

        if case let .subGroup(catIdx, gid) = selectedNodeKind {
            if !(cachedSubGroupsByCat[catIdx]?.contains(where: { $0.id == gid }) ?? false) {
                selectedNodeKind = .category(min(catIdx, max(0, results.count - 1)))
            }
        } else if case let .category(catIdx) = selectedNodeKind, !results.indices.contains(catIdx) {
            selectedNodeKind = .category(0)
        }
    }

    private func reloadSidebarPreservingExpansion() {
        var expandedCatIndices = Set<Int>()
        for node in sidebarCategoryNodes {
            if case let .category(idx) = node.kind, sidebarOutline.isItemExpanded(node) {
                expandedCatIndices.insert(idx)
            }
        }

        rebuildSidebarNodes()
        sidebarOutline.reloadData()

        for node in sidebarCategoryNodes {
            if case let .category(idx) = node.kind,
               expandedCatIndices.contains(idx),
               !(sidebarSubNodesByCat[idx]?.isEmpty ?? true) {
                sidebarOutline.expandItem(node)
            }
        }
        syncSidebarSelection()
    }

    private func syncSidebarSelection() {
        let targetNode: SidebarNode?
        switch selectedNodeKind {
        case .category(let idx):
            targetNode = sidebarCategoryNodes.first { $0.kind == .category(idx) }
        case .subGroup(let catIdx, let gid):
            targetNode = sidebarSubNodesByCat[catIdx]?.first { $0.kind == .subGroup(categoryIndex: catIdx, groupID: gid) }
        }
        if let node = targetNode {
            let row = sidebarOutline.row(forItem: node)
            if row >= 0 {
                sidebarOutline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                sidebarOutline.scrollRowToVisible(row)
            }
        }
    }

    private func selectCategoryInSidebar(_ category: CleanerCategory) {
        guard let idx = results.firstIndex(where: { $0.category == category }) else { return }
        selectedNodeKind = .category(idx)
        resetDetailFilterForCurrentNode()
        syncSidebarSelection()
        refreshDetailPanel()
        refreshHeroAndFooter()
    }

    private func refreshAllUI() {
        reloadSidebarPreservingExpansion()
        refreshDetailPanel()
        refreshHeroAndFooter()
        refreshStorageBar()
    }

    private func refreshStorageBar() {
        let segs: [CleanerStorageBarView.Segment] = results.compactMap { res in
            guard res.totalSize > 0 else { return nil }
            return CleanerStorageBarView.Segment(
                category: res.category,
                title: res.category.title,
                bytes: res.totalSize,
                color: res.category.accentColor
            )
        }
        storageBar.update(segments: segs)
    }

    private func refreshHeroAndFooter() {
        if !hasScannedOnce && !isScanning {
            heroTitleLabel.stringValue = "Maple 空间清理".localized
            heroSubtitleLabel.stringValue = "选择上方范围按钮开始全面空间分析".localized
            elapsedBadge.isHidden = true
            footerSummaryLabel.stringValue = "等待开始扫描".localized
            footerSummaryLabel.toolTip = nil
            trashCleanButton.isEnabled = false
            permanentDeleteButton.isEnabled = false
            clearMapleCacheButton.isEnabled = !isCleaning
            return
        }

        var uniqueFoundSizes: [String: Int64] = [:]
        for res in results {
            for item in res.items {
                let key = item.url.standardizedFileURL.path
                uniqueFoundSizes[key] = max(uniqueFoundSizes[key] ?? 0, max(0, item.size))
            }
        }
        let totalFoundBytes = uniqueFoundSizes.values.reduce(Int64(0), +)
        let current = currentNodeSelectionInfo()
        let selected = current.items
        let selectedBytes = selected.reduce(Int64(0)) { $0 + max(0, $1.size) }
        let selectedCount = selected.count

        if !isScanning && !isCleaning {
            if totalFoundBytes > 0 {
                heroTitleLabel.stringValue = String(format: "发现可审阅空间 %@".localized, Format.bytes(totalFoundBytes))
            } else {
                heroTitleLabel.stringValue = "非常干净，暂未发现可清理项目".localized
            }
            let scopeText = activeScope?.displayDescription ?? ""
            heroSubtitleLabel.stringValue = String(format: "扫描范围：%@ · 活跃热缓存默认保留，仅勾选无影响闲置项".localized, scopeText)
            if let sec = lastScanDuration {
                updateElapsedUI(seconds: sec, scanning: false)
            }
        }

        if selectedCount > 0 {
            footerSummaryLabel.stringValue = current.label.isEmpty
                ? String(format: "已选 %d 项 · 共 %@".localized, selectedCount, Format.bytes(selectedBytes))
                : String(format: "当前「%@」已选 %d 项 · 共 %@".localized, current.label, selectedCount, Format.bytes(selectedBytes))
        } else if !current.label.isEmpty {
            footerSummaryLabel.stringValue = String(format: "当前「%@」未勾选项目".localized, current.label)
        } else {
            footerSummaryLabel.stringValue = "请勾选要清理的项目".localized
        }
        footerSummaryLabel.toolTip = footerSummaryLabel.stringValue

        let canClean = !isScanning && !isCleaning && selectedCount > 0
        trashCleanButton.isEnabled = canClean
        permanentDeleteButton.isEnabled = canClean
        clearMapleCacheButton.isEnabled = !isScanning && !isCleaning

        let allSelectedAreTrash = selected.allSatisfy { $0.category == .trash } && selectedCount > 0
        trashCleanButton.title = allSelectedAreTrash ? "清空所选废纸篓".localized : "移到废纸篓".localized
    }

    private static func isProtectedItem(_ item: CleanerItem) -> Bool {
        item.isActiveHotCache || item.safetyLevel == .caution
    }

    private func itemMatchesFilter(_ item: CleanerItem, filter: CleanerDetailFilter) -> Bool {
        switch filter {
        case .recommended:     return !Self.isProtectedItem(item)
        case .safeOnly:        return item.safetyLevel == .safe && !item.isActiveHotCache
        case .rebuildable:     return item.safetyLevel == .rebuildable && !item.isActiveHotCache
        case .review:          return item.safetyLevel == .review && !item.isActiveHotCache
        case .protectedHidden: return Self.isProtectedItem(item)
        case .all:             return true
        }
    }

    private func resetDetailFilterForCurrentNode() {
        guard let raw = currentRawVisibleIndices(), !raw.indices.isEmpty else {
            activeDetailFilter = .recommended
            return
        }
        let items = results[raw.catIdx].items
        let allProtected = raw.indices.allSatisfy { Self.isProtectedItem(items[$0]) }
        activeDetailFilter = allProtected ? .all : .recommended
    }

    private func currentRawVisibleIndices() -> (catIdx: Int, subGroup: CleanerSubGroup?, indices: [Int])? {
        switch selectedNodeKind {
        case .category(let catIdx):
            guard results.indices.contains(catIdx) else { return nil }
            return (catIdx, nil, Array(results[catIdx].items.indices))
        case .subGroup(let catIdx, let gid):
            guard results.indices.contains(catIdx),
                  let group = cachedSubGroupsByCat[catIdx]?.first(where: { $0.id == gid }) else { return nil }
            return (catIdx, group, group.itemIndices)
        }
    }

    private func filteredVisibleIndices() -> (catIdx: Int, subGroup: CleanerSubGroup?, allIndices: [Int], visibleIndices: [Int])? {
        guard let raw = currentRawVisibleIndices() else { return nil }
        let items = results[raw.catIdx].items
        var matchedDupGroups = Set<Int>()
        for idx in raw.indices {
            let item = items[idx]
            if let gid = item.duplicateGroupID, itemMatchesFilter(item, filter: activeDetailFilter) {
                matchedDupGroups.insert(gid)
            }
        }
        let filtered = raw.indices.filter { idx in
            let item = items[idx]
            if let gid = item.duplicateGroupID {
                return matchedDupGroups.contains(gid)
            }
            return itemMatchesFilter(item, filter: activeDetailFilter)
        }
        return (raw.catIdx, raw.subGroup, raw.indices, filtered)
    }

    private func updateDetailFilterBar(catIdx: Int, allIndices: [Int]) {
        guard !allIndices.isEmpty else {
            detailFilterHeightConstraint?.constant = 0
            detailFilterBar.isHidden = true
            return
        }
        let items = results[catIdx].items
        var safeCount = 0
        var rebuildCount = 0
        var reviewCount = 0
        var protectedCount = 0
        for idx in allIndices {
            let item = items[idx]
            if Self.isProtectedItem(item) {
                protectedCount += 1
            } else if item.safetyLevel == .safe {
                safeCount += 1
            } else if item.safetyLevel == .rebuildable {
                rebuildCount += 1
            } else {
                reviewCount += 1
            }
        }
        let actionableCount = safeCount + rebuildCount + reviewCount
        let distinctBuckets = [safeCount, rebuildCount, reviewCount, protectedCount].filter { $0 > 0 }.count
        guard protectedCount > 0 || distinctBuckets >= 2 else {
            detailFilterHeightConstraint?.constant = 0
            detailFilterBar.isHidden = true
            return
        }

        var options: [CleanerFilterBarView.FilterOption] = []
        if protectedCount > 0 {
            options.append(.init(
                id: CleanerDetailFilter.recommended.rawValue,
                title: "精简视图".localized,
                count: actionableCount,
                accent: .controlAccentColor,
                toolTip: "默认隐藏「建议保留 / 慎删」项，视图更清爽".localized
            ))
        }
        if safeCount > 0 {
            options.append(.init(id: CleanerDetailFilter.safeOnly.rawValue, title: "安全可清".localized, count: safeCount, accent: .systemGreen, toolTip: nil))
        }
        if rebuildCount > 0 {
            options.append(.init(id: CleanerDetailFilter.rebuildable.rawValue, title: "可重建".localized, count: rebuildCount, accent: .systemOrange, toolTip: nil))
        }
        if reviewCount > 0 {
            options.append(.init(id: CleanerDetailFilter.review.rawValue, title: "需核对".localized, count: reviewCount, accent: .secondaryLabelColor, toolTip: nil))
        }
        if protectedCount > 0 {
            options.append(.init(
                id: CleanerDetailFilter.protectedHidden.rawValue,
                title: "建议保留 / 慎删".localized,
                count: protectedCount,
                accent: .systemRed,
                toolTip: "近期活跃热缓存、代码仓库内文件、数据库与虚拟机数据".localized
            ))
        }
        options.append(.init(id: CleanerDetailFilter.all.rawValue, title: "全部".localized, count: allIndices.count, accent: .labelColor, toolTip: nil))

        if !options.contains(where: { $0.id == activeDetailFilter.rawValue }) {
            activeDetailFilter = protectedCount > 0 ? .recommended : .all
        }

        detailFilterBar.update(options: options, selectedID: activeDetailFilter.rawValue)
        detailFilterBar.isHidden = false
        detailFilterHeightConstraint?.constant = 34
    }

    private func appendDuplicateRows(catIdx: Int, itemIndices: [Int]) {
        let res = results[catIdx]
        var pos = 0
        while pos < itemIndices.count {
            let firstItemIdx = itemIndices[pos]
            let groupID = res.items[firstItemIdx].duplicateGroupID ?? 0
            var end = pos + 1
            while end < itemIndices.count && (res.items[itemIndices[end]].duplicateGroupID ?? 0) == groupID {
                end += 1
            }
            let groupIndices = Array(itemIndices[pos..<end])
            guard groupIndices.count >= 2 else {
                pos = end
                continue
            }
            let isExpanded = expandedDuplicateGroupIDs.contains(groupID)
            let isCaution = groupIndices.contains { res.items[$0].safetyLevel == .caution }
            detailRows.append(.duplicateGroupCollection(catIdx: catIdx, groupID: groupID, itemIndices: groupIndices, isExpanded: isExpanded, isCaution: isCaution))
            if isExpanded {
                for i in groupIndices {
                    detailRows.append(.item(catIdx: catIdx, itemIdx: i))
                }
            }
            pos = end
        }
    }

    private func rebuildDetailRows() {
        detailRows.removeAll(keepingCapacity: true)
        guard let visible = filteredVisibleIndices() else { return }
        let catIdx = visible.catIdx
        let res = results[catIdx]
        let visibleSet = Set(visible.visibleIndices)

        if let subGroup = visible.subGroup {
            let filteredSub = subGroup.itemIndices.filter { visibleSet.contains($0) }
            if res.category == .appData {
                var order: [String] = []
                var bySub: [String: [Int]] = [:]
                for idx in filteredSub {
                    let sub = res.items[idx].subGroupTitle ?? "其他文件".localized
                    if bySub[sub] == nil { order.append(sub) }
                    bySub[sub, default: []].append(idx)
                }
                order.sort { a, b in
                    let aSafe = (bySub[a]?.first.map { res.items[$0].safetyLevel == .safe } ?? false)
                    let bSafe = (bySub[b]?.first.map { res.items[$0].safetyLevel == .safe } ?? false)
                    if aSafe != bSafe { return aSafe }
                    let aSz = (bySub[a] ?? []).reduce(Int64(0)) { $0 + max(0, res.items[$1].size) }
                    let bSz = (bySub[b] ?? []).reduce(Int64(0)) { $0 + max(0, res.items[$1].size) }
                    return aSz > bSz
                }
                for sub in order {
                    let subIndices = (bySub[sub] ?? []).sorted { res.items[$0].size > res.items[$1].size }
                    let sz = subIndices.reduce(Int64(0)) { $0 + max(0, res.items[$1].size) }
                    let firstItem = subIndices.first.map { res.items[$0] }
                    let accent: NSColor
                    let sym: String
                    if firstItem?.isActiveHotCache == true {
                        accent = .systemBlue
                        sym = "bolt.fill"
                    } else if firstItem?.safetyLevel == .safe {
                        accent = .systemGreen
                        sym = "checkmark.shield"
                    } else {
                        accent = .systemOrange
                        sym = "folder.fill"
                    }
                    detailRows.append(.subSectionHeader(catIdx: catIdx, title: sub, itemIndices: subIndices, totalSize: sz, accent: accent, symbol: sym, appBundlePath: nil))
                    for i in subIndices { detailRows.append(.item(catIdx: catIdx, itemIdx: i)) }
                }
            } else if subGroup.isDuplicateGroup {
                appendDuplicateRows(catIdx: catIdx, itemIndices: filteredSub)
            } else {
                for i in filteredSub {
                    detailRows.append(.item(catIdx: catIdx, itemIdx: i))
                }
            }
        } else {
            if let groups = cachedSubGroupsByCat[catIdx], !groups.isEmpty {
                for group in groups {
                    let gFiltered = group.itemIndices.filter { visibleSet.contains($0) }
                    guard !gFiltered.isEmpty else { continue }
                    if group.isDuplicateGroup {
                        appendDuplicateRows(catIdx: catIdx, itemIndices: gFiltered)
                    } else {
                        let gSize = gFiltered.reduce(Int64(0)) { $0 + max(0, res.items[$1].size) }
                        let accent: NSColor = group.isOrphanedGroup ? .systemPurple : (group.id == CleanerSubGroupID.sysHotCaches ? .systemBlue : res.category.accentColor)
                        detailRows.append(.subSectionHeader(catIdx: catIdx, title: group.title, itemIndices: gFiltered, totalSize: gSize, accent: accent, symbol: group.symbolName, appBundlePath: group.bundlePath))
                        for i in gFiltered {
                            detailRows.append(.item(catIdx: catIdx, itemIdx: i))
                        }
                    }
                }
            } else {
                for i in visible.visibleIndices {
                    detailRows.append(.item(catIdx: catIdx, itemIdx: i))
                }
            }
        }
    }

    private func refreshDetailPanel() {
        guard let raw = currentRawVisibleIndices() else {
            detailRows = []
            detailFilterHeightConstraint?.constant = 0
            detailFilterBar.isHidden = true
            detailTable.reloadData()
            return
        }
        updateDetailFilterBar(catIdx: raw.catIdx, allIndices: raw.indices)
        guard let visible = filteredVisibleIndices() else { return }

        let res = results[visible.catIdx]
        let isDuplicatesSelected = (visible.subGroup?.isDuplicateGroup == true)
        let safeDupGroupsCount = Set(visible.visibleIndices.compactMap { idx -> Int? in
            let item = res.items[idx]
            guard item.treeGroupID == CleanerSubGroupID.ldDuplicates, item.safetyLevel != .caution else { return nil }
            return item.duplicateGroupID
        }).count

        if let sub = visible.subGroup {
            detailHeaderTitle.stringValue = sub.title
            let subtitle: String
            if sub.isDuplicateGroup {
                subtitle = "已折叠为重复合集 · 点击展开对比位置，默认保留最新 1 份，右上角可一键留 1 份并移走其余".localized
            } else if sub.id == CleanerSubGroupID.sysHotCaches {
                subtitle = "近 30 天内正在使用的活跃缓存：保留可加快软件启动与网页加载，默认不勾选".localized
            } else if res.category == .appData {
                subtitle = String(format: "共发现 %d 项 · 合计 %@（近期活跃热缓存默认保留，仅冷缓存默认勾选）".localized, sub.itemIndices.count, Format.bytes(sub.totalSize))
            } else {
                subtitle = String(format: "%@ · 共 %d 项 · 合计 %@".localized, res.category.title, sub.itemIndices.count, Format.bytes(sub.totalSize))
            }
            detailHeaderSubtitle.stringValue = subtitle
            detailHeaderSubtitle.toolTip = subtitle
        } else {
            detailHeaderTitle.stringValue = res.category.title
            detailHeaderSubtitle.stringValue = res.category.subtitle
            detailHeaderSubtitle.toolTip = res.category.subtitle
        }

        rebuildDetailRows()

        if let hint = res.permissionHint {
            permissionButton.isHidden = false
            toggleAllButton.isHidden = true
            smartActionButton.isHidden = true
            detailEmptyLabel.stringValue = hint
            detailEmptyLabel.isHidden = false
        } else {
            permissionButton.isHidden = true
            let hasVisible = !visible.visibleIndices.isEmpty
            smartActionButton.isHidden = !(hasVisible && safeDupGroupsCount > 0)

            if hasVisible {
                if isDuplicatesSelected {
                    let hasAnyChecked = visible.visibleIndices.contains { res.items[$0].isSelected }
                    toggleAllButton.isHidden = !hasAnyChecked
                    toggleAllButton.title = "取消全选".localized
                } else {
                    toggleAllButton.isHidden = false
                    let allChecked = visible.visibleIndices.allSatisfy { res.items[$0].isSelected }
                    toggleAllButton.title = allChecked ? "取消全选".localized : "全选".localized
                }
                detailEmptyLabel.isHidden = true
            } else if !visible.allIndices.isEmpty {
                toggleAllButton.isHidden = true
                detailEmptyLabel.stringValue = String(format: "当前分类下的 %d 项均属于「建议保留 / 慎删」项，已自动隐藏；可点击上方筛选标签查看".localized, visible.allIndices.count)
                detailEmptyLabel.isHidden = false
            } else {
                toggleAllButton.isHidden = true
                detailEmptyLabel.stringValue = isScanning
                    ? "正在扫描中…".localized
                    : "此分类下没有需要清理的项目".localized
                detailEmptyLabel.isHidden = false
            }
        }
        detailTable.reloadData()
    }

    /// 仅返回当前左侧选中节点且当前筛选下**可见**的已勾选项目，确保不会误操作被隐藏项
    private func currentNodeSelectionInfo() -> (label: String, items: [CleanerItem]) {
        let baseInfo = itemsInfo(for: selectedNodeKind)
        guard let visible = filteredVisibleIndices() else {
            return (baseInfo.label, [])
        }
        let res = results[visible.catIdx]
        let selectedVisible = visible.visibleIndices
            .map { res.items[$0] }
            .filter(\.isSelected)
        return (baseInfo.label, deduplicateItems(selectedVisible))
    }

    private func deduplicateItems(_ raw: [CleanerItem]) -> [CleanerItem] {
        var uniqueByPath: [String: CleanerItem] = [:]
        var orderedPaths: [String] = []
        for item in raw {
            let path = item.url.standardizedFileURL.path
            if let existing = uniqueByPath[path] {
                if item.category == .trash && existing.category != .trash {
                    uniqueByPath[path] = item
                }
            } else {
                uniqueByPath[path] = item
                orderedPaths.append(path)
            }
        }
        return orderedPaths.compactMap { uniqueByPath[$0] }
    }

    private func fullySelectedDuplicateGroups(in targets: [CleanerItem]) -> [Int] {
        guard let ldRes = results.first(where: { $0.category == .largeAndDuplicates }) else { return [] }
        let dupItems = ldRes.items.filter { $0.treeGroupID == CleanerSubGroupID.ldDuplicates }
        let targetPaths = Set(targets.map { $0.url.standardizedFileURL.path })
        let byGroup = Dictionary(grouping: dupItems, by: { $0.duplicateGroupID ?? 0 })
        var dangerGroups: [Int] = []
        for (gid, items) in byGroup where gid > 0 && items.count >= 2 {
            if items.allSatisfy({ targetPaths.contains($0.url.standardizedFileURL.path) }) {
                dangerGroups.append(gid)
            }
        }
        return dangerGroups.sorted()
    }

    // MARK: - 勾选与重复文件对照 Popover

    private func toggleAllInCurrentSelection() {
        guard let visible = filteredVisibleIndices(), !visible.visibleIndices.isEmpty else { return }
        let catIdx = visible.catIdx
        let isDupOnly = (visible.subGroup?.isDuplicateGroup == true)
        let targetState: Bool
        if isDupOnly {
            targetState = false
        } else {
            let allSelected = visible.visibleIndices.allSatisfy { results[catIdx].items[$0].isSelected }
            targetState = !allSelected
        }
        for i in visible.visibleIndices {
            if targetState && results[catIdx].items[i].treeGroupID == CleanerSubGroupID.ldDuplicates {
                results[catIdx].items[i].isSelected = !results[catIdx].items[i].isKeepRecommended
            } else {
                results[catIdx].items[i].isSelected = targetState
            }
        }
        refreshAllUI()
    }

    private func oneClickDeduplicateVisibleClicked() {
        guard let visible = filteredVisibleIndices() else { return }
        let catIdx = visible.catIdx
        let res = results[catIdx]
        let gids = Array(Set(visible.visibleIndices.compactMap { idx -> Int? in
            let item = res.items[idx]
            guard item.treeGroupID == CleanerSubGroupID.ldDuplicates else { return nil }
            return item.duplicateGroupID
        })).sorted()
        guard !gids.isEmpty else { return }
        showOneClickDeduplicateSheet(catIdx: catIdx, groupIDs: gids, allowCaution: false)
    }

    private func showOneClickDeduplicateSheet(catIdx: Int, groupIDs: [Int], allowCaution: Bool) {
        guard results.indices.contains(catIdx), let win = window else { return }
        let allItems = results[catIdx].items
        var groups: [(gid: Int, items: [CleanerItem], isCaution: Bool)] = []
        for gid in groupIDs {
            let groupItems = allItems.filter { $0.duplicateGroupID == gid }
            guard groupItems.count >= 2 else { continue }
            let isCaution = groupItems.contains { $0.safetyLevel == .caution }
            groups.append((gid, groupItems, isCaution))
        }
        guard !groups.isEmpty else { return }

        let activeGroups = allowCaution ? groups : groups.filter { !$0.isCaution }
        let skippedCautionCount = allowCaution ? 0 : groups.filter(\.isCaution).count
        guard !activeGroups.isEmpty else { return }

        let alert = NSAlert()
        let hasCautionTarget = activeGroups.contains(where: \.isCaution)
        alert.alertStyle = hasCautionTarget ? .warning : .informational
        alert.messageText = activeGroups.count == 1
            ? "一键保留 1 份并清理其余副本".localized
            : String(format: "一键去重 %d 组重复文件".localized, activeGroups.count)

        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 64))
        let strategyLabel = NSTextField(labelWithString: "保留策略：".localized)
        strategyLabel.frame = NSRect(x: 0, y: 38, width: 76, height: 20)
        strategyLabel.font = .systemFont(ofSize: 12, weight: .medium)
        accessory.addSubview(strategyLabel)

        let popup = NSPopUpButton(frame: NSRect(x: 74, y: 34, width: 256, height: 26), pullsDown: false)
        for strat in DuplicateKeepStrategy.allCases {
            popup.addItem(withTitle: strat.title)
        }
        popup.selectItem(at: 0)
        accessory.addSubview(popup)

        let summaryLabel = NSTextField(wrappingLabelWithString: "")
        summaryLabel.frame = NSRect(x: 0, y: 0, width: 340, height: 30)
        summaryLabel.font = .systemFont(ofSize: 11.5)
        summaryLabel.textColor = .secondaryLabelColor
        accessory.addSubview(summaryLabel)

        func computePlan(_ strategy: DuplicateKeepStrategy) -> (keepCount: Int, toTrash: [CleanerItem], trashBytes: Int64) {
            var toTrash: [CleanerItem] = []
            for g in activeGroups {
                let keepIdx = DuplicateKeepStrategy.preferredKeepIndex(in: g.items, strategy: strategy)
                for (i, item) in g.items.enumerated() where i != keepIdx {
                    toTrash.append(item)
                }
            }
            let bytes = toTrash.reduce(Int64(0)) { $0 + max(0, $1.size) }
            return (activeGroups.count, toTrash, bytes)
        }

        func refreshSummary() {
            let strat = DuplicateKeepStrategy(rawValue: popup.indexOfSelectedItem) ?? .newest
            let plan = computePlan(strat)
            var text = String(format: "将保留 %d 份文件，把其余 %d 份多余副本（共 %@）安全移到废纸篓（随时可恢复）。".localized, plan.keepCount, plan.toTrash.count, Format.bytes(plan.trashBytes))
            if skippedCautionCount > 0 {
                text += " " + String(format: "已自动跳过 %d 组高危文件。".localized, skippedCautionCount)
            } else if hasCautionTarget {
                text = "⚠️ 包含代码仓库/数据库/虚拟机文件，请确认后再移走！ ".localized + text
            }
            summaryLabel.stringValue = text
        }
        refreshSummary()

        // Hook popup selection change cleanly via associated helper
        final class PopupTarget: NSObject {
            let handler: () -> Void
            init(_ handler: @escaping () -> Void) { self.handler = handler }
            @objc func changed() { handler() }
        }
        let targetObj = PopupTarget(refreshSummary)
        popup.target = targetObj
        popup.action = #selector(PopupTarget.changed)

        alert.accessoryView = accessory
        alert.addButton(withTitle: "移到废纸篓".localized)
        alert.addButton(withTitle: "取消".localized)

        alert.beginSheetModal(for: win) { [weak self] resp in
            _ = targetObj
            guard let self, resp == .alertFirstButtonReturn else { return }
            let strat = DuplicateKeepStrategy(rawValue: popup.indexOfSelectedItem) ?? .newest
            let plan = computePlan(strat)
            guard !plan.toTrash.isEmpty else { return }
            self.performClean(items: plan.toTrash, mode: .trash)
        }
    }

    private func showDuplicatePeersPopover(catIdx: Int, groupID: Int, anchorView: NSView) {
        guard results.indices.contains(catIdx) else { return }
        activePeersPopover?.close()

        var peerEntries: [CleanerDuplicatePeersViewController.PeerEntry] = []
        var singleSize: Int64 = 0
        for (i, item) in results[catIdx].items.enumerated() where item.duplicateGroupID == groupID {
            singleSize = item.size
            peerEntries.append(CleanerDuplicatePeersViewController.PeerEntry(
                itemIndex: i,
                url: item.url,
                name: item.name,
                modified: item.modified,
                isKeepRecommended: item.isKeepRecommended,
                isSelected: item.isSelected
            ))
        }
        guard !peerEntries.isEmpty else { return }

        let vc = CleanerDuplicatePeersViewController(
            groupID: groupID,
            singleSize: singleSize,
            peers: peerEntries,
            onLocate: { [weak self] url in
                self?.activePeersPopover?.close()
                self?.onLocateInMaple?(url)
            },
            onMakeKeep: { [weak self] keepItemIndex in
                guard let self, self.results.indices.contains(catIdx) else { return }
                let hadSelectionInGroup = self.results[catIdx].items.contains { $0.duplicateGroupID == groupID && $0.isSelected }
                for i in self.results[catIdx].items.indices where self.results[catIdx].items[i].duplicateGroupID == groupID {
                    let isNewKeep = (i == keepItemIndex)
                    let old = self.results[catIdx].items[i]
                    let newSelected = isNewKeep ? false : (hadSelectionInGroup ? true : old.isSelected)
                    self.results[catIdx].items[i] = CleanerItem(
                        url: old.url,
                        name: old.name,
                        explanation: old.explanation,
                        size: old.size,
                        modified: old.modified,
                        category: old.category,
                        isDirectory: old.isDirectory,
                        safetyLevel: isNewKeep ? .safe : .review,
                        detailTag: isNewKeep ? "推荐保留".localized : "多余副本".localized,
                        appBundlePath: old.appBundlePath,
                        isOrphanedApp: old.isOrphanedApp,
                        isActiveHotCache: old.isActiveHotCache,
                        treeGroupID: old.treeGroupID,
                        treeGroupTitle: old.treeGroupTitle,
                        treeGroupSymbol: old.treeGroupSymbol,
                        treeGroupSortOrder: old.treeGroupSortOrder,
                        subGroupTitle: old.subGroupTitle,
                        duplicateGroupID: old.duplicateGroupID,
                        isKeepRecommended: isNewKeep,
                        duplicatePeers: old.duplicatePeers,
                        isSelected: newSelected
                    )
                }
                self.activePeersPopover?.close()
                self.refreshAllUI()
            }
        )

        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = vc
        popover.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .maxY)
        activePeersPopover = popover
    }

    private func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    private func clearMapleOwnCacheClicked() {
        let prevSize = FileSearchEngine.shared.formattedIndexSize
        let hashCacheBytes = CleanerScanCache.shared.diskSizeBytes
        try? FileManager.default.removeItem(at: FileSearchEngine.cacheURL)
        CleanerScanCache.shared.clearAll()
        BundleSizeCache.shared.cache.removeAllObjects()
        FileSearchEngine.shared.rebuildIndexNow()

        let alert = NSAlert()
        alert.messageText = "已清除 Maple 自身缓存".localized
        alert.informativeText = String(
            format: "已清空搜索索引缓存（原 %@）、查重哈希缓存（原 %@）与文件夹体积内存缓存，并在后台重建最新索引。".localized,
            prevSize,
            Format.bytes(hashCacheBytes)
        )
        alert.alertStyle = .informational
        alert.addButton(withTitle: "好".localized)
        if let win = window {
            alert.beginSheetModal(for: win, completionHandler: nil)
        }
    }

    // MARK: - 清理确认与执行

    private func trashCleanClicked() {
        let current = currentNodeSelectionInfo()
        confirmAndExecuteClean(targets: current.items, mode: .trash, sourceLabel: current.label.isEmpty ? nil : current.label)
    }

    private func permanentDeleteClicked() {
        let current = currentNodeSelectionInfo()
        confirmAndExecuteClean(targets: current.items, mode: .permanent, sourceLabel: current.label.isEmpty ? nil : current.label)
    }

    private func confirmAndExecuteClean(targets: [CleanerItem], mode: CleanerDeleteMode, sourceLabel: String?) {
        let deduped = deduplicateItems(targets)
        guard !deduped.isEmpty else { return }

        let totalBytes = deduped.reduce(Int64(0)) { $0 + max(0, $1.size) }
        let dangerDupGroups = fullySelectedDuplicateGroups(in: deduped)
        let includesTrash = deduped.contains { $0.category == .trash }

        var warningNotes: [String] = []
        if !dangerDupGroups.isEmpty {
            let groupList = dangerDupGroups.map { "#\($0)" }.joined(separator: "、")
            warningNotes.append(String(format: "⚠️ 注意：重复组 %@ 的全部副本均已勾选，清理后将一份不留！".localized, groupList))
        }

        if mode == .permanent {
            let alert = NSAlert()
            if let label = sourceLabel, !label.isEmpty {
                alert.messageText = String(format: "确定要彻底删除「%@」中的 %d 个项目吗？".localized, label, deduped.count)
            } else {
                alert.messageText = String(format: "确定要彻底删除这 %d 个项目吗？".localized, deduped.count)
            }
            var info = String(format: "将直接释放约 %@ 磁盘空间。此操作会绕过废纸篓且无法撤销，请确认已核对清单。".localized, Format.bytes(totalBytes))
            if !warningNotes.isEmpty { info = warningNotes.joined(separator: "\n") + "\n\n" + info }
            alert.informativeText = info
            alert.alertStyle = .critical
            let delBtn = alert.addButton(withTitle: "彻底删除".localized)
            delBtn.hasDestructiveAction = true
            alert.addButton(withTitle: "取消".localized)
            if let win = window {
                alert.beginSheetModal(for: win) { [weak self] resp in
                    if resp == .alertFirstButtonReturn {
                        self?.performClean(items: deduped, mode: .permanent)
                    }
                }
            }
            return
        }

        if includesTrash || !warningNotes.isEmpty || sourceLabel != nil {
            let alert = NSAlert()
            if let label = sourceLabel, !label.isEmpty {
                alert.messageText = String(format: "确认清理「%@」中的 %d 个项目？".localized, label, deduped.count)
            } else {
                alert.messageText = "确认清理所选项目？".localized
            }
            var lines = warningNotes
            if includesTrash {
                lines.append("所选内容中包含废纸篓项目，废纸篓中的项目将被永久清空；其余项目将安全移到废纸篓。".localized)
            } else {
                lines.append(String(format: "将把共 %@ 的项目安全移到废纸篓（随时可从废纸篓恢复）。".localized, Format.bytes(totalBytes)))
            }
            alert.informativeText = lines.joined(separator: "\n\n")
            alert.alertStyle = (!warningNotes.isEmpty || includesTrash) ? .warning : .informational
            alert.addButton(withTitle: "开始清理".localized)
            alert.addButton(withTitle: "取消".localized)
            if let win = window {
                alert.beginSheetModal(for: win) { [weak self] resp in
                    if resp == .alertFirstButtonReturn {
                        self?.performClean(items: deduped, mode: .trash)
                    }
                }
            }
            return
        }

        performClean(items: deduped, mode: .trash)
    }

    private func performClean(items: [CleanerItem], mode: CleanerDeleteMode) {
        isCleaning = true
        cleanProgressBar.isHidden = false
        cleanProgressBar.doubleValue = 0.05
        setInteractiveControlsLocked(true)
        heroTitleLabel.stringValue = "正在清理…".localized

        CleanerEngine.shared.executeClean(
            items: items,
            mode: mode,
            onProgress: { [weak self] frac, name in
                guard let self else { return }
                self.cleanProgressBar.doubleValue = max(0.05, frac)
                if !name.isEmpty {
                    self.heroSubtitleLabel.stringValue = name
                }
            },
            onComplete: { [weak self] summary in
                guard let self else { return }
                self.isCleaning = false
                self.cleanProgressBar.isHidden = true
                self.setInteractiveControlsLocked(false)

                let fm = FileManager.default
                for idx in self.results.indices {
                    self.results[idx].items.removeAll { !fm.fileExists(atPath: $0.url.path) }
                    if self.results[idx].category == .largeAndDuplicates {
                        let dupItems = self.results[idx].items.filter { $0.treeGroupID == CleanerSubGroupID.ldDuplicates }
                        let counts = Dictionary(grouping: dupItems, by: { $0.duplicateGroupID ?? 0 }).mapValues(\.count)
                        self.results[idx].items.removeAll { item in
                            item.treeGroupID == CleanerSubGroupID.ldDuplicates && (counts[item.duplicateGroupID ?? 0] ?? 0) < 2
                        }
                    }
                }
                self.refreshAllUI()

                let modeDesc = (summary.mode == .permanent) ? "已彻底释放".localized : "已安全移入废纸篓".localized
                self.heroTitleLabel.stringValue = String(format: "%@ %@（共 %d 项）".localized, modeDesc, Format.bytes(summary.freedBytes), summary.deletedCount)
                if summary.failedCount > 0 {
                    let alert = NSAlert()
                    alert.messageText = String(format: "清理完成，%d 项因受系统保护或正在使用未移除".localized, summary.failedCount)
                    alert.informativeText = summary.failedSamples.joined(separator: "\n")
                    alert.alertStyle = .informational
                    alert.addButton(withTitle: "好".localized)
                    if let win = self.window {
                        alert.beginSheetModal(for: win, completionHandler: nil)
                    }
                }
            }
        )
    }

    // MARK: - 左侧树右键菜单

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === sidebarContextMenu else { return }
        menu.removeAllItems()
        guard !isScanning && !isCleaning else { return }

        let row = sidebarOutline.clickedRow
        guard row >= 0, let node = sidebarOutline.item(atRow: row) as? SidebarNode else { return }
        contextMenuTargetKind = node.kind

        let info = itemsInfo(for: node.kind)
        guard !info.items.isEmpty else {
            let empty = NSMenuItem(title: "此分类下没有可清理项目".localized, action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
            return
        }

        let checkedItems = info.items.filter(\.isSelected)
        let activeBatch = checkedItems.isEmpty ? info.items : checkedItems
        let batchSize = deduplicateItems(activeBatch).reduce(Int64(0)) { $0 + max(0, $1.size) }
        let scopeDesc = checkedItems.isEmpty
            ? String(format: "全部 %d 项 · %@".localized, activeBatch.count, Format.bytes(batchSize))
            : String(format: "已选 %d 项 · %@".localized, activeBatch.count, Format.bytes(batchSize))

        let trashItem = NSMenuItem(
            title: String(format: "移到废纸篓（%@）".localized, scopeDesc),
            action: #selector(sidebarContextTrashClicked),
            keyEquivalent: ""
        )
        trashItem.target = self
        menu.addItem(trashItem)

        let permItem = NSMenuItem(
            title: String(format: "彻底删除「%@」项目…".localized, info.label),
            action: #selector(sidebarContextPermanentDeleteClicked),
            keyEquivalent: ""
        )
        permItem.target = self
        menu.addItem(permItem)

        menu.addItem(.separator())

        if info.isDuplicatesOnly {
            let smartDup = NSMenuItem(title: "仅勾选多余副本".localized, action: #selector(sidebarContextSelectClicked), keyEquivalent: "")
            smartDup.target = self
            menu.addItem(smartDup)
            if !checkedItems.isEmpty {
                let clearItem = NSMenuItem(title: "取消全选".localized, action: #selector(sidebarContextDeselectClicked), keyEquivalent: "")
                clearItem.target = self
                menu.addItem(clearItem)
            }
        } else {
            let toggleItem = NSMenuItem(
                title: info.allSelected ? "取消全选".localized : "全选此分类".localized,
                action: info.allSelected ? #selector(sidebarContextDeselectClicked) : #selector(sidebarContextSelectClicked),
                keyEquivalent: ""
            )
            toggleItem.target = self
            menu.addItem(toggleItem)
        }
    }

    private func itemsInfo(for kind: SidebarNode.Kind) -> (label: String, items: [CleanerItem], isDuplicatesOnly: Bool, allSelected: Bool) {
        switch kind {
        case .category(let catIdx):
            guard results.indices.contains(catIdx) else { return ("", [], false, false) }
            let res = results[catIdx]
            let allSel = !res.items.isEmpty && res.items.allSatisfy(\.isSelected)
            return (res.category.title, res.items, false, allSel)
        case .subGroup(let catIdx, let gid):
            guard results.indices.contains(catIdx),
                  let group = cachedSubGroupsByCat[catIdx]?.first(where: { $0.id == gid }) else { return ("", [], false, false) }
            let list = group.itemIndices.compactMap { results[catIdx].items.indices.contains($0) ? results[catIdx].items[$0] : nil }
            let allSel = !list.isEmpty && list.allSatisfy(\.isSelected)
            return (group.title, list, group.isDuplicateGroup, allSel)
        }
    }

    @objc private func sidebarContextTrashClicked() {
        guard let kind = contextMenuTargetKind else { return }
        let info = itemsInfo(for: kind)
        let checked = info.items.filter(\.isSelected)
        let batch = checked.isEmpty ? info.items : checked
        confirmAndExecuteClean(targets: batch, mode: .trash, sourceLabel: info.label)
    }

    @objc private func sidebarContextPermanentDeleteClicked() {
        guard let kind = contextMenuTargetKind else { return }
        let info = itemsInfo(for: kind)
        let checked = info.items.filter(\.isSelected)
        let batch = checked.isEmpty ? info.items : checked
        confirmAndExecuteClean(targets: batch, mode: .permanent, sourceLabel: info.label)
    }

    @objc private func sidebarContextSelectClicked() {
        guard let kind = contextMenuTargetKind else { return }
        applySelection(for: kind, selected: true)
    }

    @objc private func sidebarContextDeselectClicked() {
        guard let kind = contextMenuTargetKind else { return }
        applySelection(for: kind, selected: false)
    }

    private func applySelection(for kind: SidebarNode.Kind, selected: Bool) {
        switch kind {
        case .category(let catIdx):
            guard results.indices.contains(catIdx) else { return }
            for i in results[catIdx].items.indices {
                if selected && results[catIdx].items[i].treeGroupID == CleanerSubGroupID.ldDuplicates {
                    results[catIdx].items[i].isSelected = !results[catIdx].items[i].isKeepRecommended
                } else {
                    results[catIdx].items[i].isSelected = selected
                }
            }
        case .subGroup(let catIdx, let gid):
            guard results.indices.contains(catIdx),
                  let group = cachedSubGroupsByCat[catIdx]?.first(where: { $0.id == gid }) else { return }
            for i in group.itemIndices where results[catIdx].items.indices.contains(i) {
                if selected && group.isDuplicateGroup {
                    results[catIdx].items[i].isSelected = !results[catIdx].items[i].isKeepRecommended
                } else {
                    results[catIdx].items[i].isSelected = selected
                }
            }
        }
        refreshAllUI()
    }

    // MARK: - 明细右键菜单与定位

    private func makeDetailContextMenu() -> NSMenu {
        let menu = NSMenu()
        let locateItem = NSMenuItem(title: "在 Maple 中定位".localized, action: #selector(contextLocateClicked), keyEquivalent: "")
        locateItem.target = self
        menu.addItem(locateItem)

        let finderItem = NSMenuItem(title: "在访达中显示".localized, action: #selector(contextRevealInFinderClicked), keyEquivalent: "")
        finderItem.target = self
        menu.addItem(finderItem)
        return menu
    }

    private func clickedOrSelectedDetailItem() -> CleanerItem? {
        let row = detailTable.clickedRow >= 0 ? detailTable.clickedRow : detailTable.selectedRow
        guard detailRows.indices.contains(row) else { return nil }
        if case let .item(catIdx, itemIdx) = detailRows[row],
           results.indices.contains(catIdx),
           results[catIdx].items.indices.contains(itemIdx) {
            return results[catIdx].items[itemIdx]
        }
        return nil
    }

    @objc private func detailTableDoubleClicked() {
        guard let item = clickedOrSelectedDetailItem() else { return }
        onLocateInMaple?(item.url)
    }

    @objc private func contextLocateClicked() {
        guard let item = clickedOrSelectedDetailItem() else { return }
        onLocateInMaple?(item.url)
    }

    @objc private func contextRevealInFinderClicked() {
        guard let item = clickedOrSelectedDetailItem() else { return }
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        scanToken?.cancel()
        scanToken = nil
        isScanning = false
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        activePeersPopover?.close()
        scanningOverlay.isHidden = true
        setInteractiveControlsLocked(false)
        uninstallerView.cancelActiveTasks()
    }

    // MARK: - NSOutlineViewDataSource / Delegate

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil {
            return sidebarCategoryNodes.count
        }
        if let node = item as? SidebarNode, case let .category(catIdx) = node.kind {
            return sidebarSubNodesByCat[catIdx]?.count ?? 0
        }
        return 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if item == nil {
            return sidebarCategoryNodes[index]
        }
        if let node = item as? SidebarNode, case let .category(catIdx) = node.kind,
           let children = sidebarSubNodesByCat[catIdx], children.indices.contains(index) {
            return children[index]
        }
        return sidebarCategoryNodes[0]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? SidebarNode, case let .category(catIdx) = node.kind else {
            return false
        }
        return !(sidebarSubNodesByCat[catIdx]?.isEmpty ?? true)
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        if let node = item as? SidebarNode, case .subGroup = node.kind {
            return 40
        }
        return 44
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? SidebarNode else { return nil }
        let id = NSUserInterfaceItemIdentifier("CleanerSidebarCell")
        let cell = (outlineView.makeView(withIdentifier: id, owner: self) as? CleanerSidebarCellView)
            ?? CleanerSidebarCellView(identifier: id)

        switch node.kind {
        case .category(let catIdx):
            guard results.indices.contains(catIdx) else { return nil }
            cell.configureCategory(result: results[catIdx])
            cell.onToggleCheck = { [weak self] checked in
                guard let self else { return }
                let targetKind = SidebarNode.Kind.category(catIdx)
                self.selectedNodeKind = targetKind
                self.applySelection(for: targetKind, selected: checked)
            }
        case .subGroup(let catIdx, let gid):
            guard results.indices.contains(catIdx),
                  let group = cachedSubGroupsByCat[catIdx]?.first(where: { $0.id == gid }) else { return nil }
            cell.configureSubGroup(group, parentCategory: results[catIdx].category)
            cell.onToggleCheck = { [weak self] checked in
                guard let self else { return }
                let targetKind = SidebarNode.Kind.subGroup(categoryIndex: catIdx, groupID: gid)
                self.selectedNodeKind = targetKind
                self.applySelection(for: targetKind, selected: checked)
            }
        }
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        let row = sidebarOutline.selectedRow
        guard row >= 0, let node = sidebarOutline.item(atRow: row) as? SidebarNode else { return }
        guard node.kind != selectedNodeKind else { return }
        selectedNodeKind = node.kind
        resetDetailFilterForCurrentNode()
        refreshDetailPanel()
        refreshHeroAndFooter()
    }

    // MARK: - NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        detailRows.count
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard detailRows.indices.contains(row) else { return 46 }
        switch detailRows[row] {
        case .duplicateGroupCollection: return 56
        case .subSectionHeader:         return 32
        case .item:                     return 46
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        guard detailRows.indices.contains(row) else { return false }
        if case .item = detailRows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard detailRows.indices.contains(row) else { return nil }
        switch detailRows[row] {
        case let .duplicateGroupCollection(catIdx, groupID, itemIndices, isExpanded, isCaution):
            guard results.indices.contains(catIdx) else { return nil }
            let id = NSUserInterfaceItemIdentifier("CleanerDuplicateGroupCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? CleanerDuplicateGroupCellView)
                ?? CleanerDuplicateGroupCellView(identifier: id)
            let groupItems = itemIndices.compactMap { results[catIdx].items.indices.contains($0) ? results[catIdx].items[$0] : nil }
            cell.configure(groupID: groupID, items: groupItems, isExpanded: isExpanded, isCaution: isCaution)
            cell.onToggleExpand = { [weak self] in
                guard let self else { return }
                if self.expandedDuplicateGroupIDs.contains(groupID) {
                    self.expandedDuplicateGroupIDs.remove(groupID)
                } else {
                    self.expandedDuplicateGroupIDs.insert(groupID)
                }
                self.rebuildDetailRows()
                self.detailTable.reloadData()
            }
            cell.onQuickDeduplicate = { [weak self] in
                self?.showOneClickDeduplicateSheet(catIdx: catIdx, groupIDs: [groupID], allowCaution: isCaution)
            }
            return cell

        case let .subSectionHeader(catIdx, title, itemIndices, totalSize, accent, symbol, appBundlePath):
            let id = NSUserInterfaceItemIdentifier("CleanerSectionHeaderCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? CleanerSectionHeaderCell)
                ?? CleanerSectionHeaderCell(identifier: id)
            let allChecked = results.indices.contains(catIdx) && itemIndices.allSatisfy {
                results[catIdx].items.indices.contains($0) && results[catIdx].items[$0].isSelected
            }
            let headerTitle = String(format: "%@（%d 项）".localized, title, itemIndices.count)
            cell.configure(
                title: headerTitle,
                trailingText: Format.bytes(totalSize),
                symbolName: symbol,
                accentColor: accent,
                appBundlePath: appBundlePath,
                actionTitle: allChecked ? "取消本组".localized : "全选本组".localized,
                onAction: { [weak self] in
                    guard let self, self.results.indices.contains(catIdx) else { return }
                    let targetState = !allChecked
                    for i in itemIndices where self.results[catIdx].items.indices.contains(i) {
                        self.results[catIdx].items[i].isSelected = targetState
                    }
                    self.refreshAllUI()
                }
            )
            return cell

        case let .item(catIdx, itemIdx):
            guard results.indices.contains(catIdx),
                  results[catIdx].items.indices.contains(itemIdx) else { return nil }
            let id = NSUserInterfaceItemIdentifier("CleanerItemCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? CleanerItemCellView)
                ?? CleanerItemCellView(identifier: id)
            let item = results[catIdx].items[itemIdx]
            cell.configure(item: item)
            cell.onToggleCheck = { [weak self] checked in
                guard let self,
                      self.results.indices.contains(catIdx),
                      self.results[catIdx].items.indices.contains(itemIdx) else { return }
                self.results[catIdx].items[itemIdx].isSelected = checked
                self.refreshHeroAndFooter()
                self.reloadSidebarPreservingExpansion()
                if item.treeGroupID == CleanerSubGroupID.ldDuplicates,
                   case let .subGroup(_, gid) = self.selectedNodeKind,
                   gid == CleanerSubGroupID.ldDuplicates {
                    let hasAnyChecked = self.results[catIdx].items.contains { $0.treeGroupID == CleanerSubGroupID.ldDuplicates && $0.isSelected }
                    self.toggleAllButton.isHidden = !hasAnyChecked
                }
            }
            cell.onLocate = { [weak self] in
                self?.onLocateInMaple?(item.url)
            }
            cell.onBadgeClick = { [weak self] anchor in
                if let gid = item.duplicateGroupID {
                    self?.showDuplicatePeersPopover(catIdx: catIdx, groupID: gid, anchorView: anchor)
                }
            }
            return cell
        }
    }
}
