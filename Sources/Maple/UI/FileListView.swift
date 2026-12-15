import AppKit
import QuartzCore

/// 拖拽分隔线时实际改变宽度的目标：名称列，或某一数据列。
/// 左对齐布局下，抓住两条列之间的分隔线，改的是「左侧」那一列（与访达一致）。
enum ResizableColumn: Equatable {
    case name
    case column(ListColumn)
}

/// 列表视图：访达式分层列表。
/// 文件夹左侧带展开三角，点三角就地展开子目录（树形结构），双击仍然进入目录。
final class FileListView: NSView {

    var onOpen: ((FileItem) -> Void)?
    var onSelectionChange: ((Set<URL>) -> Void)?
    var onActivate: (() -> Void)?
    var onSortChange: ((SortField) -> Void)?
    var keyHandler: ((NSEvent) -> Bool)?
    var menuProvider: ((FileItem?) -> NSMenu?)?
    var onFileRenamed: ((URL, URL) -> Void)?
    var onLocateItem: ((FileItem) -> Void)?
    var currentFolderURL: URL? {
        didSet {
            if oldValue?.standardizedFileURL.path != currentFolderURL?.standardizedFileURL.path {
                sizeScope.cancel()
                sizeScope = SizeCalculationScope()
            }
        }
    }
    fileprivate var sizeScope = SizeCalculationScope()
    var onDropFiles: (([URL], URL, Bool) -> Void)?

    /// 搜索/跨目录视图时允许鼠标悬停行右侧显示「定位到所在文件夹」小按钮
    var showLocateButtonOnHover: Bool = false {
        didSet {
            if !showLocateButtonOnHover {
                updateHoveredRow(atWindowPoint: nil)
            }
        }
    }
    private var hoveredLocateRow: Int = -1

    /// 触摸板双指左右滑动手势回调（右滑回退上一级 / 历史后退，左滑历史前进）。
    var canSwipeBack: (() -> Bool)?
    var canSwipeForward: (() -> Bool)?
    var onSwipeBack: (() -> Void)?
    var onSwipeForward: (() -> Void)?

    static var trailingInset: CGFloat { ViewLayoutMetrics.List.trailingInset }
    /// 单元格内图标相对展开三角右侧的间距
    static var rowIconInset: CGFloat { ViewLayoutMetrics.List.rowIconInset }
    /// 名称列单元格内部坐标：图标左沿
    static var nameIconX: CGFloat { ViewLayoutMetrics.List.rowIconInset }
    /// 名称列单元格内部坐标：文件名左沿
    static var nameTextX: CGFloat { nameIconX + ViewLayoutMetrics.Row.defaultIconSize + ViewLayoutMetrics.Row.iconTextGap }
    /// 表头「名称」在列表坐标中的左沿（与访达一致）
    static var headerNameX: CGFloat { 12 }
    /// 名称列至少要留出的宽度
    static let minNameWidth: CGFloat = 108
    /// 名称列自动适配时持久化保存的上限（防止全屏适配后切小窗名称列过长）
    static let autoFitMaxNameWidth: CGFloat = 420
    /// 名称列允许的最大宽度上限（手动拖拽与宽屏动态铺满均不设硬限制）
    static let maxNameWidth: CGFloat = 10000
    /// 最右侧列分隔线右侧预留的空白区（既缓冲拖拽，也支持像 Windows 列表一样按住批量框选）
    static let trailingBreathingSpace: CGFloat = 32

    /// 表头与列表行共用的列布局：名称列在左，其余列向右依次按各自独立宽度排开，
    /// 超出可视宽度时支持水平滚动。
    struct ColumnLayout {
        var nameRect: NSRect = .zero
        var entries: [(column: ListColumn, rect: NSRect)] = []
        var totalWidth: CGFloat {
            entries.last?.rect.maxX ?? nameRect.maxX
        }
    }

    /// 某一列允许的宽度范围（仅限制最小宽度，最大宽度无上限）。
    struct WidthRange {
        let min: CGFloat
        let max: CGFloat
        /// 光标方向：1 = 只能往右拖（已到最小宽），-1 = 只能往左拖（已到最大宽），0 = 双向。
        func direction(for width: CGFloat) -> Int {
            if width <= min + 0.5 { return 1 }
            if width >= max - 0.5 { return -1 }
            return 0
        }
    }

    /// 一条可拖动的列分隔线：文档坐标位置 x，以及它**左侧**被调整宽度的列。
    struct ColumnDivider {
        let target: ResizableColumn
        let x: CGFloat
        let isRightmost: Bool
    }

    /// 拖拽过程中的临时列宽：先在内存里改，松手才落盘（避免每个鼠标事件都写 UserDefaults）。
    private var sessionWidths: [String: CGFloat] = [:]
    private var sessionNameWidth: CGFloat?
    /// 仅在点击「自动适配所有列宽」后开启：宽窗口下视觉上将剩余空间临时补给名称列（不写盘）；
    /// 一旦用户手动拖拽任意列分隔线即关闭，彻底杜绝松手后列宽回弹。
    private var fillViewportWithName: Bool = false

    /// 当前生效的名称列宽。
    private var nameWidth: CGFloat { sessionNameWidth ?? AppSettings.nameColumnWidth }
    /// 当前生效的某列宽度（拖拽中的临时值优先）。
    private func width(of column: ListColumn) -> CGFloat {
        sessionWidths[column.rawValue] ?? column.width
    }

    /// 列表图标尺寸（由右下角自适应滑块调节，16~32）
    var iconSize: CGFloat = AppSettings.listIconSize {
        didSet {
            guard oldValue != iconSize else { return }
            reloadDataPreservingSelection()
        }
    }

    func applyListSize(iconSize: CGFloat) {
        self.iconSize = iconSize
        self.rowHeight = ViewLayoutMetrics.List.rowHeight(for: iconSize)
        outline.rowHeight = self.rowHeight
        reloadDataPreservingSelection()
    }

    /// 用户勾选要显示的列（按固定顺序排列）。
    static var selectedColumns: [ListColumn] {
        let enabled = Set(AppSettings.visibleColumns)
        return ListColumn.allCases.filter { enabled.contains($0.rawValue) }
    }

    /// 可见的数据列：完整展示用户勾选的所有列，不再因窗口变窄而隐藏列（过长时可左右滑动）。
    private func visibleColumns() -> [ListColumn] {
        Self.selectedColumns
    }

    /// 计算列布局（左对齐）：名称列与各数据列均使用各自独立的持久化宽度；
    /// 当可视区域比所有列总宽更宽且未在手动拖拽时，临时将右侧多余宽度动态补给名称列（仅视觉铺满，不写死到配置），
    /// 切回小窗口或分屏时自动恢复紧凑宽度。
    private func makeLayout(columns: [ListColumn]) -> ColumnLayout {
        let baseNameW = min(Self.maxNameWidth, max(Self.minNameWidth, nameWidth))
        let colWidths = columns.map { min($0.maxWidth, max($0.minWidth, width(of: $0))) }
        let otherTotal = colWidths.reduce(0, +)
        let available = max(0, scroll.contentView.bounds.width - Self.trailingBreathingSpace)

        let nameW: CGFloat
        if fillViewportWithName && resizeSession == nil && baseNameW + otherTotal < available {
            nameW = min(Self.maxNameWidth, max(Self.minNameWidth, floor(available - otherTotal)))
        } else {
            nameW = baseNameW
        }

        var x = nameW
        var entries: [(column: ListColumn, rect: NSRect)] = []
        for (idx, column) in columns.enumerated() {
            let columnWidth = colWidths[idx]
            entries.append((column, NSRect(x: x, y: 0, width: columnWidth, height: 0)))
            x += columnWidth
        }
        return ColumnLayout(nameRect: NSRect(x: 0, y: 0, width: nameW, height: 0),
                            entries: entries)
    }

    /// 某一列允许的宽度范围：仅保留最小宽度限制，最大宽度无限制，且不随窗口宽度或其他列变化而受限。
    fileprivate func widthRange(for target: ResizableColumn) -> WidthRange {
        switch target {
        case .name:
            return WidthRange(min: Self.minNameWidth, max: Self.maxNameWidth)
        case .column(let column):
            return WidthRange(min: column.minWidth, max: column.maxWidth)
        }
    }

    /// 目标列当前的实际宽度。
    fileprivate func currentWidth(of target: ResizableColumn) -> CGFloat {
        switch target {
        case .name:
            return columnLayout.nameRect.width > 0 ? columnLayout.nameRect.width : max(Self.minNameWidth, nameWidth)
        case .column(let column):
            return columnLayout.entries.first { $0.column == column }?.rect.width ?? max(column.minWidth, width(of: column))
        }
    }

    /// 当前列表水平滚动偏移量（文档左边缘相对可视区域左边缘的偏移）。
    fileprivate var scrollOffsetX: CGFloat {
        scroll.contentView.bounds.origin.x
    }

    /// 列表的滚动视图（分隔线层转发滚轮事件用）。
    fileprivate var listScrollView: NSScrollView { scroll }

    /// 分组标题行
    final class GroupNode: NSObject {
        let title: String
        let count: Int

        init(title: String, count: Int) {
            self.title = title
            self.count = count
        }
    }

    /// 树节点：children 为 nil 表示还没读取过子目录。
    /// 节点对象在刷新（`update(sections:)`）时按路径复用：NSOutlineView 以对象身份记录展开状态，
    /// 复用节点后 `reloadData()` 不会把已展开的文件夹收起（实测：换新对象会整体收起且不发任何折叠通知）。
    private final class FileNode: NSObject {
        private(set) var item: FileItem
        var children: [FileNode]?
        /// 目录里是否有内容（空目录不显示展开三角，与访达一致）
        private var expandable: Bool?

        init(item: FileItem) {
            self.item = item
        }

        /// 复用节点时刷新元数据（修改日期、标签、大小等），并重置「是否可展开」缓存。
        func refresh(with newItem: FileItem) {
            item = newItem
            expandable = nil
        }

        func isExpandable() -> Bool {
            if let children, !children.isEmpty { return true }
            if let expandable { return expandable }
            guard item.isNavigable else {
                expandable = false
                return false
            }
            let result = Self.directoryHasVisibleEntry(atPath: item.url.path, showHidden: AppSettings.showHidden)
            expandable = result
            return result
        }

