import AppKit
import Quartz

// MARK: - 主窗口

/// 主窗口：点窗口内任意位置（文件行、空白处、状态栏、工具条都算）都让窗口获得焦点。
/// 系统默认只有「可接受首次点击」的控件才会顺带切换 key window，点空白处常常只激活
/// App 而不切窗口，所以这里在派发事件前先自己抢焦点。
final class MainWindow: NSWindow, NSDraggingDestination {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    private weak var activeDragPane: PaneView?

    private func pane(atWindowPoint windowPoint: NSPoint) -> PaneView? {
        guard let controller = windowController as? MainWindowController else { return nil }
        for pane in controller.workspace.panes where !pane.isHidden {
            let pt = pane.convert(windowPoint, from: nil)
            if pane.bounds.contains(pt) {
                return pane
            }
        }
        return nil
    }

    private func clearActiveDragPane() {
        activeDragPane?.handleWindowDragExited()
        activeDragPane = nil
    }

    private func handleDragUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let loc = sender.draggingLocation
        guard let targetPane = pane(atWindowPoint: loc) else {
            clearActiveDragPane()
            return []
        }
        if activeDragPane !== targetPane {
            activeDragPane?.handleWindowDragExited()
            activeDragPane = targetPane
        }
        return targetPane.handleWindowDragUpdated(sender, windowPoint: loc)
    }

    private func scheduleRefreshDragRegistration() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.unregisterDraggedTypes()
            self.registerForDraggedTypes(FileOperations.supportedDragTypes)
        }
    }

    func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        handleDragUpdated(sender)
    }

    func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        handleDragUpdated(sender)
    }

    func draggingExited(_ sender: (any NSDraggingInfo)?) {
        clearActiveDragPane()
    }

    func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        pane(atWindowPoint: sender.draggingLocation) != nil && FileOperations.canAcceptDrop(from: sender)
    }

    func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let loc = sender.draggingLocation
        guard let targetPane = pane(atWindowPoint: loc) else {
            clearActiveDragPane()
            return false
        }
        activeDragPane = nil
        return targetPane.handleWindowPerformDrop(sender, windowPoint: loc)
    }

    func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        clearActiveDragPane()
    }

    func draggingEnded(_ sender: any NSDraggingInfo) {
        clearActiveDragPane()
        scheduleRefreshDragRegistration()
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .rightMouseDown:
            if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
            if !isKeyWindow { makeKeyAndOrderFront(nil) }
            if let field = InlineRenameField.activeField, field.window === self {
                if !field.containsWindowPoint(event.locationInWindow) {
                    field.commitAndClose()
                }
            }
        case .leftMouseUp, .rightMouseUp:
            super.sendEvent(event)
            if InlineRenameField.activeField == nil {
                if let hit = contentView?.hitTest(event.locationInWindow) as? SplitterView {
                    (hit.axis == .vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set()
                } else {
                    NSCursor.arrow.set()
                }
            }
            return
        case .keyDown:
            if let field = InlineRenameField.activeField, field.window === self {
                let hasMarked = (field.currentEditor() as? NSTextView)?.hasMarkedText() ?? false
                if !hasMarked {
                    if event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 48 { // Return / Enter / Tab
                        field.commitAndClose()
                        return
                    } else if event.keyCode == 53 { // Escape
                        field.cancelAndClose()
                        return
                    }
                }
            }
        case .otherMouseDown:
            if event.buttonNumber == 3 || event.buttonNumber == 4 {
                (windowController as? MainWindowController)?.handleMouseNavigation(buttonNumber: event.buttonNumber, location: event.locationInWindow)
                return
            }
        case .otherMouseUp:
            if event.buttonNumber == 3 || event.buttonNumber == 4 {
                return
            }
        default:
            break
        }
        super.sendEvent(event)
    }
}

// MARK: - 工具栏里的自定义视图

/// 顶部左侧的导航区：后退 / 前进 + 当前文件夹名。
final class ToolbarNavView: NSView {

    var onBack: (() -> Void)?
    var onForward: (() -> Void)?

    private let backButton = SquareToolbarButton()
    private let forwardButton = SquareToolbarButton()
    private let titleLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        backButton.image = Theme.symbol("chevron.left", size: 15, weight: .semibold)
        backButton.target = self
        backButton.action = #selector(backTapped)
        backButton.toolTip = "\("后退".localized) (⌘[ / ⌘←)"

        forwardButton.image = Theme.symbol("chevron.right", size: 15, weight: .semibold)
        forwardButton.target = self
        forwardButton.action = #selector(forwardTapped)
        forwardButton.toolTip = "\("前进".localized) (⌘] / ⌘→)"