        /// 使用底层 POSIX opendir/readdir 探测目录是否包含至少一个可见子项，零数组分配，遇到首个有效项立即返回。
        private static func directoryHasVisibleEntry(atPath path: String, showHidden: Bool) -> Bool {
            guard let dir = opendir(path) else { return false }
            defer { closedir(dir) }
            while let entry = readdir(dir) {
                let nameLen = Int(entry.pointee.d_namlen)
                guard nameLen > 0 else { continue }
                let isVisible: Bool = withUnsafePointer(to: entry.pointee.d_name) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: nameLen) { cStr in
                        if cStr[0] == 46 { // '.'
                            if nameLen == 1 { return false }
                            if nameLen == 2 && cStr[1] == 46 { return false }
                            return showHidden
                        }
                        return true
                    }
                }
                if isVisible { return true }
            }
            return false
        }
    }

    private let header = ListHeaderBar()
    /// 列分隔线层：唯一绘制列间竖线的地方，并统一处理拖拽改宽
    /// （表头和列表正文里的竖线都能拖）。
    private let dividerLayer = ColumnDividerLayer()
    private let scroll = IconScrollView()
    private let outline = KeyOutlineView()
    var outlineView: NSOutlineView { outline }
    private let swipeBadge = SwipeIndicatorBadge()
    private let dropHighlightView = DropTargetOverlay()
    private weak var highlightedDropRowView: NSTableRowView?
    private let swipeTriggerThreshold: CGFloat = 128
    private var badgeLeadingConstraint: NSLayoutConstraint!
    private var badgeCenterYConstraint: NSLayoutConstraint!
    private var topLevel: [Any] = []
    private var sections: [FileSection] = []
    private var collapseState = GroupCollapseState()
    /// 展开状态按路径记住，刷新/排序后仍然保持
    private var expandedPaths: Set<String> = []
    /// 当前列布局：表头、列分隔线、行内单元格共用同一套文档坐标（列表文档左沿为 0）。
    fileprivate var columnLayout = ColumnLayout()
    /// 实际数据列总宽度（右侧超出此宽度部分为独立空白区，不随行高亮）
    var contentColumnsWidth: CGFloat { columnLayout.totalWidth }
    /// 搜索栏开启「显示路径」时，记录搜索基准目录；非 nil 时在文件名右侧显示中间省略的相对路径。
    var showPathBaseURL: URL? {
        didSet {
            guard oldValue?.standardizedFileURL.path != showPathBaseURL?.standardizedFileURL.path else { return }
            reloadDataPreservingSelection()
        }
    }

    fileprivate func relativePathSuffix(for item: FileItem) -> String? {
        guard let baseURL = showPathBaseURL else { return nil }
        let basePath = baseURL.standardizedFileURL.path
        let parentPath = item.url.deletingLastPathComponent().standardizedFileURL.path
        let rootName = baseURL.lastPathComponent.isEmpty ? "/" : baseURL.lastPathComponent
        if parentPath == basePath {
            return rootName
        }
        let prefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
        if parentPath.hasPrefix(prefix) {
            let rel = String(parentPath.dropFirst(prefix.count))
            return rel.isEmpty ? rootName : "\(rootName)/\(rel)"
        }
        return (parentPath as NSString).abbreviatingWithTildeInPath
    }

    override func layout() {
        super.layout()
        let previous = columnLayout.entries.map { $0.column }
        let previousTotalWidth = columnLayout.totalWidth
        let columns = visibleColumns()
        columnLayout = makeLayout(columns: columns)
        updateDocumentWidth()
        let offsetX = scrollOffsetX
        header.scrollOffsetX = offsetX
        header.apply(layout: columnLayout, sort: sortField, ascending: ascending)
        dividerLayer.scrollOffsetX = offsetX
        dividerLayer.apply(layout: columnLayout)
        if abs(columnLayout.totalWidth - previousTotalWidth) > 0.5 {
            outline.enumerateAvailableRowViews { rowView, _ in
                rowView.needsDisplay = true
            }
        }
        if previous != columns {
            // 列集合变了：让复用的单元格按新列数重排，同时保留当前选中态
            reloadDataPreservingSelection()
        }
        // 窗口变宽变窄时列位置会变，行内内容要跟着重排
        relayoutVisibleCells()
    }

    var sortField: SortField = .name {
        didSet {
            header.apply(layout: columnLayout, sort: sortField, ascending: ascending)
            invalidateChildren()
        }
    }
    var ascending: Bool = true {
        didSet {
            header.apply(layout: columnLayout, sort: sortField, ascending: ascending)
            invalidateChildren()
        }
    }

    /// 行高（「查看显示选项」可调）。
    var rowHeight: CGFloat = AppSettings.listRowHeight {
        didSet {
            guard oldValue != rowHeight else { return }
            outline.rowHeight = rowHeight
            reloadDataPreservingSelection()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - 构建

    private func setup() {
        wantsLayer = true
        layer?.masksToBounds = true

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
        column.resizingMask = .autoresizingMask
        outline.wantsLayer = true
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .fullWidth
        outline.rowHeight = rowHeight
        outline.indentationPerLevel = 16
        outline.indentationMarkerFollowsCell = true
        // 让唯一的一列撑满整个列表文档宽度：支持列宽无上限时横向滚动，点右侧列也能正常选中行。
        outline.autoresizesOutlineColumn = false
        // 斑马线用系统自带的交替行底色与自定义行绘制联动：根据偏好设置控制
        outline.usesAlternatingRowBackgroundColors = AppSettings.showZebraStripes
        outline.backgroundColor = .controlBackgroundColor
        outline.allowsMultipleSelection = true
        outline.allowsEmptySelection = true
        outline.allowsColumnReordering = false
        outline.columnAutoresizingStyle = .noColumnAutoresizing
        outline.selectionHighlightStyle = .regular
        outline.focusRingType = .none
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(handleDoubleClick)
        outline.keyHandler = { [weak self] event in self?.keyHandler?(event) ?? false }
        outline.menuProvider = { [weak self] event in
            guard let self else { return nil }
            if let event {
                let point = self.outline.convert(event.locationInWindow, from: nil)
                let row = self.outline.row(at: point)
                let item = (row >= 0) ? self.item(at: row) : nil
                return self.menuProvider?(item)
            } else {
                return self.menuProvider?(nil)
            }
        }
        outline.onTriggerRename = { [weak self] row in self?.startRename(at: row) }
        outline.setAccessibilityLabel("文件列表")
        outline.draggingDestinationFeedbackStyle = .none
        outline.setDraggingSourceOperationMask(.every, forLocal: true)
        outline.setDraggingSourceOperationMask(.every, forLocal: false)
        outline.onDropHighlightClear = { [weak self] in
            self?.clearDropHighlight()
        }
        outline.onFallbackValidateDrop = { [weak self] sender in
            guard let self, let destURL = self.currentFolderURL else { return [] }
            guard FileOperations.canAcceptDrop(from: sender) else { return [] }
            let op = FileOperations.dragOperation(for: sender, destination: destURL)
            self.updateDropHighlight(targetRow: nil, active: !op.isEmpty)
            return op
        }
        outline.onFallbackPerformDrop = { [weak self] sender in
            self?.clearDropHighlight()
            guard let self, let destURL = self.currentFolderURL else { return false }
            let urls = FileOperations.readURLs(from: sender)
            if !urls.isEmpty {
                let isCopy = FileOperations.shouldCopy(for: sender, destination: destURL)
                self.onDropFiles?(urls, destURL, isCopy)
                return true
            }
            return FileOperations.receiveFilePromises(from: sender, into: destURL)
        }
        outline.urlsForRows = { [weak self] rows in
            guard let self else { return [] }
            return rows.compactMap { r in
                guard let node = self.outline.item(atRow: r) as? FileNode else { return nil }
                return node.item.url
            }
        }
        outline.isPointInName = { [weak self] row, point in
            guard let self, row >= 0, row < self.outline.numberOfRows else { return false }
            if let cell = self.outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? FileRowCell {
                return cell.isPointInName(point, in: self.outline)
            }
            return false
        }
        outline.isPointInTrailingBlank = { [weak self] point in
            guard let self else { return false }
            return point.x > self.columnLayout.totalWidth
        }
        outline.onToggleGroup = { [weak self] title in
            self?.onActivate?()
            self?.toggleGroupCollapse(title: title)
        }

        NotificationCenter.default.addObserver(forName: .zebraStripesDidChange, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.outline.usesAlternatingRowBackgroundColors = AppSettings.showZebraStripes
            self.outline.enumerateAvailableRowViews { rowView, _ in
                rowView.needsDisplay = true
            }
            self.outline.needsDisplay = true
            self.reloadDataPreservingSelection()
        }

        header.translatesAutoresizingMaskIntoConstraints = false
        header.wantsLayer = true
        header.onSort = { [weak self] field in self?.onSortChange?(field) }
        header.onContextMenu = { [weak self] in self?.makeColumnMenu() }
        addSubview(header)

        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = .controlBackgroundColor
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleClipBoundsDidChange(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scroll.contentView
        )
        scroll.onSwipeBegin = { [weak self] in
            self?.handleSwipeBegin()
        }
        scroll.canSwipe = { [weak self] in
            guard let self else { return false }
            return (self.canSwipeBack?() ?? false) || (self.canSwipeForward?() ?? false)
        }
        scroll.canSwipeDirection = { [weak self] isBack in
            guard let self else { return false }
            return isBack ? (self.canSwipeBack?() ?? false) : (self.canSwipeForward?() ?? false)
        }
        scroll.onSwipeChange = { [weak self] totalFingerDX in
            self?.handleSwipeChange(totalFingerDX: totalFingerDX)
        }
        scroll.onSwipeEnd = { [weak self] totalFingerDX, velocityX, cancelled in
            self?.handleSwipeEnd(totalFingerDX: totalFingerDX, velocityX: velocityX, cancelled: cancelled)
        }
        addSubview(scroll)

        // 分隔线层最后添加 → 画在最上层（表头与列表内容之上），
        // 这样列间竖线从头到尾只有这一条，且不受单元格/分组行影响。
        dividerLayer.translatesAutoresizingMaskIntoConstraints = false
        dividerLayer.wantsLayer = true
        dividerLayer.owner = self
        addSubview(dividerLayer)

        swipeBadge.translatesAutoresizingMaskIntoConstraints = false
        swipeBadge.alphaValue = 0
        swipeBadge.isHidden = true
        addSubview(swipeBadge)

        dropHighlightView.translatesAutoresizingMaskIntoConstraints = false
        dropHighlightView.isHidden = true
        addSubview(dropHighlightView)

        badgeLeadingConstraint = swipeBadge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -44)
        badgeCenterYConstraint = swipeBadge.centerYAnchor.constraint(equalTo: scroll.centerYAnchor)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 22),

            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),

            dropHighlightView.topAnchor.constraint(equalTo: scroll.topAnchor),
            dropHighlightView.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            dropHighlightView.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            dropHighlightView.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),

            dividerLayer.topAnchor.constraint(equalTo: topAnchor),
            dividerLayer.leadingAnchor.constraint(equalTo: leadingAnchor),
            dividerLayer.trailingAnchor.constraint(equalTo: trailingAnchor),
            dividerLayer.bottomAnchor.constraint(equalTo: bottomAnchor),

            badgeLeadingConstraint,
            badgeCenterYConstraint,
            swipeBadge.widthAnchor.constraint(equalToConstant: SwipeIndicatorBadge.diameter),
            swipeBadge.heightAnchor.constraint(equalToConstant: SwipeIndicatorBadge.diameter)
        ])

        header.apply(layout: columnLayout, sort: sortField, ascending: ascending)
    }

    @objc private func handleClipBoundsDidChange(_ notification: Notification) {
        let offsetX = scrollOffsetX
        if abs(header.scrollOffsetX - offsetX) > 0.05 {
            header.scrollOffsetX = offsetX
        }
        dividerLayer.scrollOffsetX = offsetX
        dividerLayer.needsDisplay = true
        window?.invalidateCursorRects(for: dividerLayer)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        outline.backgroundColor = .controlBackgroundColor
        scroll.backgroundColor = .controlBackgroundColor
        outline.enumerateAvailableRowViews { rowView, _ in
            rowView.needsDisplay = true
        }
        header.needsDisplay = true
        dividerLayer.needsDisplay = true
        needsDisplay = true
    }

    // MARK: - 触摸板丝滑左右滑动手势（右滑回退 / 左滑前进，Chrome 级阻尼与触发阈值）

    private func handleSwipeBegin() {
        outline.layer?.removeAllAnimations()
        header.layer?.removeAllAnimations()
        dividerLayer.layer?.removeAllAnimations()
        swipeBadge.layer?.removeAllAnimations()
        swipeBadge.resetScale(animated: false)
        swipeBadge.alphaValue = 0
        swipeBadge.isHidden = true
    }

    private func handleSwipeChange(totalFingerDX: CGFloat) {
        let canBack = canSwipeBack?() ?? false
        let canFwd = canSwipeForward?() ?? false
        guard canBack || canFwd else {
            swipeBadge.isHidden = true
            swipeBadge.alphaValue = 0
            return
        }
        let isBack = (totalFingerDX >= 0)
        let isRightSlide = isBack
        let allowed = isBack ? canBack : canFwd
        let absDX = abs(totalFingerDX)

        let maxVisualShift: CGFloat = allowed ? 44 : 10
        let damping: CGFloat = allowed ? 0.30 : 0.08
        let rawShift = absDX * damping
        let dampedShift = maxVisualShift * (1 - exp(-rawShift / max(1, maxVisualShift)))
        let signedShift = isRightSlide ? dampedShift : -dampedShift

        // 表头、中缝竖线、列表正文整体联动平移，保持 100% 相对位置对齐，绝不偏移割裂
        let t = CATransform3DMakeTranslation(signedShift, 0, 0)
        let op: Float = allowed ? Float(max(0.88, 1.0 - (absDX / swipeTriggerThreshold) * 0.08)) : 1.0

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outline.layer?.transform = t
        outline.layer?.opacity = op
        header.layer?.transform = t
        header.layer?.opacity = op
        dividerLayer.layer?.transform = t
        dividerLayer.layer?.opacity = op
        CATransaction.commit()

        guard allowed else {
            swipeBadge.isHidden = true
            swipeBadge.alphaValue = 0
            return
        }

        let progress = absDX / swipeTriggerThreshold
        let clamped = min(1.0, progress)
        let ready = absDX >= swipeTriggerThreshold

        swipeBadge.isHidden = false
        swipeBadge.configure(isBack: isBack, progress: progress, isArmed: ready)
        // 透明度从浅变深：0.0 渐进平滑过渡至 1.0
        swipeBadge.alphaValue = min(1.0, max(0.0, pow(clamped, 1.05)))

        let badgeD = SwipeIndicatorBadge.diameter
        let startMargin: CGFloat = 8
        let maxTravel: CGFloat = 26
        let currentTravel = min(maxTravel, absDX * 0.20)
        if isRightSlide {
            badgeLeadingConstraint.constant = startMargin + currentTravel
        } else {
            badgeLeadingConstraint.constant = bounds.width - badgeD - startMargin - currentTravel
        }
    }

    private func handleSwipeEnd(totalFingerDX: CGFloat, velocityX: CGFloat, cancelled: Bool) {
        let canBack = canSwipeBack?() ?? false
        let canFwd = canSwipeForward?() ?? false
        let isBack = (totalFingerDX >= 0)
        let isRightSlide = isBack
        let allowed = isBack ? canBack : canFwd
        let absDX = abs(totalFingerDX)
        let sameDirVelocity = isRightSlide ? velocityX : -velocityX

        let triggered = !cancelled && allowed && sameDirVelocity >= -1.5 && (
            absDX >= swipeTriggerThreshold ||
            (absDX >= swipeTriggerThreshold * 0.75 && sameDirVelocity > 18.0)
        )

        if triggered {
            onActivate?()
            if isBack {
                onSwipeBack?()
            } else {
                onSwipeForward?()
            }
            animateTransitionAfterTrigger(isBack: isBack)
        } else {
            animateCancelReset()
        }
    }

    private func animateTransitionAfterTrigger(isBack: Bool) {
        let entryOffset: CGFloat = isBack ? -36 : 36
        let layersToAnimate = [outline.layer, header.layer, dividerLayer.layer].compactMap { $0 }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in layersToAnimate {
            layer.transform = CATransform3DIdentity
            layer.opacity = 1.0
        }
        CATransaction.commit()

        for layer in layersToAnimate {
            let slide = CABasicAnimation(keyPath: "transform.translation.x")
            slide.fromValue = entryOffset
            slide.toValue = 0
            slide.duration = 0.20
            slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)

            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.65
            fade.toValue = 1.0
            fade.duration = 0.18
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)

            layer.add(slide, forKey: "swipeSlideIn")
            layer.add(fade, forKey: "swipeFadeIn")
        }

        hideSwipeBadgeAnimated(triggered: true)
    }

    private func animateCancelReset() {
        let layersToAnimate = [outline.layer, header.layer, dividerLayer.layer].compactMap { $0 }
        let currentX = (outline.layer?.value(forKeyPath: "transform.translation.x") as? CGFloat) ?? 0
        let currentOpacity = outline.layer?.opacity ?? 1.0

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in layersToAnimate {
            layer.transform = CATransform3DIdentity
            layer.opacity = 1.0
        }
        CATransaction.commit()

        if abs(currentX) > 0.5 {
            for layer in layersToAnimate {
                let spring = CABasicAnimation(keyPath: "transform.translation.x")
                spring.fromValue = currentX
                spring.toValue = 0
                spring.duration = 0.18
                spring.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1.0)
                layer.add(spring, forKey: "swipeCancelResetX")

                if currentOpacity < 0.99 {
                    let fade = CABasicAnimation(keyPath: "opacity")
                    fade.fromValue = currentOpacity
                    fade.toValue = 1.0
                    fade.duration = 0.15
                    layer.add(fade, forKey: "swipeCancelOpacity")
                }
            }
        }
        hideSwipeBadgeAnimated(triggered: false)
    }

    private func hideSwipeBadgeAnimated(triggered: Bool) {
        guard !swipeBadge.isHidden else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = triggered ? 0.14 : 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            swipeBadge.animator().alphaValue = 0
            if !triggered {
                swipeBadge.resetScale(animated: true)
            }
        }, completionHandler: { [weak self] in
            guard let self else { return }
            if self.swipeBadge.alphaValue == 0 {
                self.swipeBadge.isHidden = true
            }
        })
    }

    // MARK: - 数据

    func update(sections: [FileSection]) {
        let previous = selectedURLs()
        self.sections = sections
        collapseState.prune(keeping: sections)
        rebuildTopLevelNodes(restoring: previous)
    }

    private func toggleGroupCollapse(title: String) {
        let previous = selectedURLs()
        collapseState.toggle(title)
        rebuildTopLevelNodes(restoring: previous)
        onSelectionChange?(selectedURLs())
    }

    private func rebuildTopLevelNodes(restoring previousSelection: Set<URL>) {
        // 按路径收集旧节点以便复用：保持对象身份，已展开的文件夹在刷新后不会被 NSOutlineView 收起
        var pool: [String: FileNode] = [:]
        collectNodes(topLevel.compactMap { $0 as? FileNode }, into: &pool)

        var nodes: [Any] = []
        for section in sections {
            if !section.title.isEmpty {
                nodes.append(GroupNode(title: section.title, count: section.items.count))
                if collapseState.isCollapsed(section.title) {
                    continue
                }
            }
            nodes.append(contentsOf: section.items.map { reuseNode(for: $0, pool: pool) })
        }
        topLevel = nodes
        outline.reloadData()
        restoreExpansion()
        restoreSelection(previousSelection)
    }

    /// 搜索专用列表展示：纯粹展示当前搜索命中的条目，不显示父级别，且全部初始保持折叠（不展开），用户点击三角可手动就地展开
    func updateWithSearchResults(_ items: [FileItem]) {
        let previous = selectedURLs()
        self.sections = [FileSection(title: "", rank: 0, items: items)]
        self.expandedPaths.removeAll()
        self.topLevel = items.map { FileNode(item: $0) }
        outline.reloadData()
        restoreSelection(previous)
    }

    var items: [FileItem] { sections.flatMap { $0.items } }

    var selectedItems: [FileItem] {
        outline.selectedRowIndexes.compactMap { row in
            (outline.item(atRow: row) as? FileNode)?.item
        }
    }

    private func selectedURLs() -> Set<URL> { Set(selectedItems.map { $0.url }) }

    private func reloadDataPreservingSelection() {
        let previous = selectedURLs()
        let wasFirstResponder = (window?.firstResponder === outline)
        outline.reloadData()
        restoreExpansion()
        restoreSelection(previous)
        if wasFirstResponder, let window, window.firstResponder !== outline {
            window.makeFirstResponder(outline)
        }
    }

    private func restoreSelection(_ urls: Set<URL>) {
        guard !urls.isEmpty else { return }
        selectRows(matching: urls)
    }

    private func selectRows(matching urls: Set<URL>) {
        let paths = Set(urls.map { $0.standardizedFileURL.path })
        var indexes = IndexSet()
        for row in 0..<outline.numberOfRows {
            if let node = outline.item(atRow: row) as? FileNode, paths.contains(node.item.url.standardizedFileURL.path) {
                indexes.insert(row)
            }
        }
        outline.selectRowIndexes(indexes, byExtendingSelection: false)
    }

    func select(urls: Set<URL>) {
        selectRows(matching: urls)
        if let first = outline.selectedRowIndexes.first {
            outline.scrollRowToVisible(first)
        }
    }

    func selectAll() { outline.selectAll(nil) }

    // MARK: - 就地重命名（访达同款）

    func startRenameSelected() {
        let row = outline.selectedRow
        guard row >= 0, outline.selectedRowIndexes.count == 1 else { return }
        startRename(at: row)
    }

    func startRename(at row: Int) {
        guard row >= 0, row < outline.numberOfRows else { return }
        outline.scrollRowToVisible(row)
        outline.layoutSubtreeIfNeeded()
        guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? FileRowCell else { return }
        focus()
        cell.startInlineEditing()
    }

    func performRename(item: FileItem, newName: String) {
        FileOperations.performRename(item: item, newName: newName, window: window) { [weak self] oldURL, newURL in
            self?.onFileRenamed?(oldURL, newURL)
        }
    }

    func focus() { window?.makeFirstResponder(outline) }

    func scrollToTop() {
        if outline.numberOfRows > 0 { outline.scrollRowToVisible(0) }
    }

    func item(at row: Int) -> FileItem? {
        (outline.item(atRow: row) as? FileNode)?.item
    }

    /// 键盘上下方向键快速移动选中行（跳过分组标题行）。
    func moveSelection(by delta: Int) {
        let count = outline.numberOfRows
        guard count > 0 else { return }
        let current = outline.selectedRow
        var next = current < 0 ? (delta >= 0 ? 0 : count - 1) : (current + delta)
        next = min(max(0, next), count - 1)
        while next >= 0 && next < count && !(outline.item(atRow: next) is FileNode) {
            next += (delta >= 0 ? 1 : -1)
        }
        guard next >= 0 && next < count else { return }
        outline.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        outline.scrollRowToVisible(next)
    }

    // MARK: - 树

    private func children(of node: FileNode) -> [FileNode] {
        if let cached = node.children { return cached }
        let nodes = loadChildren(of: node, pool: [:])
        node.children = nodes
        return nodes
    }

    /// 读取并排序某个文件夹的子项，已存在于 `pool` 的路径复用旧节点（保留其展开状态与已读子树）。
    private func loadChildren(of node: FileNode, pool: [String: FileNode]) -> [FileNode] {
        let found = FileItem.contents(of: node.item.url, showHidden: AppSettings.showHidden)
        let sorted = FileOrganizer.sections(items: found,
                                            sort: sortField,
                                            ascending: ascending,
                                            group: .none).first?.items ?? found
        return sorted.map { reuseNode(for: $0, pool: pool) }
    }

    /// 递归收集节点（含已读取的子树），键为文件路径。
    private func collectNodes(_ nodes: [FileNode], into pool: inout [String: FileNode]) {
        for node in nodes {
            pool[node.item.url.path] = node
            if let kids = node.children { collectNodes(kids, into: &pool) }
        }
    }

    /// 复用同一路径的旧节点并刷新其元数据；处于展开状态的文件夹同步刷新子项（仍复用子节点），
    /// 其余文件夹丢弃子项缓存，下次展开时再按最新磁盘内容读取。
    private func reuseNode(for item: FileItem, pool: [String: FileNode]) -> FileNode {
        let path = item.url.path
        guard let existing = pool[path] else { return FileNode(item: item) }
        existing.refresh(with: item)
        if item.isNavigable, existing.children != nil, expandedPaths.contains(path) {
            existing.children = loadChildren(of: existing, pool: pool)
        } else {
            existing.children = nil
        }
        return existing
    }

    /// 排序变化后丢弃已读子目录，重新按新规则读取。
    private func invalidateChildren() {
        clearChildren(topLevel.compactMap { $0 as? FileNode })
        reloadDataPreservingSelection()
    }

    private func clearChildren(_ nodes: [FileNode]) {
        for node in nodes {
            if let kids = node.children { clearChildren(kids) }
            node.children = nil
        }
    }

    /// 恢复展开状态。必须「父级先于子级」：NSOutlineView 在父级收起时对子级调用 `expandItem` 会静默失败，
    /// 且父级稍后展开也不会补上（已实测），所以按路径长度升序（祖先路径必然更短）逐个展开。
    private func restoreExpansion() {
        guard !expandedPaths.isEmpty else { return }
        for path in expandedPaths.sorted(by: { $0.count < $1.count }) {
            guard let node = findNode(path: path), !outline.isItemExpanded(node) else { continue }
            outline.expandItem(node)
        }
    }

    private func findNode(path: String, in pool: [FileNode]? = nil) -> FileNode? {
        let nodes = pool ?? topLevel.compactMap { $0 as? FileNode }
        for node in nodes {
            if node.item.url.path == path { return node }
            if node.item.isNavigable, path.hasPrefix(node.item.url.path + "/") {
                if let found = findNode(path: path, in: children(of: node)) { return found }
            }
        }
        return nil
    }

    private func node(of item: Any?) -> FileNode? { item as? FileNode }

    // MARK: - 动作

    @objc private func handleDoubleClick() {
        let row = outline.clickedRow
        guard let item = item(at: row) else { return }
        onOpen?(item)
    }

    // MARK: - 列显示设置（表头右键）

    /// 表头右键菜单：勾选要显示的列，底部可自动适配列宽 / 恢复 / 设为默认。
    private func makeColumnMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        for column in ListColumn.allCases {
            let item = NSMenuItem(title: column.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = column.rawValue
            item.state = AppSettings.visibleColumns.contains(column.rawValue) ? .on : .off
            item.isEnabled = !column.isSharedOnly
            menu.addItem(item)
        }

        menu.addItem(.separator())
        let fitAll = NSMenuItem(title: "自动适配所有列宽".localized, action: #selector(autoFitAllColumns), keyEquivalent: "")
        fitAll.target = self
        menu.addItem(fitAll)
        let restore = NSMenuItem(title: "恢复到默认".localized, action: #selector(restoreDefaultColumns), keyEquivalent: "")
        restore.target = self
        menu.addItem(restore)
        let setDefault = NSMenuItem(title: "设置为默认".localized, action: #selector(setDefaultColumns), keyEquivalent: "")
        setDefault.target = self
        menu.addItem(setDefault)
        return menu
    }

    @objc private func toggleColumn(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        var columns = AppSettings.visibleColumns
        if let index = columns.firstIndex(of: raw) {
            columns.remove(at: index)
        } else {
            columns.append(raw)
        }
        AppSettings.visibleColumns = columns
        reloadColumns()
    }

    @objc private func restoreDefaultColumns() {
        AppSettings.visibleColumns = AppSettings.defaultColumns
        AppSettings.resetColumnWidths()
        reloadColumns()
    }

    @objc private func setDefaultColumns() {
        AppSettings.defaultColumns = AppSettings.visibleColumns
    }

    private func reloadColumns() {
        let columns = visibleColumns()
        columnLayout = makeLayout(columns: columns)
        updateDocumentWidth()
        let offsetX = scrollOffsetX
        header.scrollOffsetX = offsetX
        header.apply(layout: columnLayout, sort: sortField, ascending: ascending)
        dividerLayer.scrollOffsetX = offsetX
        dividerLayer.apply(layout: columnLayout)
        reloadDataPreservingSelection()
    }

    // MARK: - 列宽拖拽与双击自适应

    /// 正在进行的拖拽：被调整的列 + 起始窗口 X + 起始列宽（1:1 跟随鼠标增量，不受滚动条位置影响）。
    private var resizeSession: (target: ResizableColumn, startWindowX: CGFloat, initialWidth: CGFloat)?

    /// 当前所有可拖动的分隔线（文档坐标）。
    /// 每条分隔线仅调整它**左侧**紧邻的那一列（名称列或某一数据列），
    /// 最右侧列同样拥有右侧专属分隔线，拉宽时完全不影响其他列宽度。
    fileprivate func dividers() -> [ColumnDivider] {
        var result: [ColumnDivider] = [
            ColumnDivider(
                target: .name,
                x: columnLayout.nameRect.maxX,
                isRightmost: columnLayout.entries.isEmpty
            )
        ]
        for (index, entry) in columnLayout.entries.enumerated() {
            let isLast = (index == columnLayout.entries.count - 1)
            result.append(ColumnDivider(
                target: .column(entry.column),
                x: entry.rect.maxX,
                isRightmost: isLast
            ))
        }
        return result
    }

    /// 命中某条分隔线（docX 为文档坐标）。
    fileprivate func shouldShowLocateButton(for item: FileItem) -> Bool {
        guard showLocateButtonOnHover else { return false }
        if let cur = currentFolderURL?.standardizedFileURL.path {
            return item.url.deletingLastPathComponent().standardizedFileURL.path != cur
        }
        return true
    }

    fileprivate func updateHoveredRow(atWindowPoint winPt: NSPoint?) {
        let newRow: Int
        if showLocateButtonOnHover, let winPt {
            let pt = outline.convert(winPt, from: nil)
            let row = outline.row(at: pt)
            if row >= 0, let node = outline.item(atRow: row) as? FileNode, shouldShowLocateButton(for: node.item) {
                newRow = row
            } else {
                newRow = -1
            }
        } else {
            newRow = -1
        }
        guard newRow != hoveredLocateRow else { return }
        if hoveredLocateRow >= 0, hoveredLocateRow < outline.numberOfRows,
           let oldCell = outline.view(atColumn: 0, row: hoveredLocateRow, makeIfNecessary: false) as? FileRowCell {
            oldCell.setHoverLocateVisible(false)
        }
        hoveredLocateRow = newRow
        if newRow >= 0, newRow < outline.numberOfRows,
           let newCell = outline.view(atColumn: 0, row: newRow, makeIfNecessary: false) as? FileRowCell {
            newCell.setHoverLocateVisible(true)
        }
    }

    fileprivate func divider(at docX: CGFloat, tolerance: CGFloat) -> ColumnDivider? {
        for div in dividers() {
            let leftTol = tolerance
            let rightTol = tolerance
            if docX >= div.x - leftTol && docX <= div.x + rightTol {
                return div
            }
        }
        return nil
    }

    /// 抓住一条分隔线开始拖拽。
    fileprivate func beginColumnResize(_ target: ResizableColumn, startWindowX: CGFloat) {
        if fillViewportWithName {
            sessionNameWidth = columnLayout.nameRect.width > 0 ? columnLayout.nameRect.width : nameWidth
            fillViewportWithName = false
        }
        resizeSession = (target, startWindowX, currentWidth(of: target))
    }

    /// 拖拽移动：目标列宽度按鼠标位移增量 1:1 变化，不影响其他任何列。
    fileprivate func updateColumnResize(currentWindowX: CGFloat) {
        guard let session = resizeSession else { return }
        let delta = currentWindowX - session.startWindowX
        applyColumnWidth(session.target, session.initialWidth + delta)
    }

    /// 松手：把本次拖拽结果落盘。
    fileprivate func endColumnResize() {
        guard resizeSession != nil else { return }
        resizeSession = nil
        persistColumnWidths()
    }

    /// 双击分隔线：自动测量该列当前最长内容并适配列宽（不影响其他列）。
    fileprivate func autoFitColumn(_ target: ResizableColumn) {
        let fitted = idealWidth(for: target)
        applyColumnWidth(target, fitted)
        persistColumnWidths()
    }

    @objc private func autoFitAllColumns() {
        let cols = visibleColumns()

        // 1. 其他列严格紧凑适配到各自最长内容宽度（仅注释设防撑爆软上限，其余列完整展示不出省略号）
        for col in cols {
            let measured = max(col.minWidth, ceil(idealWidth(for: .column(col))))
            let w = col.autoFitMaxWidth.map { min($0, measured) } ?? measured
            sessionWidths[col.rawValue] = w
        }

        // 2. 名称列仅持久化「最长文件名 + 留白」（受 autoFitMaxNameWidth 约束），
        //    宽屏下的剩余空间由 makeLayout 渲染期动态补齐，切回小窗不会把其他列挤出屏幕。
        let contentNameW = min(Self.autoFitMaxNameWidth, max(Self.minNameWidth, ceil(idealWidth(for: .name))))
        sessionNameWidth = contentNameW
        fillViewportWithName = true
        persistColumnWidths()
    }

    private func idealWidth(for target: ResizableColumn) -> CGFloat {
        let rowCount = outline.numberOfRows
        switch target {
        case .name:
            let font = NSFont.systemFont(ofSize: 13)
            var maxW = Self.minNameWidth
            let baseTextX = Self.nameIconX + iconSize + ViewLayoutMetrics.Row.textGap(for: iconSize)
            for row in 0..<rowCount {
                guard let node = outline.item(atRow: row) as? FileNode else { continue }
                let level = CGFloat(max(0, outline.level(forRow: row)))
                let indent = KeyOutlineView.leftIndentOffset + (level + 1) * outline.indentationPerLevel
                let nameW = ceil((node.item.name as NSString).size(withAttributes: [.font: font]).width)
                let tagW = node.item.tags.isEmpty ? 0 : (TagDotsView.preferredWidth(count: node.item.tags.count) + 6)
                let needed = indent + baseTextX + nameW + tagW + 24
                if needed > maxW { maxW = needed }
            }
            return min(Self.maxNameWidth, maxW)

        case .column(let column):
            let headerFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
            let cellFont = NSFont.systemFont(ofSize: 13)
            let headerW = ceil((column.title as NSString).size(withAttributes: [.font: headerFont]).width) + 30
            var maxW = max(column.minWidth, headerW)
            for row in 0..<rowCount {
                guard let node = outline.item(atRow: row) as? FileNode else { continue }
                let text: String
                if column == .size {
                    if node.item.isPackage || (node.item.isNavigable && AppSettings.calculateFolderSizes) {
                        if let cached = BundleSizeCache.shared.size(for: node.item.url) {
                            text = Format.bytes(cached)
                        } else {
                            text = "--"
                        }
                    } else if node.item.isNavigable {
                        text = "--"
                    } else {
                        text = column.value(for: node.item)
                    }
                } else {
                    text = column.value(for: node.item)
                }
                let textW = ceil((text as NSString).size(withAttributes: [.font: cellFont]).width) + 24
                if textW > maxW { maxW = textW }
            }
            return column.autoFitMaxWidth.map { min($0, maxW) } ?? maxW
        }
    }

    /// 应用新的列宽：夹在 [最小宽, 最大宽] 内，重新计算布局并刷新表头、分隔线与可见行。
    private func applyColumnWidth(_ target: ResizableColumn, _ requested: CGFloat) {
        let range = widthRange(for: target)
        let newWidth = min(max(requested, range.min), range.max)
        switch target {
        case .name:
            sessionNameWidth = newWidth
        case .column(let column):
            sessionWidths[column.rawValue] = newWidth
        }
        refreshColumnLayout()
    }

    /// 松手后把本次拖拽结果写入设置（拖拽过程中只改内存，避免频繁写盘）。
    private func persistColumnWidths() {
        if let name = sessionNameWidth {
            AppSettings.nameColumnWidth = name
        }
        if !sessionWidths.isEmpty {
            var all = AppSettings.columnWidths
            for (key, value) in sessionWidths { all[key] = Double(value) }
            AppSettings.columnWidths = all
        }
        sessionNameWidth = nil
        sessionWidths.removeAll()
        refreshColumnLayout()
    }

    /// 根据所有列总宽度与可视区域宽度同步更新文档宽度，超出时自动激活水平滚动。
    private func updateDocumentWidth() {
        let clipSize = scroll.contentView.bounds.size
        let clipWidth = clipSize.width
        let minWidthForCurrentScroll = resizeSession != nil
            ? (scroll.contentView.bounds.origin.x + clipWidth)
            : 0
        let columnsSpan = (columnLayout.totalWidth > clipWidth || resizeSession != nil)
            ? (columnLayout.totalWidth + Self.trailingBreathingSpace)
            : columnLayout.totalWidth
        let targetWidth = max(
            clipWidth,
            columnsSpan,
            minWidthForCurrentScroll
        )
        outline.minimumDocumentWidth = targetWidth
        if let col = outline.tableColumns.first, abs(col.width - targetWidth) > 0.5 {
            col.minWidth = targetWidth
            col.maxWidth = max(100000, targetWidth)
            col.width = targetWidth
        }
        let rowsHeight = outline.numberOfRows > 0 ? NSMaxY(outline.rect(ofRow: outline.numberOfRows - 1)) + OverlayScrollView.bottomSafePadding : 0
        let targetHeight = max(clipSize.height, rowsHeight)
        if abs(outline.frame.width - targetWidth) > 0.5 || abs(outline.frame.height - targetHeight) > 0.5 {
            outline.setFrameSize(NSSize(width: targetWidth, height: targetHeight))
        }
    }

    /// 重新计算列布局并刷新相关界面。
    private func refreshColumnLayout() {
        let columns = visibleColumns()
        columnLayout = makeLayout(columns: columns)
        updateDocumentWidth()
        let offsetX = scrollOffsetX
        header.scrollOffsetX = offsetX
        header.apply(layout: columnLayout, sort: sortField, ascending: ascending)
        dividerLayer.scrollOffsetX = offsetX
        dividerLayer.apply(layout: columnLayout)
        relayoutVisibleCells()
        outline.enumerateAvailableRowViews { rowView, _ in
            rowView.needsDisplay = true
        }
        window?.invalidateCursorRects(for: dividerLayer)
    }

    /// 当前是否包含分组标题行（无分组时斑马线与分隔线裁剪可跳过逐行探测，达到 O(1) 性能）。
    var hasGroupHeaders: Bool {
        sections.contains { !$0.title.isEmpty }
    }

    /// 让当前可见的文件行按最新的列布局重排
    /// （仅遍历屏幕已挂载的可见行视图，大目录下拖拽列宽依然丝滑跟手）。
    private func relayoutVisibleCells() {
        outline.enumerateAvailableRowViews { rowView, _ in
            if let cell = rowView.view(atColumn: 0) as? FileRowCell {
                cell.updateFrames()
            }
        }
    }

    /// 检查某点是否落在悬浮滚动条的有效区域内，避免列线抢占滚动条响应。
    fileprivate func isPointInScroller(_ point: NSPoint, in view: NSView) -> Bool {
        if let vs = scroll.verticalScroller, !vs.isHidden {
            if let obs = vs as? OverlayScroller, !obs.canScroll { return false }
            let p = vs.convert(point, from: view)
            if vs.bounds.contains(p) { return true }
        }
        if let hs = scroll.horizontalScroller, !hs.isHidden {
            if let obs = hs as? OverlayScroller, !obs.canScroll { return false }
            let p = hs.convert(point, from: view)
            if hs.bounds.contains(p) { return true }
        }
        return false
    }

    /// 检查窗口坐标下的某点是否落在悬浮滚动条上方。
    fileprivate func isWindowPointInScroller(_ pointInWindow: NSPoint) -> Bool {
        if let vs = scroll.verticalScroller, !vs.isHidden {
            if let obs = vs as? OverlayScroller, !obs.canScroll { return false }
            let p = vs.convert(pointInWindow, from: nil)
            if vs.bounds.contains(p) { return true }
        }
        if let hs = scroll.horizontalScroller, !hs.isHidden {
            if let obs = hs as? OverlayScroller, !obs.canScroll { return false }
            let p = hs.convert(pointInWindow, from: nil)
            if hs.bounds.contains(p) { return true }
        }
        return false
    }
}

// MARK: - 数据源 / 代理

extension FileListView: NSOutlineViewDataSource, NSOutlineViewDelegate {

    func deselectAll() {
        outline.deselectAll(nil)
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil { return topLevel.count }
        if let node = node(of: item) { return children(of: node).count }
        return 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if item == nil { return topLevel[index] }
        guard let node = node(of: item) else { return topLevel[index] }
        return children(of: node)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = node(of: item) else { return false }
        return node.isExpandable()
    }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        false
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        !(item is GroupNode)
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        if item is GroupNode {
            return GroupHeaderContentView.height
        }
        return rowHeight
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        if item is GroupNode {
            let identifier = NSUserInterfaceItemIdentifier("GroupTableRowView")
            let rowView = (outlineView.makeView(withIdentifier: identifier, owner: self) as? GroupTableRowView)
                ?? GroupTableRowView()
            rowView.identifier = identifier
            return rowView
        }
        let identifier = NSUserInterfaceItemIdentifier("FileListRowView")
        let rowView = (outlineView.makeView(withIdentifier: identifier, owner: self) as? FileListRowView)
            ?? FileListRowView()
        rowView.identifier = identifier
        return rowView
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        if let group = item as? GroupNode {
            let identifier = NSUserInterfaceItemIdentifier("group")
            let cell = (outlineView.makeView(withIdentifier: identifier, owner: self) as? GroupRowCell)
                ?? GroupRowCell(identifier: identifier)
            cell.configure(title: group.title, count: group.count, collapsed: collapseState.isCollapsed(group.title))
            cell.onToggle = { [weak self] in
                self?.onActivate?()
                self?.toggleGroupCollapse(title: group.title)
            }
            return cell
        }
        guard let node = node(of: item) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("file")
        let cell = (outlineView.makeView(withIdentifier: identifier, owner: self) as? FileRowCell)
            ?? FileRowCell(identifier: identifier)
        cell.owner = self
        cell.setHoverLocateVisible(false)
        cell.configure(with: node.item, pathSuffix: relativePathSuffix(for: node.item))
        cell.onCommitRename = { [weak self, weak node] newName in
            guard let self, let node else { return }
            self.performRename(item: node.item, newName: newName)
        }
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        outline.enumerateAvailableRowViews { rowView, _ in
            rowView.needsDisplay = true
        }
        onActivate?()
        onSelectionChange?(selectedURLs())
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? FileNode else { return }
        expandedPaths.insert(node.item.url.path)
        outline.enumerateAvailableRowViews { rowView, _ in
            rowView.needsDisplay = true
        }
        outline.needsDisplay = true
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? FileNode else { return }
        expandedPaths.remove(node.item.url.path)
        outline.enumerateAvailableRowViews { rowView, _ in
            rowView.needsDisplay = true
        }
        outline.needsDisplay = true
    }

    // MARK: 拖拽数据源与接收

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard let node = item as? FileNode else { return nil }
        return node.item.url as NSURL
    }

    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItems draggedItems: [Any]) {
        outline.didStartNativeDrag = true
    }

    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
    }

    private func clearDropHighlight() {
        dropHighlightView.isHidden = true
        if let prev = highlightedDropRowView {
            DropHighlightStyle.clearItemHighlight(from: prev)
            highlightedDropRowView = nil
        }
    }

    private func updateDropHighlight(targetRow: Int?, active: Bool) {
        guard active else {
            clearDropHighlight()
            return
        }
        if let r = targetRow, r >= 0, let rowView = outline.rowView(atRow: r, makeIfNecessary: false) {
            dropHighlightView.isHidden = true
            if highlightedDropRowView !== rowView {
                if let prev = highlightedDropRowView {
                    DropHighlightStyle.clearItemHighlight(from: prev)
                }
                DropHighlightStyle.applyItemHighlight(to: rowView)
                highlightedDropRowView = rowView
            }
        } else {
            if let prev = highlightedDropRowView {
                DropHighlightStyle.clearItemHighlight(from: prev)
                highlightedDropRowView = nil
            }
            dropHighlightView.isHidden = false
        }
    }

    /// 供窗口级统一拖拽分发调用：根据窗口坐标定位落盘目标目录（子文件夹行优先，否则当前目录），并更新对应高亮。
    func resolveDropDestination(atWindowPoint windowPoint: NSPoint, showHighlight: Bool) -> URL? {
        let localInOutline = outline.convert(windowPoint, from: nil)
        let row = outline.row(at: localInOutline)
        if row >= 0, let fileNode = outline.item(atRow: row) as? FileNode, fileNode.item.isDirectory {
            if showHighlight {
                updateDropHighlight(targetRow: row, active: true)
            }
            return fileNode.item.url
        }
        guard let current = currentFolderURL else {
            clearDropHighlight()
            return nil
        }
        if showHighlight {
            updateDropHighlight(targetRow: nil, active: true)
        }
        return current
    }

    func clearExternalDropHighlight() {
        clearDropHighlight()
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        guard FileOperations.canAcceptDrop(from: info) else {
            clearDropHighlight()
            return []
        }
        let destURL: URL
        let highlightRow: Int?
        if let fileNode = item as? FileNode, fileNode.item.isDirectory {
            destURL = fileNode.item.url
            outlineView.setDropItem(fileNode, dropChildIndex: NSOutlineViewDropOnItemIndex)
            let r = outlineView.row(forItem: fileNode)
            highlightRow = r >= 0 ? r : nil
        } else {
            guard let current = currentFolderURL else {
                clearDropHighlight()
                return []
            }
            destURL = current
            outlineView.setDropItem(nil, dropChildIndex: NSOutlineViewDropOnItemIndex)
            highlightRow = nil
        }
        let op = FileOperations.dragOperation(for: info, destination: destURL)
        updateDropHighlight(targetRow: highlightRow, active: !op.isEmpty)
        return op
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        clearDropHighlight()
        let destURL: URL
        if let fileNode = item as? FileNode, fileNode.item.isDirectory {
            destURL = fileNode.item.url
        } else {
            guard let current = currentFolderURL else { return false }
            destURL = current
        }
        let urls = FileOperations.readURLs(from: info)
        if !urls.isEmpty {
            let isCopy = FileOperations.shouldCopy(for: info, destination: destURL)
            onDropFiles?(urls, destURL, isCopy)
            return true
        }
        return FileOperations.receiveFilePromises(from: info, into: destURL)
    }

    // MARK: 容器兜底接收拖拽（空文件夹或列表下方空白区域）

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard FileOperations.canAcceptDrop(from: sender), let destURL = currentFolderURL else {
            clearDropHighlight()
            return []
        }
        let op = FileOperations.dragOperation(for: sender, destination: destURL)
        updateDropHighlight(targetRow: nil, active: !op.isEmpty)
        return op
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        draggingEntered(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        clearDropHighlight()
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        clearDropHighlight()
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        clearDropHighlight()
        guard let destURL = currentFolderURL else { return false }
        let urls = FileOperations.readURLs(from: sender)
        if !urls.isEmpty {
            let isCopy = FileOperations.shouldCopy(for: sender, destination: destURL)
            onDropFiles?(urls, destURL, isCopy)
            return true
        }
        return FileOperations.receiveFilePromises(from: sender, into: destURL)
    }
}