        titleLabel.font = .systemFont(ofSize: 14.5, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail

        let stack = NSStackView(views: [backButton, forwardButton, titleLabel])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 2
        stack.setCustomSpacing(10, after: forwardButton)
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.heightAnchor.constraint(equalToConstant: 28),
            titleLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 60),
            titleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 150)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setTitle(_ title: String) {
        titleLabel.stringValue = title
    }

    func setBackEnabled(_ enabled: Bool) {
        backButton.alphaValue = enabled ? 1 : 0.35
    }

    func setForwardEnabled(_ enabled: Bool) {
        forwardButton.alphaValue = enabled ? 1 : 0.35
    }

    @objc private func backTapped() { onBack?() }

    @objc private func forwardTapped() { onForward?() }
}

/// 工具栏里的显示方式下拉切换按钮（与 macOS 访达一致：当前模式图标 + 下拉小箭头，点击弹出「为图标 / 为列表 / 为分栏 / 为画廊」勾选菜单）。
/// 直接继承 `SquareToolbarButton` 并通过 `Theme.dropdownSymbol` 合成模板图，
/// 与同行的新建文件夹、终端、搜索、更多按钮共享完全相同的 `NSButtonCell` 垂直基线、着墨色与悬停背景。
final class ToolbarViewModeView: SquareToolbarButton {

    var onPick: ((ViewMode) -> Void)?

    private var currentMode: ViewMode = .icons

    /// 与访达下拉菜单保持完全一致的顺序与文案
    private static let menuOrder: [(mode: ViewMode, label: String)] = [
        (.icons, "为图标"),
        (.list, "为列表"),
        (.columns, "为分栏"),
        (.gallery, "为画廊")
    ]

    init() {
        super.init(width: 44, height: SquareToolbarButton.side)
        toolTip = "更改项目的显示方式".localized
        setSelected(.icons)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        buttonWidth = 44
        toolTip = "更改项目的显示方式".localized
        setSelected(.icons)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func mouseDown(with event: NSEvent) {
        let menu = NSMenu()
        var selectedItem: NSMenuItem?
        for entry in Self.menuOrder {
            let item = NSMenuItem(title: entry.label.localized, action: #selector(picked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = entry.mode.rawValue
            if entry.mode == currentMode {
                item.state = .on
                selectedItem = item
            } else {
                item.state = .off
            }
            menu.addItem(item)
        }
        isOn = true
        // 与访达一致：菜单直接覆盖在按钮上方，并将当前已选中的菜单项精准对齐到按钮位置
        // 注意：NSButton 默认 isFlipped == true（y=0 在顶部），因此 y=2 即按钮顶部内缩 2pt，刚好与 28pt 按钮垂直居中对齐
        menu.popUp(positioning: selectedItem, at: NSPoint(x: -6, y: 2), in: self)
        isOn = false
        refreshHoverState()
    }

    func setSelected(_ mode: ViewMode) {
        currentMode = mode
        image = Theme.dropdownSymbol(mode.symbolName, size: 15)
    }

    @objc private func picked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = ViewMode(rawValue: raw) else { return }
        setSelected(mode)
        onPick?(mode)
    }
}

/// 工具栏里的分组方式下拉切换按钮（1:1 对标 macOS 访达右上角「分组方式」按钮：
/// 图标 `square.grid.3x1.below.line.grid.1x2` + 下拉小箭头，点击弹出「无 / 分隔线 / 名称 / 种类 / 应用程序 / 上次打开日期 / 添加日期 / 修改日期 / 创建日期 / 大小 / 标签」）。
final class ToolbarGroupModeView: SquareToolbarButton {

    var onPick: ((GroupMode) -> Void)?

    private var currentMode: GroupMode = .none

    init() {
        super.init(width: 44, height: SquareToolbarButton.side)
        toolTip = "更改项目的分组方式".localized
        image = Self.dropdownIcon
        setSelected(.none)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        buttonWidth = 44
        toolTip = "更改项目的分组方式".localized
        image = Self.dropdownIcon
        setSelected(.none)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func mouseDown(with event: NSEvent) {
        let menu = NSMenu()
        var selectedItem: NSMenuItem?

        let noneItem = NSMenuItem(title: GroupMode.none.title, action: #selector(picked(_:)), keyEquivalent: "")
        noneItem.target = self
        noneItem.representedObject = GroupMode.none.rawValue
        if currentMode == .none {
            noneItem.state = .on
            selectedItem = noneItem
        }
        menu.addItem(noneItem)
        menu.addItem(.separator())

        for mode in GroupMode.allCases where mode != .none {
            let item = NSMenuItem(title: mode.title, action: #selector(picked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            if mode == currentMode {
                item.state = .on
                selectedItem = item
            } else {
                item.state = .off
            }
            menu.addItem(item)
        }

        isOn = true
        menu.popUp(positioning: selectedItem, at: NSPoint(x: -6, y: 2), in: self)
        isOn = false
        refreshHoverState()
    }

    private static let dropdownIcon: NSImage? = {
        let symbolName = NSImage(systemSymbolName: "square.grid.3x1.below.line.grid.1x2", accessibilityDescription: nil) != nil
            ? "square.grid.3x1.below.line.grid.1x2"
            : "rectangle.3.group"
        return Theme.dropdownSymbol(symbolName, size: 15)
    }()

    func setSelected(_ mode: GroupMode) {
        if image !== Self.dropdownIcon {
            image = Self.dropdownIcon
        }
        guard currentMode != mode else { return }
        currentMode = mode
        contentTintColor = (mode == .none) ? nil : .controlAccentColor
    }

    @objc private func picked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = GroupMode(rawValue: raw) else { return }
        setSelected(mode)
        onPick?(mode)
    }
}

// MARK: - 主窗口控制器

final class MainWindowController: NSWindowController, NSWindowDelegate, QLPreviewPanelDataSource, QLPreviewPanelDelegate {

    let container: OpaqueBackgroundView
    let sidebar: SidebarView
    let workspace: WorkspaceArea

    private(set) var chromeBar: ChromeBar!
    private(set) var layoutButton: SquareToolbarButton!
    private(set) var moreButton: SquareToolbarButton?
    private(set) var searchButton: SquareToolbarButton!
    private(set) var navView: ToolbarNavView!
    private(set) var viewModeView: ToolbarViewModeView!
    private(set) var groupModeView: ToolbarGroupModeView!

    private var displayOptionsPopover: NSPopover?
    private var layoutPicker: LayoutPickerController?
    private var searchController: SearchPanelController?
    private var previewItems: [URL] = []

    private var sidebarWidthConstraint: NSLayoutConstraint?
    private var sidebarSplitterRef: SplitterView?
    private var sidebarWidthAtDragStart: CGFloat = 0
    private var workspaceTopConstraint: NSLayoutConstraint?

    // MARK: - 初始化

    init(initialURL: URL? = nil, frame: NSRect) {
        let win = MainWindow(contentRect: frame,
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered,
                             defer: false)
        win.appearance = NSApp.appearance
        win.title = "Maple"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = false
        win.minSize = NSSize(width: 760, height: 480)
        win.isReleasedWhenClosed = false
        win.isRestorable = false
        win.registerForDraggedTypes(FileOperations.supportedDragTypes)

        let sb = SidebarView()
        let ws = WorkspaceArea()
        self.sidebar = sb
        self.workspace = ws

        let cont = OpaqueBackgroundView(frame: frame)
        cont.autoresizingMask = [.width, .height]
        cont.color = Theme.paneBackground
        cont.wantsLayer = true
        cont.layer?.cornerRadius = 10.5
        cont.layer?.masksToBounds = true
        self.container = cont

        super.init(window: win)
        win.delegate = self
        win.windowController = self

        setupUI(in: cont, window: win)

        if let initialURL {
            ws.openInFocusedPane(initialURL)
            sb.select(url: initialURL)
            updateNavTitle()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - 布局与装配

    private func setupUI(in container: OpaqueBackgroundView, window: MainWindow) {
        sidebar.currentURLProvider = { [weak self] in
            self?.workspace.focusedPane?.currentURL
        }

        sidebar.onSelect = { [weak self] url in
            self?.workspace.openInFocusedPane(url)
        }
        sidebar.onOpenInOtherPane = { [weak self] url in
            self?.workspace.openInOtherPane(url)
        }
        sidebar.onSelectTag = { [weak self] tag in
            self?.workspace.showTagInFocusedPane(tag)
            self?.updateNavTitle()
        }
        sidebar.onSelectAllTags = { [weak self] in
            self?.workspace.showAllTagsInFocusedPane()
            self?.updateNavTitle()
        }
        sidebar.onSelectShared = { [weak self] in
            self?.workspace.showSharedInFocusedPane()
            self?.updateNavTitle()
        }
        sidebar.onSelectRecents = { [weak self] in
            self?.workspace.showRecentsInFocusedPane()
            self?.updateNavTitle()
        }
        sidebar.onSelectAirDrop = {
            let airDropURL = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app/Contents/Applications/AirDrop.app")
            if FileManager.default.fileExists(atPath: airDropURL.path) {
                NSWorkspace.shared.open(airDropURL)
            } else if let schemeURL = URL(string: "nwnode://domain-AirDrop") {
                NSWorkspace.shared.open(schemeURL)
            }
        }
        workspace.onRequestDeleteTag = { [weak self] tag in
            self?.sidebar.confirmAndDeleteTag(named: tag)
        }
        sidebar.onTagRemoved = { [weak self] tag in
            self?.workspace.handleTagRemoved(tag)
            self?.updateNavTitle()
        }
        sidebar.isShowingTag = { [weak self] tag in
            self?.workspace.isShowingTag(tag) ?? false
        }
        sidebar.getURLsForTagInPanes = { [weak self] tag in
            self?.workspace.getURLsForTagInPanes(tag) ?? []
        }
        sidebar.onRequestConnectServer = { entry in
            AppDelegate.shared?.showConnectServerWindow(initialEntry: entry)
        }
        sidebar.onOpenSettings = {
            AppDelegate.shared?.showSettings()
        }
        workspace.onQuickLook = { [weak self] pane in
            self?.toggleQuickLook(for: pane)
        }
        workspace.onSelectionChange = { [weak self] pane in
            self?.refreshQuickLookIfVisible(for: pane)
        }
        workspace.onNavigate = { [weak self] pane in
            self?.sidebar.select(url: pane.currentURL)
            self?.updateNavTitle()
        }
        workspace.onFocusChange = { [weak self] pane in
            if pane.isAllTagsMode {
                self?.sidebar.selectAllTagsRow(scrollToVisible: false)
            } else if pane.isRecentsView {
                self?.sidebar.selectRecentsRow(scrollToVisible: false)
            } else if pane.isSharedView {
                self?.sidebar.selectSharedRow(scrollToVisible: false)
            } else if let tag = pane.tagName, pane.isTagView {
                self?.sidebar.select(tag: tag)
            } else {
                self?.sidebar.select(url: pane.currentURL)
            }
            self?.syncToolbarViewMode()
            self?.syncToolbarGroupMode()
            self?.updateNavTitle()
        }
        workspace.onViewModeChange = { [weak self] _ in
            self?.syncToolbarViewMode()
            self?.syncToolbarGroupMode()
            self?.updateNavTitle()
        }
        workspace.onGroupModeChange = { [weak self] _ in
            self?.syncToolbarGroupMode()
        }
        workspace.onFavoritesChange = { [weak self] in
            self?.sidebar.reload()
        }

        sidebar.translatesAutoresizingMaskIntoConstraints = false
        workspace.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(sidebar)
        container.addSubview(workspace)

        let widthConstraint = sidebar.widthAnchor.constraint(equalToConstant: AppSettings.sidebarWidth)
        sidebarWidthConstraint = widthConstraint

        let sidebarSplitter = SplitterView()
        sidebarSplitter.axis = .vertical
        sidebarSplitter.translatesAutoresizingMaskIntoConstraints = false
        sidebarSplitter.onDragBegan = { [weak self] in
            guard let self, let constraint = self.sidebarWidthConstraint else { return }
            self.sidebarWidthAtDragStart = constraint.constant
        }
        sidebarSplitter.onDrag = { [weak self] delta in
            guard let self, let constraint = self.sidebarWidthConstraint else { return }
            constraint.constant = min(max(self.sidebarWidthAtDragStart + delta, 150), 420)
        }
        sidebarSplitter.onDragEnd = { [weak self] in
            guard let constraint = self?.sidebarWidthConstraint else { return }
            AppSettings.sidebarWidth = constraint.constant
        }
        container.addSubview(sidebarSplitter)
        sidebarSplitterRef = sidebarSplitter

        let topBand = Theme.chromeHeight
        let workspaceTop = workspace.topAnchor.constraint(equalTo: container.topAnchor,
                                                          constant: topBand)
        workspaceTopConstraint = workspaceTop
        sidebar.topInset = topBand

        NSLayoutConstraint.activate([
            sidebar.topAnchor.constraint(equalTo: container.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            sidebar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            widthConstraint,

            workspaceTop,
            workspace.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            workspace.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: 1),
            workspace.trailingAnchor.constraint(equalTo: container.trailingAnchor),

            sidebarSplitter.centerXAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: 0.5),
            sidebarSplitter.topAnchor.constraint(equalTo: container.topAnchor),
            sidebarSplitter.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            sidebarSplitter.widthAnchor.constraint(equalToConstant: 6)
        ])

        buildChrome(in: container)

        window.contentView = container

        if let pane = workspace.focusedPane {
            sidebar.select(url: pane.currentURL)
        }

        NotificationCenter.default.addObserver(self,
                                               selector: #selector(handleOpenInOtherPane(_:)),
                                               name: .openInOtherPane,
                                               object: nil)
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(handleLocateInOtherPane(_:)),
                                               name: .locateInOtherPane,
                                               object: nil)
    }