// MARK: - 表格子类（InlineRenameField 已抽至 UI/Components/InlineRenameField.swift）

final class KeyTableView: NSTableView {
    var keyHandler: ((NSEvent) -> Bool)?
    var menuProvider: ((NSEvent?) -> NSMenu?)?
    var onTriggerRename: ((Int) -> Void)?
    var urlsForRows: (([Int]) -> [URL])?
    var isPointInName: ((Int, NSPoint) -> Bool)?
    var onFallbackValidateDrop: ((any NSDraggingInfo) -> NSDragOperation)? {
        get { dropFallback.onValidateDrop }
        set { dropFallback.onValidateDrop = newValue }
    }
    var onFallbackPerformDrop: ((any NSDraggingInfo) -> Bool)? {
        get { dropFallback.onPerformDrop }
        set { dropFallback.onPerformDrop = newValue }
    }
    var onDropHighlightClear: (() -> Void)?
    var didStartNativeDrag = false

    private let dropFallback = TableDropFallbackHelper()

    private var pendingRenameWorkItem: DispatchWorkItem?
    private var mouseDidDrag = false
    /// 列布局要求的最少文档宽度（超出可视区域宽度时激活水平滚动）。
    var minimumDocumentWidth: CGFloat = 0

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        var size = newSize
        if let clip = enclosingScrollView?.contentView {
            let visibleSize = clip.bounds.size
            let targetWidth = max(visibleSize.width, minimumDocumentWidth)
            if size.width < targetWidth || (targetWidth > 0 && abs(size.width - targetWidth) > 0.5) {
                size.width = targetWidth
            }
            let rowsHeight = numberOfRows > 0 ? NSMaxY(rect(ofRow: numberOfRows - 1)) + OverlayScrollView.bottomSafePadding : 0
            size.height = max(visibleSize.height, rowsHeight)
        }
        super.setFrameSize(size)
        if let col = tableColumns.first, abs(col.width - size.width) > 0.5 {
            col.minWidth = size.width
            col.maxWidth = max(100000, size.width)
            col.width = size.width
        }
    }

    override func keyDown(with event: NSEvent) {
        if keyHandler?(event) == true { return }
        // 按回车键：与访达一致进入重命名
        if event.keyCode == 36, selectedRow >= 0, selectedRowIndexes.count == 1 {
            pendingRenameWorkItem?.cancel()
            pendingRenameWorkItem = nil
            onTriggerRename?(selectedRow)
            return
        }
        super.keyDown(with: event)
    }

    override func selectRowIndexes(_ indexes: IndexSet, byExtendingSelection extend: Bool) {
        super.selectRowIndexes(indexes, byExtendingSelection: extend)
        enumerateAvailableRowViews { rowView, _ in
            rowView.needsDisplay = true
        }
    }

    override func deselectAll(_ sender: Any?) {
        super.deselectAll(sender)
        enumerateAvailableRowViews { rowView, _ in
            rowView.needsDisplay = true
        }
    }

    override func deselectRow(_ row: Int) {
        super.deselectRow(row)
        enumerateAvailableRowViews { rowView, _ in
            rowView.needsDisplay = true
        }
    }

    override func reloadData() {
        super.reloadData()
        enumerateAvailableRowViews { rowView, _ in
            rowView.needsDisplay = true
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        pendingRenameWorkItem?.cancel()
        pendingRenameWorkItem = nil

        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        if row >= 0 {
            if !selectedRowIndexes.contains(row) {
                selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
            return menuProvider?(event) ?? super.menu(for: event)
        } else {
            deselectAll(nil)
            return menuProvider?(nil) ?? super.menu(for: event)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if let active = TableInlineRenameHelper.hitTestActiveField(in: self, point: point) {
            return active
        }
        return super.hitTest(point)
    }

    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        if TableInlineRenameHelper.shouldAllowFirstResponder(responder) { return true }
        return super.validateProposedFirstResponder(responder, for: event)
    }

    override func mouseDown(with event: NSEvent) {
        pendingRenameWorkItem?.cancel()
        pendingRenameWorkItem = nil
        mouseDidDrag = false

        if let field = InlineRenameField.activeField, field.isDescendant(of: self) {
            if field.containsWindowPoint(event.locationInWindow) {
                (field.currentEditor() ?? field).mouseDown(with: event)
                return
            }
            field.commitAndClose()
        }
        let didEndEditingOnThisClick = InlineRenameTracker.didEndDuring(event: event)

        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)

        // 双击或多击：交由 doubleAction 打开文件
        if event.clickCount >= 2 {
            super.mouseDown(with: event)
            return
        }

        window?.makeFirstResponder(self)
        NSCursor.arrow.set()

        // 点击空白处：清空选中并支持按住上拉/下拉无框多选
        guard row >= 0 else {
            BlankAreaMarqueeSelector.track(in: self, startEvent: event)
            return
        }

        // 未选中行按下拖拽 → 批量无框多选；已选中行按下拖拽 → 拖拽文件本身（Shift 连选仍交由系统原生处理）
        let isAlreadySelected = selectedRowIndexes.contains(row)
        if !isAlreadySelected && !event.modifierFlags.contains(.shift) {
            BlankAreaMarqueeSelector.track(in: self, startEvent: event, clickedRow: row)
            return
        }

        // 判断该项在点击前是否已被单独选中，并且点击在文件名文本区域（若本次点击刚退出了重命名，则不重新触发重命名）
        let wasAlreadySingleSelected = (selectedRowIndexes.count == 1 && selectedRowIndexes.contains(row))
        let hitName = isPointInName?(row, point) ?? false
        let renameCandidate: Int? = (!didEndEditingOnThisClick && wasAlreadySingleSelected && hitName && !event.modifierFlags.contains(.command) && !event.modifierFlags.contains(.shift)) ? row : nil

        didStartNativeDrag = false
        super.mouseDown(with: event)

        // 若未发生拖拽，且是对已单选项文件名的单次单击：延迟双击间隔触发就地重命名
        if !didStartNativeDrag, !mouseDidDrag, let r = renameCandidate,
           selectedRow == r, selectedRowIndexes.count == 1, event.clickCount == 1 {
            let delay = NSEvent.doubleClickInterval
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.mouseDidDrag, !self.didStartNativeDrag,
                      self.selectedRow == r, self.selectedRowIndexes.count == 1 else { return }
                self.onTriggerRename?(r)
            }
            pendingRenameWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        mouseDidDrag = true
        pendingRenameWorkItem?.cancel()
        pendingRenameWorkItem = nil
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDidDrag = false
        super.mouseUp(with: event)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onDropHighlightClear?()
        super.draggingExited(sender)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        onDropHighlightClear?()
        super.draggingEnded(sender)
    }
}