    private func buildChrome(in container: NSView) {
        let chrome = ChromeBar()
        chrome.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(chrome)
        chromeBar = chrome

        chrome.onDragArea = { [weak self] event in
            self?.handleChromeDrag(event)
        }

        navView = chrome.navView
        viewModeView = chrome.viewModeView
        groupModeView = chrome.groupModeView
        searchButton = chrome.searchButton
        moreButton = chrome.moreButton
        layoutButton = chrome.layoutButton

        navView.onBack = { [weak self] in self?.pane()?.goBack() }
        navView.onForward = { [weak self] in self?.pane()?.goForward() }

        chrome.newFolderButton.target = self
        chrome.newFolderButton.action = #selector(newFolderAction)

        chrome.terminalButton.target = self
        chrome.terminalButton.action = #selector(toolbarTerminalAction(_:))
        chrome.terminalButton.onRightMouseDown = { [weak self] event in
            self?.showToolbarTerminalMenu(for: self?.chromeBar.terminalButton, event: event)
        }

        chrome.searchButton.target = self
        chrome.searchButton.action = #selector(showSearchPanelClicked(_:))

        chrome.cleanerButton.target = self
        chrome.cleanerButton.action = #selector(showCleanerAction)

        chrome.moreButton.target = self
        chrome.moreButton.action = #selector(showActionMenu(_:))

        chrome.layoutButton.target = self
        chrome.layoutButton.action = #selector(showLayoutMenu(_:))

        viewModeView.onPick = { [weak self] mode in
            self?.pane()?.viewMode = mode
            self?.syncToolbarViewMode()
        }

        groupModeView.onPick = { [weak self] mode in
            self?.pane()?.applyGroup(mode)
            self?.syncToolbarGroupMode()
        }

        let dragStrip = ChromeDragStrip()
        dragStrip.translatesAutoresizingMaskIntoConstraints = false
        dragStrip.onDragArea = { [weak self] event in
            self?.handleChromeDrag(event)
        }
        container.addSubview(dragStrip)

        NSLayoutConstraint.activate([
            chrome.topAnchor.constraint(equalTo: container.topAnchor),
            chrome.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: 1),
            chrome.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            chrome.heightAnchor.constraint(equalToConstant: Theme.chromeHeight),

            dragStrip.topAnchor.constraint(equalTo: container.topAnchor),
            dragStrip.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            dragStrip.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            dragStrip.heightAnchor.constraint(equalToConstant: Theme.chromeHeight)
        ])