// MARK: - 分组与列表行视图（已抽至 UI/Components/RoundedSelectionRowView.swift）

final class KeyOutlineView: NSOutlineView {
    var keyHandler: ((NSEvent) -> Bool)?
    var menuProvider: ((NSEvent?) -> NSMenu?)?
    var onTriggerRename: ((Int) -> Void)?
    var urlsForRows: (([Int]) -> [URL])?
    var isPointInName: ((Int, NSPoint) -> Bool)?
    /// 点击在最右侧列之后的预留空白区：视为真正的空白处（单击取消选中，右键弹出空白菜单，按住拖拽直接批量多选）
    var isPointInTrailingBlank: ((NSPoint) -> Bool)?
    var onFallbackValidateDrop: ((any NSDraggingInfo) -> NSDragOperation)? {
        get { dropFallback.onValidateDrop }
        set { dropFallback.onValidateDrop = newValue }
    }
    var onFallbackPerformDrop: ((any NSDraggingInfo) -> Bool)? {
        get { dropFallback.onPerformDrop }
        set { dropFallback.onPerformDrop = newValue }
    }
    var onDropHighlightClear: (() -> Void)?
    var didStartNativeDrag = false

    private let dropFallback = TableDropFallbackHelper()

    static let leftIndentOffset: CGFloat = 10.0

    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        var rect = super.frameOfOutlineCell(atRow: row)
        if rect.width > 0 {
            rect.origin.x += Self.leftIndentOffset
        }
        return rect
    }

    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        if column == 0, item(atRow: row) is FileListView.GroupNode {
            let rowRect = rect(ofRow: row)
            return NSRect(x: 0, y: rowRect.origin.y, width: bounds.width, height: rowRect.height)
        }
        var rect = super.frameOfCell(atColumn: column, row: row)
        if column == 0 {
            rect.origin.x += Self.leftIndentOffset
            rect.size.width = max(0, rect.size.width - Self.leftIndentOffset)
        }
        return rect
    }

    var onToggleGroup: ((String) -> Void)?
    private var pendingRenameWorkItem: DispatchWorkItem?
    private var mouseDidDrag = false
    /// 列布局要求的最少文档宽度（超出可视区域宽度时激活水平滚动）。
    var minimumDocumentWidth: CGFloat = 0

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        var size = newSize
        if let clip = enclosingScrollView?.contentView {
            let visibleSize = clip.bounds.size
            let targetWidth = max(visibleSize.width, minimumDocumentWidth)
            if size.width < targetWidth || (targetWidth > 0 && abs(size.width - targetWidth) > 0.5) {
                size.width = targetWidth
            }
            let rowsHeight = numberOfRows > 0 ? NSMaxY(rect(ofRow: numberOfRows - 1)) + OverlayScrollView.bottomSafePadding : 0
            size.height = max(visibleSize.height, rowsHeight)
        }
        super.setFrameSize(size)
        if let col = tableColumns.first, abs(col.width - size.width) > 0.5 {
            col.minWidth = size.width
            col.maxWidth = max(100000, size.width)
            col.width = size.width
        }
    }

    override func keyDown(with event: NSEvent) {
        if keyHandler?(event) == true { return }
        if event.keyCode == 36, selectedRow >= 0, selectedRowIndexes.count == 1 {
            pendingRenameWorkItem?.cancel()
            pendingRenameWorkItem = nil
            onTriggerRename?(selectedRow)
            return
        }
        super.keyDown(with: event)
    }

    override func selectRowIndexes(_ indexes: IndexSet, byExtendingSelection extend: Bool) {
        super.selectRowIndexes(indexes, byExtendingSelection: extend)
        enumerateAvailableRowViews { rowView, _ in
            rowView.needsDisplay = true
        }
    }

    override func deselectAll(_ sender: Any?) {
        super.deselectAll(sender)
        enumerateAvailableRowViews { rowView, _ in
            rowView.needsDisplay = true
        }
    }

    override func deselectRow(_ row: Int) {
        super.deselectRow(row)
        enumerateAvailableRowViews { rowView, _ in
            rowView.needsDisplay = true
        }
    }

    override func reloadData() {
        super.reloadData()
        enumerateAvailableRowViews { rowView, _ in
            rowView.needsDisplay = true
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        pendingRenameWorkItem?.cancel()
        pendingRenameWorkItem = nil

        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        let inTrailingBlank = isPointInTrailingBlank?(point) ?? false
        if row >= 0 && !inTrailingBlank {
            if !selectedRowIndexes.contains(row) {
                selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
            return menuProvider?(event) ?? super.menu(for: event)
        } else {
            deselectAll(nil)
            return menuProvider?(nil) ?? super.menu(for: event)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if let active = TableInlineRenameHelper.hitTestActiveField(in: self, point: point) {
            return active
        }
        return super.hitTest(point)
    }

    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        if TableInlineRenameHelper.shouldAllowFirstResponder(responder) { return true }
        return super.validateProposedFirstResponder(responder, for: event)
    }

    override func mouseDown(with event: NSEvent) {
        pendingRenameWorkItem?.cancel()
        pendingRenameWorkItem = nil
        mouseDidDrag = false

        if let field = InlineRenameField.activeField, field.isDescendant(of: self) {
            if field.containsWindowPoint(event.locationInWindow) {
                (field.currentEditor() ?? field).mouseDown(with: event)
                return
            }
            field.commitAndClose()
        }
        let didEndEditingOnThisClick = InlineRenameTracker.didEndDuring(event: event)

        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)

        // 排除展开三角与分组行
        let arrowFrame = frameOfOutlineCell(atRow: row)
        let clickedArrow = (arrowFrame.width > 0 && point.x <= arrowFrame.maxX + 4)
        let isGroup = (row >= 0 && item(atRow: row) is FileListView.GroupNode)

        if clickedArrow {
            super.mouseDown(with: event)
            return
        }

        let inTrailingBlank = isPointInTrailingBlank?(point) ?? false

        // 双击或多击（非右侧预留空白区）：交由 doubleAction 打开文件
        if event.clickCount >= 2 && !inTrailingBlank {
            super.mouseDown(with: event)
            return
        }

        window?.makeFirstResponder(self)
        NSCursor.arrow.set()

        // 点击最右侧预留空白区：无论当前行是否已选中，均视为真正的空白处（取消选中 / 按住上下拖批量多选）
        if inTrailingBlank {
            BlankAreaMarqueeSelector.track(in: self, startEvent: event) { [weak self] r in
                guard let self else { return false }
                return !(self.item(atRow: r) is FileListView.GroupNode)
            }
            return
        }

        // 点击分组标题行：收起/展开该分组；点击空白处：支持按住上拉/下拉无框多选
        if isGroup {
            if let group = item(atRow: row) as? FileListView.GroupNode {
                onToggleGroup?(group.title)
            }
            return
        }
        guard row >= 0 else {
            BlankAreaMarqueeSelector.track(in: self, startEvent: event) { [weak self] r in
                guard let self else { return false }
                return !(self.item(atRow: r) is FileListView.GroupNode)
            }
            return
        }

        // 未选中行按下拖拽 → 批量无框多选；已选中行按下拖拽 → 拖拽文件本身（Shift 连选仍交由系统原生处理）
        let isAlreadySelected = selectedRowIndexes.contains(row)
        if !isAlreadySelected && !event.modifierFlags.contains(.shift) {
            BlankAreaMarqueeSelector.track(in: self, startEvent: event, clickedRow: row) { [weak self] r in
                guard let self else { return false }
                return !(self.item(atRow: r) is FileListView.GroupNode)
            }
            return
        }

        // 判断该项在点击前是否已被单独选中，并且点击在文件名文本区域（若本次点击刚退出了重命名，则不重新触发重命名）
        let wasAlreadySingleSelected = (selectedRowIndexes.count == 1 && selectedRowIndexes.contains(row))
        let hitName = isPointInName?(row, point) ?? false
        let renameCandidate: Int? = (!didEndEditingOnThisClick && wasAlreadySingleSelected && hitName && !event.modifierFlags.contains(.command) && !event.modifierFlags.contains(.shift)) ? row : nil

        didStartNativeDrag = false
        super.mouseDown(with: event)

        // 若未发生拖拽，且是对已单选项文件名的单次单击：延迟双击间隔触发就地重命名
        if !didStartNativeDrag, !mouseDidDrag, let r = renameCandidate,
           selectedRow == r, selectedRowIndexes.count == 1, event.clickCount == 1 {
            let delay = NSEvent.doubleClickInterval
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.mouseDidDrag, !self.didStartNativeDrag,
                      self.selectedRow == r, self.selectedRowIndexes.count == 1 else { return }
                self.onTriggerRename?(r)
            }
            pendingRenameWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        mouseDidDrag = true
        pendingRenameWorkItem?.cancel()
        pendingRenameWorkItem = nil
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDidDrag = false
        super.mouseUp(with: event)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onDropHighlightClear?()
        super.draggingExited(sender)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        onDropHighlightClear?()
        super.draggingEnded(sender)
    }
}

// MARK: - 表头

/// 自绘表头：列名加粗、列之间有贯通的竖线、排序用与左右箭头同风格的细箭头图标。
/// 右键表头可以控制显示哪些列（访达同款），并随列表水平滚动同步平移。
private final class ListHeaderBar: NSView {

    var onSort: ((SortField) -> Void)?
    /// 右键表头：返回列显示设置菜单。
    var onContextMenu: (() -> NSMenu?)?

    private var layout = FileListView.ColumnLayout()
    private var sortField: SortField = .name
    private var ascending = true
    var scrollOffsetX: CGFloat = 0 {
        didSet {
            guard abs(oldValue - scrollOffsetX) > 0.05 else { return }
            needsDisplay = true
        }
    }

    override var isFlipped: Bool { true }

    // MARK: 排序

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let docX = point.x + scrollOffsetX
        // 名称列
        let nameRight = layout.nameRect.maxX
        if docX >= 0 && docX < nameRight {
            onSort?(.name)
            return
        }
        // 其它列
        for entry in layout.entries where docX >= entry.rect.minX && docX <= entry.rect.maxX {
            if let field = entry.column.sortField { onSort?(field) }
            return
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.paneBackground.setFill()
        bounds.fill()

        let height = bounds.height

        // 注意：列之间的竖线不在这里画——统一交给上层的 ColumnDividerLayer，
        // 保证每个列间隙从头到尾只有一条线，不会出现表头一条、正文一条的错位。

        // 名称列
        let nameRight = layout.nameRect.maxX
        drawTitle("名称".localized,
                  in: NSRect(x: FileListView.headerNameX - scrollOffsetX,
                             y: 0,
                             width: max(0, nameRight - FileListView.headerNameX),
                             height: height),
                  inset: 0,
                  sorted: sortField == .name)

        // 其它列
        for entry in layout.entries {
            let rect = entry.rect.offsetBy(dx: -scrollOffsetX, dy: 0)
            drawTitle(entry.column.title, in: rect, inset: 6,
                      sorted: entry.column.sortField == sortField)
        }

        // 底部细线
        Theme.hairline.setFill()
        NSRect(x: 0, y: height - 1, width: bounds.width, height: 1).fill()
    }