        syncToolbarViewMode()
        syncToolbarGroupMode()
        updateNavTitle()
        updateLayoutButton()
    }

    // MARK: - 窗口与交互

    /// 鼠标侧键前进 / 后退（Button 3 为后退，Button 4 为前进，与浏览器及系统标准一致）
    func handleMouseNavigation(buttonNumber: Int, location: NSPoint? = nil) {
        if let location, let win = window {
            if let hit = win.contentView?.hitTest(location) {
                for pane in workspace.panes {
                    if hit.isDescendant(of: pane) {
                        workspace.setFocused(pane)
                        break
                    }
                }
            }
        }
        if buttonNumber == 3 {
            goBackAction()
        } else if buttonNumber == 4 {
            goForwardAction()
        }
    }

    private func handleChromeDrag(_ event: NSEvent) {
        if event.clickCount == 2 {
            window?.zoom(nil)
            return
        }
        window?.performDrag(with: event)
    }

    func pane() -> PaneView? { workspace.focusedPane }

    func syncToolbarViewMode() {
        guard let viewModeView, let mode = workspace.focusedPane?.viewMode else { return }
        viewModeView.setSelected(mode)
    }

    func syncToolbarGroupMode() {
        guard let groupModeView, let mode = workspace.focusedPane?.groupMode else { return }
        groupModeView.setSelected(mode)
    }

    func updateNavTitle() {
        guard let navView else { return }
        guard let pane = workspace.focusedPane else {
            navView.setTitle("")
            return
        }
        let folder = pane.displayedFolderName
        navView.setTitle(folder)
        navView.setBackEnabled(pane.canGoBack)
        navView.setForwardEnabled(pane.canGoForward)
    }

    func updateLayoutButton() {
        let mode = workspace.mode
        layoutButton?.image = mode.icon
        layoutButton?.toolTip = "布局：\(mode.title)"
    }

    func toggleSidebar() {
        sidebar.isHidden.toggle()
        sidebarSplitterRef?.isHidden = sidebar.isHidden
    }

    @objc func togglePreviewAction() {
        pane()?.togglePreviewPane()
    }

    func nextPane() {
        guard workspace.panes.count > 1 else { return }
        let panes = workspace.panes
        guard let current = workspace.focusedPane,
              let index = panes.firstIndex(where: { $0 === current }) else {
            workspace.setFocused(panes.first)
            return
        }
        workspace.setFocused(panes[(index + 1) % panes.count])
    }

    func setLayoutMode(_ mode: LayoutMode) {
        workspace.setMode(mode)
        updateLayoutButton()
    }