    /// 画一列的标题（加粗）。所有表头文字统一左对齐，排序中的列在文字右侧补一个细箭头。
    /// 注意：列布局里 entry.rect 的高度为 0，垂直居中必须用表头自身高度。
    private func drawTitle(_ text: String, in rect: NSRect, inset: CGFloat, sorted: Bool) {
        let h = bounds.height
        let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let attributed = NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: sorted ? NSColor.labelColor : NSColor.secondaryLabelColor
        ])
        let textSize = attributed.size()
        let arrowGap: CGFloat = 4
        let arrowW: CGFloat = 9
        let available = max(0, rect.width - inset * 2 - (sorted ? arrowGap + arrowW : 0))
        let drawWidth = min(textSize.width, available)
        // 表头文字统一左对齐
        let x = rect.minX + inset
        attributed.draw(with: NSRect(x: x,
                                     y: (h - textSize.height) / 2 + 1,
                                     width: drawWidth,
                                     height: textSize.height),
                        options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        guard sorted else { return }
        // 排序箭头放到列的最右侧（贴右边界），与列名文字脱开
        let arrowX = rect.maxX - inset - arrowW
        drawSortArrow(in: NSRect(x: arrowX, y: 0, width: arrowW, height: h), up: ascending)
    }

    /// 排序箭头：细而浅灰的小三角（参考系统风格，比之前更小更灰）。
    private func drawSortArrow(in rect: NSRect, up: Bool) {
        let halfWidth: CGFloat = 2.8
        let halfHeight: CGFloat = 2.0
        let path = NSBezierPath()
        let cx = rect.minX + rect.width / 2
        let cy = rect.midY
        if up {
            path.move(to: NSPoint(x: cx - halfWidth, y: cy + halfHeight))
            path.line(to: NSPoint(x: cx, y: cy - halfHeight))
            path.line(to: NSPoint(x: cx + halfWidth, y: cy + halfHeight))
        } else {
            path.move(to: NSPoint(x: cx - halfWidth, y: cy - halfHeight))
            path.line(to: NSPoint(x: cx, y: cy + halfHeight))
            path.line(to: NSPoint(x: cx + halfWidth, y: cy - halfHeight))
        }
        path.lineWidth = 1.1
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        NSColor.secondaryLabelColor.setStroke()
        path.stroke()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onContextMenu?() ?? super.menu(for: event)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func apply(layout: FileListView.ColumnLayout, sort: SortField, ascending: Bool) {
        self.layout = layout
        self.sortField = sort
        self.ascending = ascending
        needsDisplay = true
    }
}

// MARK: - 列分隔线层

/// 列之间的分隔线层：覆盖整块列表区域（表头 + 正文），从上到下贯穿，
/// **每个列间隙以及最右侧列右边缘各有一条线**。
///
/// 它同时是唯一的列宽拖拽入口——竖线在表头还是在正文都能拖，双击分隔线可自动适配列宽：
/// 命中竖线时接管鼠标事件，其余位置一律穿透给下层（表头排序、列表选中照常）。
private final class ColumnDividerLayer: NSView {

    weak var owner: FileListView?
    private var layout = FileListView.ColumnLayout()
    /// 分隔线命中容差（像素）。
    private let tolerance: CGFloat = 5
    var scrollOffsetX: CGFloat = 0
    private var isDraggingDivider: Bool = false
    private var activeDividerTarget: ResizableColumn?
    private var hoveredDividerTarget: ResizableColumn?
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    func apply(layout: FileListView.ColumnLayout) {
        self.layout = layout
        needsDisplay = true
    }

    /// 只有点在竖线附近才接管鼠标事件，其余穿透给下层视图；绝对不抢占悬浮滚动条点击。
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let owner else { return nil }
        if let field = InlineRenameField.activeField, let winPoint = superview?.convert(point, to: nil),
           field.containsWindowPoint(winPoint) {
            return nil
        }
        let local = convert(point, from: superview)

        // 优先将事件让给悬浮滚动条，避免最右侧列边缘挡住垂直滚动条的点击/拖拽
        if owner.isPointInScroller(local, in: self) {
            return nil
        }