    func isSidebarFocused() -> Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: sidebar)
    }

    // MARK: - 跨窗格通知响应

    @objc private func handleOpenInOtherPane(_ note: Notification) {
        guard let win = self.window, win.isKeyWindow else { return }
        guard let url = note.object as? URL else { return }
        workspace.openInOtherPane(url)
    }

    @objc private func handleLocateInOtherPane(_ note: Notification) {
        guard let win = self.window, win.isKeyWindow else { return }
        guard let url = note.object as? URL else { return }
        workspace.locateInOtherPane(url)
    }

    // MARK: - 布局弹出菜单

    @objc func showLayoutMenu(_ sender: NSButton) {
        if let layoutPicker {
            layoutPicker.close()
            return
        }
        let picker = LayoutPickerController(selected: workspace.mode)
        picker.onPick = { [weak self] mode in
            guard let self else { return }
            self.workspace.setMode(mode)
            self.updateLayoutButton()
        }
        picker.onDismiss = { [weak self] in self?.layoutPicker = nil }
        layoutPicker = picker
        if let win = window {
            picker.show(anchoredTo: sender, in: win)
        }
    }

    // MARK: - 搜索浮层

    func openSearchPanel(isCurrentFolder: Bool) {
        guard let win = window else { return }
        if let controller = searchController {
            if controller.isVisible {
                controller.setScope(isCurrentFolder: isCurrentFolder)
                return
            }
            controller.setScope(isCurrentFolder: isCurrentFolder)
            controller.show(anchoredTo: searchButton, in: win)
            return
        }
        let controller = SearchPanelController()
        controller.currentFolderProvider = { [weak self] in
            self?.workspace.focusedPane?.currentURL ?? FileManager.default.homeDirectoryForCurrentUser
        }
        controller.onPick = { [weak self] url in
            guard let self else { return }
            if let pane = self.workspace.focusedPane ?? self.workspace.panes.first {
                pane.activate()
                pane.reveal(url)
            }
        }
        controller.onOpenSettings = {
            AppDelegate.shared?.showSettings(category: SettingsCategory.search.rawValue)
        }
        searchController = controller
        controller.setScope(isCurrentFolder: isCurrentFolder)
        controller.show(anchoredTo: searchButton, in: win)
    }

    @objc private func showSearchPanelClicked(_ sender: NSButton) {
        if let controller = searchController, controller.isVisible {
            controller.close()
            return
        }
        openSearchPanel(isCurrentFolder: false)
    }

    // MARK: - 空间清理

    @objc func showCleanerAction() {
        let target: URL?
        if let p = pane(), !p.isVirtualView {
            target = p.activeDirectoryURL
        } else {
            target = nil
        }
        CleanerWindowController.shared.show(targetFolder: target) { [weak self] url in
            guard let self else { return }
            self.window?.makeKeyAndOrderFront(nil)
            if let pane = self.workspace.focusedPane ?? self.workspace.panes.first {
                pane.locate(url)
            }
        }
    }

    // MARK: - 显示选项 Popover

    func showDisplayOptions() {
        guard let win = window else { return }
        if let popover = displayOptionsPopover, popover.isShown {
            popover.performClose(nil)
            return
        }
        let controller = DisplayOptionsViewController(iconSize: AppSettings.gridIconSize,
                                                     rowHeight: AppSettings.listRowHeight,
                                                     showHidden: AppSettings.showHidden)
        controller.onIconSize = { [weak self] size in
            AppSettings.gridIconSize = size
            self?.workspace.applyIconSize(size)
        }
        controller.onRowHeight = { [weak self] height in
            AppSettings.listRowHeight = height
            self?.workspace.applyRowHeight(height)
        }
        controller.onShowHidden = { [weak self] show in
            AppSettings.showHidden = show
            self?.workspace.reloadAll()
        }

        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        popover.contentSize = NSSize(width: 264, height: 226)
        if let anchor = moreButton {
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        } else if let content = win.contentView {
            popover.show(relativeTo: content.bounds, of: content, preferredEdge: .minY)
        }
        displayOptionsPopover = popover
    }

    // MARK: - 工具栏终端按钮菜单

    @objc private func toolbarTerminalAction(_ sender: NSButton) {
        pane()?.openCurrentDirectoryInTerminal()
    }

    func showToolbarTerminalMenu(for button: NSButton?, event: NSEvent?) {
        guard let button, let win = button.window else { return }
        let current = TerminalManager.shared.currentTerminal()
        let installed = TerminalManager.shared.scanInstalledTerminals()

        let menu = NSMenu()
        menu.autoenablesItems = false

        let header = NSMenuItem(title: "快速打开终端".localized, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        for term in installed {
            let isCurrent = term.id == current.id
            let item = NSMenuItem(
                title: String(format: "在“%@”中打开".localized, term.displayName) + (isCurrent ? " (默认)".localized : ""),
                action: #selector(toolbarTerminalPicked(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = term
            item.image = term.icon
            item.state = isCurrent ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())
        let prefItem = NSMenuItem(title: "设置默认终端…".localized, action: #selector(openTerminalPreferencesAction), keyEquivalent: "")
        prefItem.target = self
        menu.addItem(prefItem)

        let onScreen = win.convertToScreen(button.convert(button.bounds, to: nil))
        menu.popUp(positioning: nil,
                   at: NSPoint(x: onScreen.minX, y: onScreen.minY - 6),
                   in: nil)
    }

    @objc private func toolbarTerminalPicked(_ sender: NSMenuItem) {
        guard let term = sender.representedObject as? InstalledTerminal else { return }
        pane()?.launchInTerminal(term)
    }

    @objc private func openTerminalPreferencesAction() {
        AppDelegate.shared?.showSettings(category: SettingsCategory.general.rawValue)
    }

    // MARK: - 顶部「更多」菜单

    @objc func showActionMenu(_ sender: NSButton) {
        guard let pane = workspace.focusedPane, let win = sender.window else { return }
        let menu = makeActionMenu(for: pane)
        let onScreen = win.convertToScreen(sender.convert(sender.bounds, to: nil))
        menu.popUp(positioning: nil,
                   at: NSPoint(x: onScreen.minX, y: onScreen.minY - 6),
                   in: nil)
    }

    private func makeActionMenu(for pane: PaneView) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let newFolder = NSMenuItem(title: "新建文件夹".localized, action: #selector(newFolderAction), keyEquivalent: "")
        newFolder.target = self
        newFolder.isEnabled = !pane.isTagView
        menu.addItem(newFolder)

        let openOther = NSMenuItem(title: "在新窗格中打开".localized, action: #selector(openSelectionInOtherPane), keyEquivalent: "")
        openOther.target = self
        openOther.isEnabled = workspace.panes.count > 1
        menu.addItem(openOther)

        menu.addItem(.separator())

        let info = NSMenuItem(title: "显示简介".localized, action: #selector(infoAction), keyEquivalent: "")
        info.target = self
        menu.addItem(info)

        let qlTitle = String(format: "快速查看“%@”".localized, pane.menuTargetName)
        let quickLook = NSMenuItem(title: qlTitle,
                                   action: #selector(quickLookAction),
                                   keyEquivalent: "")
        quickLook.target = self
        quickLook.isEnabled = !(pane.isTagView && pane.currentSelection().isEmpty)
        menu.addItem(quickLook)

        let currentTerm = TerminalManager.shared.currentTerminal()
        let termItem = NSMenuItem(title: String(format: "在“%@”中打开".localized, currentTerm.displayName),
                                  action: #selector(terminalAction),
                                  keyEquivalent: "")
        termItem.target = self
        menu.addItem(termItem)

        menu.addItem(.separator())

        let groupItem = NSMenuItem(title: "分组方式".localized, action: nil, keyEquivalent: "")
        let groupMenu = NSMenu()
        groupMenu.autoenablesItems = false
        for (idx, mode) in GroupMode.allCases.enumerated() {
            if idx == 1 { groupMenu.addItem(.separator()) }
            let item = NSMenuItem(title: mode.title, action: #selector(groupPicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = mode == pane.groupMode ? .on : .off
            groupMenu.addItem(item)
        }
        groupItem.submenu = groupMenu
        menu.addItem(groupItem)

        let sortItem = NSMenuItem(title: "排序方式".localized, action: nil, keyEquivalent: "")
        let sortMenu = NSMenu()
        sortMenu.autoenablesItems = false
        for field in SortField.allCases {
            let item = NSMenuItem(title: field.title, action: #selector(sortPicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = field.rawValue
            item.state = field == pane.sortField ? .on : .off
            sortMenu.addItem(item)
        }
        sortMenu.addItem(.separator())
        let asc = NSMenuItem(title: "升序".localized, action: #selector(orderPicked(_:)), keyEquivalent: "")
        asc.target = self
        asc.representedObject = "asc"
        asc.state = pane.ascending ? .on : .off
        sortMenu.addItem(asc)
        let desc = NSMenuItem(title: "降序".localized, action: #selector(orderPicked(_:)), keyEquivalent: "")
        desc.target = self
        desc.representedObject = "desc"
        desc.state = pane.ascending ? .off : .on
        sortMenu.addItem(desc)
        sortItem.submenu = sortMenu
        menu.addItem(sortItem)

        let options = NSMenuItem(title: "查看显示选项…".localized, action: #selector(showDisplayOptionsClicked), keyEquivalent: "")
        options.target = self
        menu.addItem(options)

        let settingsItem = NSMenuItem(title: "设置与权限管理…".localized, action: #selector(showSettingsClicked), keyEquivalent: "")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let connectServerItem = NSMenuItem(title: "连接服务器…".localized, action: #selector(connectServerClicked), keyEquivalent: "")
        connectServerItem.target = self
        menu.addItem(connectServerItem)

        #if !APP_STORE
        let updateItem = NSMenuItem(title: "检查更新…".localized, action: #selector(checkForUpdatesClicked), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)
        #endif

        menu.addItem(.separator())

        let hidden = NSMenuItem(title: AppSettings.showHidden ? "隐藏隐藏文件".localized : "显示隐藏文件".localized,
                                action: #selector(toggleHiddenClicked),
                                keyEquivalent: "")
        hidden.target = self
        menu.addItem(hidden)

        let refresh = NSMenuItem(title: "刷新".localized, action: #selector(refreshAction), keyEquivalent: "")
        refresh.target = self
        menu.addItem(refresh)

        menu.addItem(.separator())

        let layoutItem = NSMenuItem(title: "布局".localized, action: nil, keyEquivalent: "")
        let layoutMenu = NSMenu()
        layoutMenu.autoenablesItems = false
        for mode in LayoutMode.allCases {
            let item = NSMenuItem(title: mode.title, action: #selector(layoutMenuItemPicked(_:)), keyEquivalent: "")
            item.target = self
            item.image = mode.icon
            item.representedObject = mode.rawValue
            item.state = mode == workspace.mode ? .on : .off
            layoutMenu.addItem(item)
        }
        layoutItem.submenu = layoutMenu
        menu.addItem(layoutItem)

        return menu
    }

    // MARK: - 菜单动作分派

    @objc func newFolderAction() { pane()?.createFolder() }
    @objc func renameAction() { pane()?.renameSelected() }
    @objc func trashAction() { pane()?.trashSelected() }
    @objc func duplicateAction() { pane()?.contextDuplicate() }
    @objc func infoAction() { pane()?.showInfo() }
    @objc func refreshAction() { pane()?.reload() }
    @objc func terminalAction() { pane()?.openInTerminal() }
    @objc func quickLookAction() { pane()?.requestQuickLook() }
    @objc func copyPathAction() { pane()?.copyPath() }
    @objc func revealAction() { pane()?.revealInFinder() }
    @objc func goUpAction() { pane()?.goUp() }
    @objc func goBackAction() { pane()?.goBack() }
    @objc func goForwardAction() { pane()?.goForward() }
    @objc func editPathAction() { pane()?.beginEditingPath() }
    @objc func listModeAction() { pane()?.viewMode = .list }
    @objc func iconModeAction() { pane()?.viewMode = .icons }
    @objc func columnModeAction() { pane()?.viewMode = .columns }
    @objc func galleryModeAction() { pane()?.viewMode = .gallery }

    @objc func openSelectionInOtherPane() {
        guard let pane = pane() else { return }
        let url = pane.currentSelection().first?.url ?? pane.currentURL
        workspace.openInOtherPane(url)
    }

    @objc private func showDisplayOptionsClicked() {
        showDisplayOptions()
    }

    @objc private func showSettingsClicked() {
        AppDelegate.shared?.showSettings()
    }

    @objc private func connectServerClicked() {
        AppDelegate.shared?.showConnectServerWindow(initialEntry: nil)
    }

    #if !APP_STORE
    @objc private func checkForUpdatesClicked() {
        UpdateChecker.shared.checkForUpdates(isUserInitiated: true)
    }
    #endif

    @objc private func toggleHiddenClicked() {
        AppSettings.showHidden.toggle()
        workspace.reloadAll()
    }

    @objc private func layoutMenuItemPicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = LayoutMode(rawValue: raw) else { return }
        setLayoutMode(mode)
    }

    @objc func sortPicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let field = SortField(rawValue: raw) else { return }
        pane()?.applySort(field)
    }

    @objc func orderPicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        pane()?.applyAscending(raw == "asc")
    }

    @objc func groupPicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = GroupMode(rawValue: raw) else { return }
        pane()?.applyGroup(mode)
    }

    // MARK: - Quick Look

    func toggleQuickLook(for pane: PaneView) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible {
            panel.orderOut(nil)
            window?.makeKey()
            return
        }
        updateQuickLookItems(for: pane)
        panel.dataSource = self
        panel.delegate = self
        // 保持焦点仍在主窗口列表/图标/分栏/画廊上，按上下左右方向键可直接切换文件并同步刷新预览
        panel.orderFront(nil)
        panel.reloadData()
        window?.makeKey()
    }

    func refreshQuickLookIfVisible(for pane: PaneView) {
        guard QLPreviewPanel.sharedPreviewPanelExists(),
              let panel = QLPreviewPanel.shared(),
              panel.isVisible else { return }
        updateQuickLookItems(for: pane)
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
    }

    private func updateQuickLookItems(for pane: PaneView) {
        let selection = pane.currentSelection().map { $0.url }
        previewItems = selection.isEmpty ? [pane.currentURL] : selection
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown else { return false }
        let code = event.keyCode
        // 即便用户点过预览浮窗使其成为焦点，方向键仍转发给主窗口列表切换文件并联动预览
        if code == 123 || code == 124 || code == 125 || code == 126 {
            window?.makeKey()
            if let responder = window?.firstResponder {
                responder.keyDown(with: event)
            }
            return true
        }
        if code == 49 || code == 53 { // Space / Esc
            panel.orderOut(nil)
            window?.makeKey()
            return true
        }
        return false
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        previewItems.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        guard index < previewItems.count else { return nil }
        return previewItems[index] as NSURL
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        workspace.saveState()
        if let frame = window?.frame {
            AppSettings.windowFrame = NSStringFromRect(frame)
        }
        NotificationCenter.default.removeObserver(self)
        AppDelegate.shared?.removeWindowController(self)
    }

    func windowDidResize(_ notification: Notification) {
        if let frame = window?.frame {
            AppSettings.windowFrame = NSStringFromRect(frame)
        }
    }

    func windowDidMove(_ notification: Notification) {
        if let frame = window?.frame {
            AppSettings.windowFrame = NSStringFromRect(frame)
        }
    }
}