        let docX = local.x + owner.scrollOffsetX
        guard owner.divider(at: docX, tolerance: tolerance) != nil else { return nil }
        return super.hitTest(point)
    }

    override func mouseMoved(with event: NSEvent) {
        guard let owner, !isDraggingDivider else { return }
        if let topHit = window?.contentView?.hitTest(event.locationInWindow), topHit is SplitterView {
            if hoveredDividerTarget != nil {
                hoveredDividerTarget = nil
                needsDisplay = true
            }
            return
        }
        // 如果光标在垂直或水平滚动条上方，重置列线 hover 并穿透
        if owner.isWindowPointInScroller(event.locationInWindow) {
            owner.updateHoveredRow(atWindowPoint: nil)
            if hoveredDividerTarget != nil {
                hoveredDividerTarget = nil
                needsDisplay = true
            }
            return
        }
        owner.updateHoveredRow(atWindowPoint: event.locationInWindow)
        if let field = InlineRenameField.activeField, field.window === window,
           field.containsWindowPoint(event.locationInWindow) {
            if hoveredDividerTarget != nil {
                hoveredDividerTarget = nil
                needsDisplay = true
            }
            NSCursor.iBeam.set()
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        let docX = point.x + owner.scrollOffsetX
        let hit = owner.divider(at: docX, tolerance: tolerance)?.target
        let wasHovering = (hoveredDividerTarget != nil)
        if hoveredDividerTarget != hit {
            hoveredDividerTarget = hit
            needsDisplay = true
        }
        if wasHovering && hit == nil && InlineRenameField.activeField == nil {
            NSCursor.arrow.set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        owner?.updateHoveredRow(atWindowPoint: nil)
        if hoveredDividerTarget != nil {
            hoveredDividerTarget = nil
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let owner else { return }
        let point = convert(event.locationInWindow, from: nil)
        let docX = point.x + owner.scrollOffsetX
        guard let divider = owner.divider(at: docX, tolerance: tolerance) else { return }
        if event.clickCount == 2 {
            owner.autoFitColumn(divider.target)
            return
        }
        isDraggingDivider = true
        activeDividerTarget = divider.target
        needsDisplay = true
        owner.beginColumnResize(divider.target, startWindowX: event.locationInWindow.x)
    }

    override func mouseDragged(with event: NSEvent) {
        owner?.updateColumnResize(currentWindowX: event.locationInWindow.x)
    }

    override func mouseUp(with event: NSEvent) {
        isDraggingDivider = false
        activeDividerTarget = nil
        needsDisplay = true
        owner?.endColumnResize()
    }

    /// 鼠标正好停在竖线上时的滚轮事件转发给列表，否则列表会滚不动。
    override func scrollWheel(with event: NSEvent) {
        owner?.listScrollView.scrollWheel(with: event)
    }

    /// 竖线上显示调整宽度的光标：双向可拖用系统箭头，到边界时换成单向箭头。
    override func resetCursorRects() {
        super.resetCursorRects()
        guard let owner else { return }
        let offsetX = owner.scrollOffsetX
        for divider in owner.dividers() {
            let viewX = divider.x - offsetX
            let leftTol = tolerance
            let rightTol = divider.isRightmost ? tolerance + 8 : tolerance
            guard viewX + rightTol >= 0 && viewX - leftTol <= bounds.width else { continue }
            let range = owner.widthRange(for: divider.target)
            let cursor = ColumnResizeCursor.cursor(for: range.direction(for: owner.currentWidth(of: divider.target)))
            addCursorRect(NSRect(x: viewX - leftTol, y: 0,
                                 width: leftTol + rightTol, height: bounds.height),
                          cursor: cursor)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let owner else { return }
        // 设备像素级 1px 发丝线：整数设备像素对齐，任何屏幕都清晰不糊。
        let scale = (window?.screen?.backingScaleFactor) ?? 1
        let offsetX = owner.scrollOffsetX

        NSGraphicsContext.current?.saveGraphicsState()
        // 排除可视区域内的所有分组标题行矩形，防止竖线切断分组标题
        if owner.hasGroupHeaders, let outline = owner.outlineView as NSOutlineView? {
            let visibleRect = outline.visibleRect
            let visibleRows = outline.rows(in: visibleRect)
            if visibleRows.length > 0 {
                let clipPath = NSBezierPath(rect: bounds)
                for row in visibleRows.location..<(visibleRows.location + visibleRows.length) {
                    if let item = outline.item(atRow: row), item is FileListView.GroupNode {
                        let rowRectInOutline = outline.rect(ofRow: row)
                        let rowRectInLayer = self.convert(rowRectInOutline, from: outline)
                        clipPath.appendRect(rowRectInLayer)
                    }
                }
                clipPath.windingRule = .evenOdd
                clipPath.addClip()
            }
        }

        for div in owner.dividers() {
            let viewX = div.x - offsetX
            guard viewX >= -4 && viewX <= bounds.width + 4 else { continue }
            let state: ColumnDividerStyle.State
            if isDraggingDivider && activeDividerTarget == div.target {
                state = .dragging
            } else if !isDraggingDivider && hoveredDividerTarget == div.target {
                state = .hovered
            } else {
                state = .normal
            }
            ColumnDividerStyle.drawVerticalLine(atX: viewX, height: bounds.height, scale: scale, state: state)
        }
        NSGraphicsContext.current?.restoreGraphicsState()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

// MARK: - 调整宽度的光标

/// 列宽拖拽用的光标：
/// - 双向可拖 → 系统标准的左右箭头
/// - 已到最小宽度 → 只能往右拖（变宽），显示「右侧箭头 + 左侧挡板」
/// - 已到最大宽度 → 只能往左拖（变窄），显示「左侧箭头 + 右侧挡板」
enum ColumnResizeCursor {

    private static var cache: [Int: NSCursor] = [:]

    /// direction：1 = 只能往右，-1 = 只能往左，0 = 双向
    static func cursor(for direction: Int) -> NSCursor {
        if direction == 0 { return .resizeLeftRight }
        if let cached = cache[direction] { return cached }
        let cursor = NSCursor(image: image(for: direction), hotSpot: NSPoint(x: 8, y: 8))
        cache[direction] = cursor
        return cursor
    }

    private static func image(for direction: Int) -> NSImage {
        let size = NSSize(width: 16, height: 16)
        let image = NSImage(size: size, flipped: false) { _ in
            let shape = NSBezierPath()
            let midY: CGFloat = 8
            if direction > 0 {
                // 只能往右：左侧挡板 + 右箭头
                shape.appendRect(NSRect(x: 3, y: 4, width: 1.5, height: 8))
                shape.appendRect(NSRect(x: 4.5, y: 7, width: 5.5, height: 2))
                shape.move(to: NSPoint(x: 12.5, y: midY))
                shape.line(to: NSPoint(x: 8.5, y: midY + 3.2))
                shape.line(to: NSPoint(x: 8.5, y: midY - 3.2))
                shape.close()
            } else {
                // 只能往左：右侧挡板 + 左箭头
                shape.appendRect(NSRect(x: 11.5, y: 4, width: 1.5, height: 8))
                shape.appendRect(NSRect(x: 6, y: 7, width: 5.5, height: 2))
                shape.move(to: NSPoint(x: 3.5, y: midY))
                shape.line(to: NSPoint(x: 7.5, y: midY + 3.2))
                shape.line(to: NSPoint(x: 7.5, y: midY - 3.2))
                shape.close()
            }
            // 白色描边 + 黑色填充：任何底色上都看得清
            shape.lineWidth = 3
            shape.lineJoinStyle = .round
            NSColor.white.setStroke()
            shape.stroke()
            NSColor.black.setFill()
            shape.fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}

// MARK: - 行单元格

/// 文件行：图标 + 名称 + 若干属性列（列的组合由用户设置决定）。
private final class FileRowCell: NSTableCellView {
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let pathLabel = NSTextField(labelWithString: "")
    private let locateButton = HoverLocateButton()
    private let tagDotsView = TagDotsView()
    /// 每种列一个标签，按需创建。
    private var valueLabels: [ListColumn: NSTextField] = [:]
    private let sizeCalcButton = ClickableSizeDashButton()
    private var sizeSpinner: NSProgressIndicator?
    private var isSizeCalculating = false
    private var isSizeClickableDash = false
    /// 列布局的来源：始终取列表里的最新布局，列宽变化后行内列位置不会停留在旧值。
    weak var owner: FileListView?
    /// 当前显示的文件（补建列标签时要按它填值）。
    private var item: FileItem?

    private var renameField: InlineRenameField?
    var isInlineEditing: Bool { renameField != nil }
    var onCommitRename: ((String) -> Void)?
    var onCancelRename: (() -> Void)?

    /// 斑马线条纹底色。nil = 不画底色（透出下层的行背景与蓝色选中高亮）。
    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        for field in [icon, title, pathLabel, locateButton, tagDotsView] as [NSView] {
            field.translatesAutoresizingMaskIntoConstraints = true
            field.autoresizingMask = []
        }
        icon.imageScaling = .scaleProportionallyDown
        icon.unregisterDraggedTypes()

        title.font = .systemFont(ofSize: 13)
        title.lineBreakMode = .byTruncatingMiddle
        title.isEditable = false
        title.isSelectable = false

        pathLabel.font = .systemFont(ofSize: 11.5)
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.isEditable = false
        pathLabel.isSelectable = false
        pathLabel.isHidden = true

        locateButton.bezelStyle = .inline
        locateButton.isBordered = false
        locateButton.image = Theme.symbol("arrow.up.forward.square", size: 12.5, weight: .regular)
        locateButton.imagePosition = .imageOnly
        locateButton.toolTip = "定位到所在文件夹".localized
        locateButton.target = self
        locateButton.action = #selector(locateClicked)
        locateButton.isHidden = true

        sizeCalcButton.translatesAutoresizingMaskIntoConstraints = true
        sizeCalcButton.autoresizingMask = []
        sizeCalcButton.toolTip = "点击计算大小".localized
        sizeCalcButton.target = self
        sizeCalcButton.action = #selector(sizeDashButtonClicked)
        sizeCalcButton.isHidden = true

        for field in [icon, title, pathLabel, locateButton, sizeCalcButton, tagDotsView] as [NSView] { addSubview(field) }
    }

    @objc private func locateClicked() {
        guard let item else { return }
        owner?.onLocateItem?(item)
    }

    func setHoverLocateVisible(_ visible: Bool) {
        let shouldShow = visible && renameField == nil
        guard locateButton.isHidden == shouldShow else { return }
        locateButton.isHidden = !shouldShow
        updateFrames()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewWillMove(toSuperview newSuperview: NSView?) {
        if newSuperview == nil, let field = renameField {
            renameField = nil
            field.cancelSilently()
            title.isHidden = false
        }
        super.viewWillMove(toSuperview: newSuperview)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        tagDotsView.setColors([])
        tagDotsView.isHidden = true
        pathLabel.stringValue = ""
        pathLabel.toolTip = nil
        pathLabel.isHidden = true
        locateButton.isHidden = true
        isSizeClickableDash = false
        sizeCalcButton.isHidden = true
        setSizeCalculating(false)
        if let field = renameField {
            renameField = nil
            field.cancelSilently()
            title.isHidden = false
        }
    }

    // MARK: - 就地重命名

    func isPointInName(_ pointInOutline: NSPoint, in outline: NSOutlineView) -> Bool {
        guard !isInlineEditing else { return false }
        let local = convert(pointInOutline, from: outline)
        guard local.y >= 0 && local.y <= bounds.height else { return false }
        // 严格匹配文件名文字实际渲染的区域（与访达一致：仅点击文件名文字本身才触发重命名，点击图标、同行空白处或其他列均不触发）
        let font = title.font ?? .systemFont(ofSize: 13)
        let rawTextW = ceil((title.stringValue as NSString).size(withAttributes: [.font: font]).width) + 4
        let actualTextW = title.frame.width > 0 ? min(title.frame.width, rawTextW) : rawTextW
        let textMinX = title.frame.minX
        let textMaxX = textMinX + actualTextW
        return local.x >= textMinX && local.x <= textMaxX
    }

    func startInlineEditing() {
        guard renameField == nil, let window else { return }
        let currentName = item?.name ?? title.stringValue
        let isDir = item?.isNavigable ?? false

        let field = InlineRenameField(
            text: currentName,
            isDirectory: isDir,
            font: title.font ?? .systemFont(ofSize: 13),
            alignment: .left
        )
        self.renameField = field
        title.isHidden = true
        pathLabel.isHidden = true
        locateButton.isHidden = true
        tagDotsView.isHidden = true
        addSubview(field)
        updateFrames()

        field.onTextChange = { [weak self] _ in
            self?.updateFrames()
        }
        field.onEndEditing = { [weak self] finalText, shouldCommit in
            guard let self else { return }
            self.renameField = nil
            self.title.isHidden = false
            self.pathLabel.isHidden = self.pathLabel.stringValue.isEmpty
            self.updateColors()
            self.updateFrames()
            if let doc = self.owner?.listScrollView.documentView {
                self.window?.makeFirstResponder(doc)
            }
            NSCursor.arrow.set()

            let original = self.item?.name ?? ""
            if shouldCommit {
                let newName = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
                if newName.isEmpty || newName == original {
                    self.title.stringValue = original
                } else {
                    self.onCommitRename?(newName)
                }
            } else {
                self.title.stringValue = original
                self.onCancelRename?()
            }
        }

        field.beginEditing(in: window)
    }

    /// 按列表当前的列布局摆放图标、文件名与各列内容。
    ///
    /// 列矩形是「列表坐标」（列表左沿为 0），表头与列分隔线都画在这个坐标系上。
    /// NSOutlineView 会把单元格整体按层级右移 `dx`（缩进）。因此在单元格局部坐标里：
    /// - 名称列的图标/文件名要保持常量 `nameIconX`/`nameTextX`，这样单元格右移 dx 后，
    ///   它们在列表坐标里自然落在 `nameIconX + dx`，即随层级右移、与展开三角保持固定间距；
    /// - 其余列（大小/种类/修改日期）要在固定列位、不随层级缩进，所以减掉 dx。
    func updateFrames() {
        // 只有真正挂在列表里（同一个窗口）时，单元格与列表之间的坐标偏移才可测量。
        guard let owner, bounds.height > 0, let window, window === owner.window else { return }
        let rowHeight = bounds.height
        let layout = owner.columnLayout
        let dx = convert(NSPoint.zero, to: owner.outlineView).x

        let iconSize = owner.iconSize
        let nameIconX: CGFloat = ViewLayoutMetrics.List.rowIconInset
        let iconTextGap: CGFloat = ViewLayoutMetrics.Row.textGap(for: iconSize)
        let nameTextX: CGFloat = nameIconX + iconSize + iconTextGap

        let iconY = floor((rowHeight - iconSize) / 2)
        icon.frame = NSRect(x: nameIconX,
                            y: iconY,
                            width: iconSize, height: iconSize)
        let nameRight = layout.nameRect.maxX - 8
        // 使用字体真实行高 + 光学微调，确保图标、文件名与右侧辅助列严格水平居中且共基线对齐访达
        let textHeight: CGFloat = ceil(title.fittingSize.height)
        let textY: CGFloat = (rowHeight - textHeight) / 2 + ViewLayoutMetrics.Row.textVerticalOffset
        let nameX = nameTextX
        let localNameRight = nameRight - dx
        let maxAvailableWidth = max(54, localNameRight - nameX + 2)

        if let field = renameField {
            let font = field.font ?? .systemFont(ofSize: 13)
            let currentStr = (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
            let textW = (currentStr as NSString).size(withAttributes: [.font: font]).width
            let editWidth = min(maxAvailableWidth, max(54, ceil(textW) + 20))
            let editHeight: CGFloat = max(textHeight + 3, iconSize + 3)
            let targetFrame = NSRect(x: nameX - 2,
                                     y: floor((rowHeight - editHeight) / 2),
                                     width: editWidth,
                                     height: editHeight)
            if field.frame != targetFrame {
                field.frame = targetFrame
            }
            tagDotsView.isHidden = true
            let titleTarget = NSRect(x: nameX, y: textY, width: editWidth, height: textHeight)
            if title.frame != titleTarget {
                title.frame = titleTarget
            }
        } else {
            var rightEdge = localNameRight
            let tagCount = item?.tags.count ?? 0
            if tagCount > 0 {
                let dotsW = TagDotsView.preferredWidth(count: tagCount)
                let tagX = rightEdge - dotsW
                tagDotsView.isHidden = false
                tagDotsView.frame = NSRect(x: tagX,
                                           y: floor((rowHeight - 12) / 2),
                                           width: dotsW, height: 12)
                rightEdge = tagX - 6
            } else {
                tagDotsView.isHidden = true
            }

            if !locateButton.isHidden {
                let btnW: CGFloat = 17
                let btnH: CGFloat = 17
                let btnRight = tagCount > 0 ? rightEdge : (layout.nameRect.maxX - dx - 2)
                let btnX = btnRight - btnW
                locateButton.frame = NSRect(x: btnX,
                                            y: floor((rowHeight - btnH) / 2),
                                            width: btnW, height: btnH)
                rightEdge = btnX
            }

            let areaWidth = max(0, rightEdge - nameX)

            if !pathLabel.isHidden, !pathLabel.stringValue.isEmpty, areaWidth > 72 {
                let naturalNameW = ceil(title.fittingSize.width)
                let minPathW: CGFloat = 68
                let maxNameW = max(60, areaWidth - minPathW - 6)
                let actualNameW = min(naturalNameW, maxNameW)
                title.frame = NSRect(x: nameX,
                                     y: textY,
                                     width: actualNameW,
                                     height: textHeight)
                let pathX = nameX + actualNameW + 6
                let pathW = max(0, areaWidth - actualNameW - 6)
                let pathH = ceil(pathLabel.fittingSize.height)
                let pathY = textY + (textHeight - pathH) / 2
                pathLabel.frame = NSRect(x: pathX,
                                         y: pathY,
                                         width: pathW,
                                         height: pathH)
            } else {
                title.frame = NSRect(x: nameX,
                                     y: textY,
                                     width: areaWidth,
                                     height: textHeight)
            }
        }

        let shown = Set(layout.entries.map { $0.column })
        for entry in layout.entries {
            let label = valueLabels[entry.column] ?? makeValueLabel(for: entry.column, item: item)
            label.isHidden = false
            let rect = entry.rect.offsetBy(dx: -dx, dy: 0)
            if entry.column == .size {
                label.alignment = .right
                label.frame = NSRect(x: rect.minX, y: textY,
                                     width: max(0, rect.width - 6), height: textHeight)
                label.isHidden = isSizeCalculating || isSizeClickableDash
                sizeCalcButton.isHidden = !isSizeClickableDash || isSizeCalculating
                if !sizeCalcButton.isHidden {
                    let btnW = max(24, rect.width - 6)
                    let btnH = max(18, rowHeight - 2)
                    sizeCalcButton.frame = NSRect(
                        x: rect.minX,
                        y: floor((rowHeight - btnH) / 2),
                        width: btnW,
                        height: btnH
                    )
                }
                if let spinner = sizeSpinner {
                    spinner.isHidden = !isSizeCalculating
                    let dim: CGFloat = 12
                    spinner.frame = NSRect(
                        x: max(rect.minX, rect.maxX - 6 - dim),
                        y: floor((rowHeight - dim) / 2),
                        width: dim,
                        height: dim
                    )
                }
            } else {
                label.alignment = .left
                label.frame = NSRect(x: rect.minX + 6, y: textY,
                                     width: max(0, rect.width - 10), height: textHeight)
            }
        }
        for (column, label) in valueLabels where !shown.contains(column) {
            label.isHidden = true
            if column == .size {
                sizeSpinner?.isHidden = true
                sizeCalcButton.isHidden = true
            }
        }
    }

    /// frame 变化（新行、复用行、列宽变化）时立即摆好内容。
    ///
    /// 不能只依赖 `layout()`：单元格先 `configure`、后由 AppKit 赋予真实行高，
    /// 那一轮 `layout()` 里 `bounds.height` 还是 0（`updateFrames` 会提前返回），
    /// 之后不会再回调，于是整行空白，直到下一次点击触发布局才恢复正常。
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateFrames()
    }

    override func layout() {
        super.layout()
        updateFrames()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateFrames()
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            updateColors()
        }
    }

    private func updateColors() {
        let isEmphasized = (backgroundStyle == .emphasized)
        let primaryColor: NSColor = isEmphasized
            ? .white
            : (item?.isHidden == true ? .secondaryLabelColor : .labelColor)
        let secondaryColor: NSColor = isEmphasized
            ? NSColor.white.withAlphaComponent(0.85)
            : .secondaryLabelColor

        title.textColor = primaryColor
        pathLabel.textColor = isEmphasized
            ? NSColor.white.withAlphaComponent(0.72)
            : .tertiaryLabelColor
        locateButton.isEmphasizedRow = isEmphasized
        sizeCalcButton.isEmphasizedRow = isEmphasized
        for (_, label) in valueLabels {
            label.textColor = secondaryColor
        }
    }

    func configure(with item: FileItem, pathSuffix: String? = nil) {
        self.item = item
        if let suffix = pathSuffix, !suffix.isEmpty {
            pathLabel.stringValue = suffix
            pathLabel.toolTip = item.url.deletingLastPathComponent().path
            pathLabel.isHidden = false
        } else {
            pathLabel.stringValue = ""
            pathLabel.toolTip = nil
            pathLabel.isHidden = true
        }
        IconCache.shared.applyIconOrThumbnail(for: item, maxDimension: AppSettings.listIconSize, to: icon) { [weak self] in
            self?.item?.url
        }
        title.stringValue = item.name
        tagDotsView.setColors(item.tagColors)
        for (column, label) in valueLabels {
            configureLabel(label, for: column, item: item)
        }
        updateColors()
        updateFrames()
    }

    private func setSizeCalculating(_ calculating: Bool) {
        isSizeCalculating = calculating
        if calculating {
            let spinner: NSProgressIndicator
            if let existing = sizeSpinner {
                spinner = existing
            } else {
                let s = NSProgressIndicator()
                s.style = .spinning
                s.controlSize = .mini
                s.isDisplayedWhenStopped = false
                s.translatesAutoresizingMaskIntoConstraints = true
                s.autoresizingMask = []
                addSubview(s)
                sizeSpinner = s
                spinner = s
            }
            spinner.isHidden = false
            spinner.startAnimation(nil)
            valueLabels[.size]?.isHidden = true
        } else {
            sizeSpinner?.stopAnimation(nil)
            sizeSpinner?.isHidden = true
            if let sizeLabel = valueLabels[.size], owner?.columnLayout.entries.contains(where: { $0.column == .size }) == true {
                sizeLabel.isHidden = false
            }
        }
        updateFrames()
    }

    @objc private func sizeDashButtonClicked() {
        guard let item,
              item.isNavigable,
              !item.isPackage,
              !AppSettings.calculateFolderSizes,
              BundleSizeCache.shared.size(for: item.url) == nil,
              !BundleSizeCache.shared.isCalculating(url: item.url),
              let scope = owner?.sizeScope else { return }

        let targetURL = item.url
        isSizeClickableDash = false
        sizeCalcButton.isHidden = true
        setSizeCalculating(true)
        BundleSizeCache.shared.requestCancellableSize(for: targetURL, scope: scope) { [weak self] size in
            guard let self, self.item?.url == targetURL else { return }
            self.setSizeCalculating(false)
            if let size {
                self.isSizeClickableDash = false
                self.sizeCalcButton.isHidden = true
                self.valueLabels[.size]?.stringValue = Format.bytes(size)
                self.valueLabels[.size]?.isHidden = false
            } else {
                self.isSizeClickableDash = true
                self.valueLabels[.size]?.stringValue = "--"
                self.updateFrames()
            }
        }
    }

    private func configureLabel(_ label: NSTextField, for column: ListColumn, item: FileItem) {
        if column == .size {
            if item.isPackage || (item.isNavigable && AppSettings.calculateFolderSizes) {
                isSizeClickableDash = false
                sizeCalcButton.isHidden = true
                setSizeCalculating(false)
                label.toolTip = nil
                if let cached = BundleSizeCache.shared.size(for: item.url) {
                    label.stringValue = Format.bytes(cached)
                } else {
                    label.stringValue = "--"
                    BundleSizeCache.shared.requestSize(for: item.url) { [weak self, weak label] size in
                        guard let self, let label, self.item?.url == item.url else { return }
                        label.stringValue = Format.bytes(size)
                    }
                }
                return
            } else if item.isNavigable {
                if let cached = BundleSizeCache.shared.size(for: item.url) {
                    isSizeClickableDash = false
                    sizeCalcButton.isHidden = true
                    setSizeCalculating(false)
                    label.stringValue = Format.bytes(cached)
                    label.toolTip = nil
                } else if BundleSizeCache.shared.isCalculating(url: item.url) {
                    isSizeClickableDash = false
                    sizeCalcButton.isHidden = true
                    label.stringValue = ""
                    label.toolTip = nil
                    setSizeCalculating(true)
                } else {
                    setSizeCalculating(false)
                    isSizeClickableDash = true
                    label.stringValue = "--"
                    label.toolTip = nil
                }
                return
            } else {
                isSizeClickableDash = false
                sizeCalcButton.isHidden = true
                setSizeCalculating(false)
            }
        }
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = nil
        label.stringValue = column.value(for: item)
    }

    /// 按需创建某一列的标签（列显示设置随时可变，缺哪列补哪列）。
    private func makeValueLabel(for column: ListColumn, item: FileItem?) -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.translatesAutoresizingMaskIntoConstraints = true
        label.autoresizingMask = []
        label.font = .systemFont(ofSize: 13)
        label.textColor = (backgroundStyle == .emphasized) ? NSColor.white.withAlphaComponent(0.85) : .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        valueLabels[column] = label
        if let item {
            configureLabel(label, for: column, item: item)
        }
        return label
    }
}

private final class GroupRowCell: NSTableCellView {
    private let headerView = GroupHeaderContentView(horizontalInset: 12)

    var onToggle: (() -> Void)? {
        get { headerView.onToggle }
        set { headerView.onToggle = newValue }
    }

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        headerView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(headerView)
        NSLayoutConstraint.activate([
            headerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerView.topAnchor.constraint(equalTo: topAnchor),
            headerView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(title: String, count: Int, collapsed: Bool) {
        headerView.configure(title: title, count: count, collapsed: collapsed)
    }
}

/// 列表行右侧悬浮定位按钮：无灰底，悬停图标变浅蓝色、按下变深蓝色，并显示手型光标。
private final class HoverLocateButton: NSButton {
    private var tracking: NSTrackingArea?
    private var isHovered = false {
        didSet {
            guard oldValue != isHovered else { return }
            updateAppearance()
        }
    }
    private var isPressed = false {
        didSet {
            guard oldValue != isPressed else { return }
            updateAppearance()
        }
    }
    var isEmphasizedRow = false {
        didSet { updateAppearance() }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        updateAppearance()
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
        isHovered = true
        NSCursor.pointingHand.set()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        defer { isPressed = false }
        guard let window else { return }
        while true {
            guard let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) else { break }
            let local = convert(next.locationInWindow, from: nil)
            let inside = bounds.contains(local)
            isPressed = inside
            if next.type == .leftMouseUp {
                if inside, let action {
                    sendAction(action, to: target)
                }
                break
            }
        }
    }

    override var isHidden: Bool {
        didSet {
            if isHidden {
                isHovered = false
                isPressed = false
            }
        }
    }

    private func updateAppearance() {
        if isPressed {
            contentTintColor = isEmphasizedRow
                ? NSColor(srgbRed: 0.08, green: 0.25, blue: 0.58, alpha: 1.0)
                : NSColor(srgbRed: 0.0, green: 0.36, blue: 0.82, alpha: 1.0)
        } else if isHovered {
            contentTintColor = isEmphasizedRow
                ? NSColor(srgbRed: 0.72, green: 0.89, blue: 1.0, alpha: 1.0)
                : NSColor.systemBlue.withAlphaComponent(0.88)
        } else {
            contentTintColor = isEmphasizedRow
                ? NSColor.white.withAlphaComponent(0.9)
                : .secondaryLabelColor
        }
    }
}

/// 列表大小列可点击的 `--` 按钮：铺满整个「大小」列区域，平时右对齐显示灰色 `--`；
/// 鼠标移入该行大小列时自动切换为右侧刷新/计算图标（浅蓝悬停、深蓝按下、手型光标），点击触发计算文件夹大小。
private final class ClickableSizeDashButton: NSButton {
    private var tracking: NSTrackingArea?
    private let calcIcon = Theme.symbol("arrow.clockwise", size: 11.5, weight: .medium)
    private var isHovered = false {
        didSet {
            guard oldValue != isHovered else { return }
            needsDisplay = true
        }
    }
    private var isPressed = false {
        didSet {
            guard oldValue != isPressed else { return }
            needsDisplay = true
        }
    }
    var isEmphasizedRow = false {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        bezelStyle = .inline
        isBordered = false
        title = ""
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
        isHovered = true
        NSCursor.pointingHand.set()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        defer { isPressed = false }
        guard let window else { return }
        while true {
            guard let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) else { break }
            let local = convert(next.locationInWindow, from: nil)
            let inside = bounds.contains(local)
            isPressed = inside
            if next.type == .leftMouseUp {
                if inside, let action {
                    sendAction(action, to: target)
                }
                break
            }
        }
    }

    override var isHidden: Bool {
        didSet {
            if isHidden {
                isHovered = false
                isPressed = false
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHovered || isPressed {
            guard let icon = calcIcon else { return }
            let tint: NSColor
            if isPressed {
                tint = isEmphasizedRow
                    ? NSColor(srgbRed: 0.08, green: 0.25, blue: 0.58, alpha: 1.0)
                    : NSColor(srgbRed: 0.0, green: 0.36, blue: 0.82, alpha: 1.0)
            } else {
                tint = isEmphasizedRow
                    ? NSColor(srgbRed: 0.72, green: 0.89, blue: 1.0, alpha: 1.0)
                    : NSColor.systemBlue.withAlphaComponent(0.9)
            }
            let tinted = icon.copy() as! NSImage
            tinted.lockFocus()
            tint.set()
            NSRect(origin: .zero, size: tinted.size).fill(using: .sourceAtop)
            tinted.unlockFocus()
            tinted.isTemplate = false

            let dim = tinted.size
            let drawRect = NSRect(
                x: bounds.maxX - dim.width - 1,
                y: floor((bounds.height - dim.height) / 2),
                width: dim.width,
                height: dim.height
            )
            tinted.draw(in: drawRect)
        } else {
            let color: NSColor = isEmphasizedRow
                ? NSColor.white.withAlphaComponent(0.85)
                : .secondaryLabelColor
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13),
                .foregroundColor: color
            ]
            let str = NSAttributedString(string: "--", attributes: attrs)
            let sz = str.size()
            let pt = NSPoint(
                x: bounds.maxX - sz.width - 1,
                y: floor((bounds.height - sz.height) / 2)
            )
            str.draw(at: pt)
        }
    }
}
