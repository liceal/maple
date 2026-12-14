import AppKit
import QuartzCore

/// 图标视图：NSCollectionView 网格，支持分组标题、访达风格胶囊高亮、框选与快速双击响应，
/// 以及浏览器级丝滑的触摸板双指左右滑动前进/回退手势。
final class FileIconView: NSView {

    var onOpen: ((FileItem) -> Void)?
    var onSelectionChange: ((Set<URL>) -> Void)?
    var onActivate: (() -> Void)?
    var keyHandler: ((NSEvent) -> Bool)?
    var menuProvider: ((FileItem?) -> NSMenu?)?
    var onFileRenamed: ((URL, URL) -> Void)?
    var currentFolderURL: URL?
    var onDropFiles: (([URL], URL, Bool) -> Void)?

    /// 触摸板双指左右滑动手势回调（右滑回退上一级 / 历史后退，左滑历史前进）。
    var canSwipeBack: (() -> Bool)?
    var canSwipeForward: (() -> Bool)?
    var onSwipeBack: (() -> Void)?
    var onSwipeForward: (() -> Void)?

    /// 当前所属窗格是否处于焦点状态（多窗格管理用）。
    var isPaneActive: Bool = false {
        didSet {
            guard oldValue != isPaneActive else { return }
            updateVisibleSelectionStates()
        }
    }

    private let scroll = IconScrollView()
    private let flowLayout = NSCollectionViewFlowLayout()
    private let collection = KeyCollectionView()
    private let swipeBadge = SwipeIndicatorBadge()
    private let dropHighlightView = DropTargetOverlay()
    private var sections: [FileSection] = []
    private var collapseState = GroupCollapseState()

    /// 触发回退/前进所需的有效手指水平位移阈值（pt，对标 Chrome 浏览器阻尼手感）。
    private let swipeTriggerThreshold: CGFloat = 128
    private var badgeLeadingConstraint: NSLayoutConstraint!
    private var badgeCenterYConstraint: NSLayoutConstraint!

    /// 当前图标尺寸（自适应计算）。
    var iconSize: CGFloat = Theme.gridIconSize
    private var lastAdaptiveWidth: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        layer?.masksToBounds = true

        let initialFrame = NSRect(x: 0, y: 0, width: 800, height: 600)
        scroll.frame = initialFrame
        collection.frame = initialFrame

        FileIconItem.iconSize = iconSize
        flowLayout.itemSize = Self.itemSize(for: iconSize)
        flowLayout.minimumInteritemSpacing = ViewLayoutMetrics.Icon.interitemSpacing
        flowLayout.minimumLineSpacing = ViewLayoutMetrics.Icon.lineSpacing
        flowLayout.sectionInset = ViewLayoutMetrics.Icon.sectionInset
        flowLayout.headerReferenceSize = .zero

        collection.wantsLayer = true
        collection.collectionViewLayout = flowLayout
        collection.isSelectable = true
        collection.allowsMultipleSelection = true
        collection.allowsEmptySelection = true
        collection.backgroundColors = [.controlBackgroundColor]
        collection.setDraggingSourceOperationMask(.every, forLocal: true)
        collection.setDraggingSourceOperationMask(.every, forLocal: false)
        collection.dataSource = self
        collection.delegate = self
        collection.register(FileIconItem.self, forItemWithIdentifier: FileIconItem.identifier)
        collection.register(IconSectionHeader.self,
                            forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
                            withIdentifier: IconSectionHeader.identifier)
        collection.menuProvider = { [weak self] item in self?.menuProvider?(item) }
        collection.keyHandler = { [weak self] event in self?.keyHandler?(event) ?? false }

        // 事件回调注入：双击即刻打开、空白处点击/框选通知、窗格激活
        collection.onActivate = { [weak self] in self?.onActivate?() }
        collection.itemProvider = { [weak self] indexPath in self?.item(at: indexPath) }
        collection.onOpenItem = { [weak self] item in self?.onOpen?(item) }
        collection.onTriggerRename = { [weak self] indexPath in self?.startRename(at: indexPath) }
        collection.isPointInName = { [weak self] indexPath, point in
            guard let self, let item = self.collection.item(at: indexPath) as? FileIconItem else { return false }
            return item.isPointInName(point, in: self.collection)
        }
        collection.onSelectionChanged = { [weak self] in
            guard let self else { return }
            self.onSelectionChange?(self.selectedURLs())
            self.updateVisibleSelectionStates()
        }
        collection.onFirstResponderChanged = { [weak self] in
            self?.updateVisibleSelectionStates()
        }
        collection.currentFolderURLProvider = { [weak self] in self?.currentFolderURL }
        collection.onDropFiles = { [weak self] urls, destURL, isCopy in
            self?.onDropFiles?(urls, destURL, isCopy)
        }
        collection.onDropHighlightChange = { [weak self] active in
            self?.dropHighlightView.isHidden = !active
        }

        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = collection
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = .controlBackgroundColor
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

        swipeBadge.translatesAutoresizingMaskIntoConstraints = false
        swipeBadge.alphaValue = 0
        swipeBadge.isHidden = true
        addSubview(swipeBadge)

        dropHighlightView.translatesAutoresizingMaskIntoConstraints = false
        dropHighlightView.isHidden = true
        addSubview(dropHighlightView)

        badgeLeadingConstraint = swipeBadge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -44)
        badgeCenterYConstraint = swipeBadge.centerYAnchor.constraint(equalTo: centerYAnchor)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),

            dropHighlightView.topAnchor.constraint(equalTo: topAnchor),
            dropHighlightView.bottomAnchor.constraint(equalTo: bottomAnchor),
            dropHighlightView.leadingAnchor.constraint(equalTo: leadingAnchor),
            dropHighlightView.trailingAnchor.constraint(equalTo: trailingAnchor),

            badgeLeadingConstraint,
            badgeCenterYConstraint,
            swipeBadge.widthAnchor.constraint(equalToConstant: SwipeIndicatorBadge.diameter),
            swipeBadge.heightAnchor.constraint(equalToConstant: SwipeIndicatorBadge.diameter)
        ])
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        collection.backgroundColors = [.controlBackgroundColor]
        scroll.backgroundColor = .controlBackgroundColor
        collection.reloadData()
        needsDisplay = true
    }

    // MARK: - 触摸板丝滑左右滑动手势（右滑回退 / 左滑前进，Chrome 级阻尼与触发阈值）

    private func handleSwipeBegin() {
        collection.layer?.removeAllAnimations()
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

        // 1. 视图层跟随手指产生细腻的阻尼平移，提供浏览器级沉稳跟手反馈
        let maxVisualShift: CGFloat = allowed ? 44 : 10
        let damping: CGFloat = allowed ? 0.30 : 0.08
        let rawShift = absDX * damping
        let dampedShift = maxVisualShift * (1 - exp(-rawShift / max(1, maxVisualShift)))
        let signedShift = isRightSlide ? dampedShift : -dampedShift

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        collection.layer?.transform = CATransform3DMakeTranslation(signedShift, 0, 0)
        collection.layer?.opacity = allowed ? Float(max(0.88, 1.0 - (absDX / swipeTriggerThreshold) * 0.08)) : 1.0
        CATransaction.commit()

        // 2. 浏览器同款边缘圆形回退/前进指示器（从小变大，透明度从浅变深）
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

        // 位移达标，或较大行程快速轻拂方可触发（对标 Chrome 浏览器防误触手感）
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

    /// 触发导航后：新目录内容从对应方向丝滑滑入归位，边缘指示器轻盈消散
    private func animateTransitionAfterTrigger(isBack: Bool) {
        let entryOffset: CGFloat = isBack ? -36 : 36

        if let layer = collection.layer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = CATransform3DIdentity
            layer.opacity = 1.0
            CATransaction.commit()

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

    /// 未达阈值松手：网格与指示器平滑回弹归位
    private func animateCancelReset() {
        if let layer = collection.layer {
            let currentX = (layer.value(forKeyPath: "transform.translation.x") as? CGFloat) ?? 0
            let currentOpacity = layer.opacity

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = CATransform3DIdentity
            layer.opacity = 1.0
            CATransaction.commit()

            if abs(currentX) > 0.5 {
                let spring = CABasicAnimation(keyPath: "transform.translation.x")
                spring.fromValue = currentX
                spring.toValue = 0
                spring.duration = 0.18
                spring.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1.0)
                layer.add(spring, forKey: "swipeCancelResetX")
            }
            if currentOpacity < 0.99 {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = currentOpacity
                fade.toValue = 1.0
                fade.duration = 0.15
                layer.add(fade, forKey: "swipeCancelOpacity")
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

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let win = window {
            NotificationCenter.default.addObserver(self,
                                                   selector: #selector(windowKeyChanged(_:)),
                                                   name: NSWindow.didBecomeKeyNotification,
                                                   object: win)
            NotificationCenter.default.addObserver(self,
                                                   selector: #selector(windowKeyChanged(_:)),
                                                   name: NSWindow.didResignKeyNotification,
                                                   object: win)
        }
    }

    @objc private func windowKeyChanged(_ note: Notification) {
        guard let win = window, let sender = note.object as? NSWindow, win === sender else { return }
        updateVisibleSelectionStates()
    }

    /// 点击当前未激活的窗口或窗格，首击立即响应
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        focus()
        onActivate?()
        collection.deselectAll(nil)
        onSelectionChange?(Set())
        super.mouseDown(with: event)
    }

    // MARK: - 数据与布局（原生紧凑流式布局，硬件加速 120 帧）

    static func itemSize(for iconSize: CGFloat) -> NSSize {
        ViewLayoutMetrics.Icon.itemSize(for: iconSize)
    }

    /// 应用由显示选项调节的图标尺寸，仅在设置改变时刷新
    func applyIconSize(_ size: CGFloat) {
        let clamped = max(32, min(128, size))
        iconSize = clamped
        FileIconItem.iconSize = clamped
        flowLayout.itemSize = Self.itemSize(for: clamped)
        flowLayout.invalidateLayout()
        collection.reloadData()
    }

    func update(sections: [FileSection]) {
        let previous = selectedURLs()
        self.sections = sections
        collapseState.prune(keeping: sections)
        flowLayout.invalidateLayout()
        collection.reloadData()
        restoreSelection(previous)
        updateVisibleSelectionStates()
    }

    private func toggleGroupCollapse(title: String) {
        guard !title.isEmpty else { return }
        let previous = selectedURLs()
        collapseState.toggle(title)
        flowLayout.invalidateLayout()
        collection.reloadData()
        restoreSelection(previous)
        updateVisibleSelectionStates()
        onSelectionChange?(selectedURLs())
    }

    var items: [FileItem] { sections.flatMap { $0.items } }

    var selectedItems: [FileItem] {
        collection.selectionIndexPaths.compactMap { item(at: $0) }
    }

    private func item(at indexPath: IndexPath) -> FileItem? {
        guard indexPath.section < sections.count else { return nil }
        let section = sections[indexPath.section]
        if collapseState.isCollapsed(section.title) { return nil }
        guard indexPath.item < section.items.count else { return nil }
        return section.items[indexPath.item]
    }

    private func selectedURLs() -> Set<URL> {
        Set(selectedItems.map { $0.url })
    }

    private func restoreSelection(_ urls: Set<URL>) {
        guard !urls.isEmpty else { return }
        let paths = Set(urls.map { $0.standardizedFileURL.path })
        var indexPaths = Set<IndexPath>()
        for (sectionIndex, section) in sections.enumerated() {
            if collapseState.isCollapsed(section.title) { continue }
            for (itemIndex, item) in section.items.enumerated() where paths.contains(item.url.standardizedFileURL.path) {
                indexPaths.insert(IndexPath(item: itemIndex, section: sectionIndex))
            }
        }
        collection.selectionIndexPaths = indexPaths
    }

    func select(urls: Set<URL>) {
        restoreSelection(urls)
        updateVisibleSelectionStates()
        if let first = collection.selectionIndexPaths.first {
            collection.scrollToItems(at: [first], scrollPosition: .nearestHorizontalEdge)
        }
    }

    // MARK: - 就地重命名（访达同款）

    func startRenameSelected() {
        guard let path = collection.selectionIndexPaths.first, collection.selectionIndexPaths.count == 1 else { return }
        startRename(at: path)
    }

    func startRename(at indexPath: IndexPath) {
        collection.scrollToItems(at: [indexPath], scrollPosition: .nearestHorizontalEdge)
        collection.layoutSubtreeIfNeeded()
        guard let item = collection.item(at: indexPath) as? FileIconItem else { return }
        focus()
        item.startInlineEditing()
    }

    func performRename(item: FileItem, newName: String) {
        FileOperations.performRename(item: item, newName: newName, window: window) { [weak self] oldURL, newURL in
            self?.onFileRenamed?(oldURL, newURL)
        }
    }

    func selectAll() {
        var paths = Set<IndexPath>()
        for (sectionIndex, section) in sections.enumerated() {
            if collapseState.isCollapsed(section.title) { continue }
            for itemIndex in section.items.indices {
                paths.insert(IndexPath(item: itemIndex, section: sectionIndex))
            }
        }
        collection.selectionIndexPaths = paths
        updateVisibleSelectionStates()
    }

    func focus() {
        window?.makeFirstResponder(collection)
        updateVisibleSelectionStates()
    }

    func deselectAll() {
        collection.deselectAll(nil)
    }

    func scrollToTop() { collection.scroll(.zero) }

    /// 键盘上下/左右移动选中项（供搜索面板在输入框焦点下也能快速切换选中项）。
    func moveSelection(by delta: Int) {
        guard !sections.isEmpty else { return }
        var flat: [IndexPath] = []
        for (sIdx, sec) in sections.enumerated() {
            for iIdx in sec.items.indices {
                flat.append(IndexPath(item: iIdx, section: sIdx))
            }
        }
        guard !flat.isEmpty else { return }
        let current = collection.selectionIndexPaths.first
        let nextIdx: Int
        if let current, let pos = flat.firstIndex(of: current) {
            nextIdx = min(max(0, pos + delta), flat.count - 1)
        } else {
            nextIdx = delta >= 0 ? 0 : flat.count - 1
        }
        let target = flat[nextIdx]
        collection.selectionIndexPaths = [target]
        collection.scrollToItems(at: [target], scrollPosition: .nearestHorizontalEdge)
        onSelectionChange?(selectedURLs())
        updateVisibleSelectionStates()
    }

    /// 统一刷新当前可见项的选中高亮颜色（随窗口 key / 窗格 focus 动态适配）。
    func updateVisibleSelectionStates() {
        let active = isPaneActive && (window?.isKeyWindow ?? false)
        for item in collection.visibleItems() {
            if let iconItem = item as? FileIconItem {
                iconItem.isPaneActive = active
            }
        }
    }
}

// MARK: - 数据源 / 代理

extension FileIconView: NSCollectionViewDataSource, NSCollectionViewDelegate, NSCollectionViewDelegateFlowLayout {

    func collectionView(_ collectionView: NSCollectionView,
                        layout collectionViewLayout: NSCollectionViewLayout,
                        referenceSizeForHeaderInSection section: Int) -> NSSize {
        guard section < sections.count else { return .zero }
        let s = sections[section]
        if s.title.isEmpty {
            return .zero
        }
        let w = max(collectionView.bounds.width, 100)
        return NSSize(width: w, height: GroupHeaderContentView.height)
    }

    func collectionView(_ collectionView: NSCollectionView,
                        layout collectionViewLayout: NSCollectionViewLayout,
                        insetForSectionAt section: Int) -> NSEdgeInsets {
        guard section < sections.count else { return ViewLayoutMetrics.Icon.sectionInset }
        let s = sections[section]
        if collapseState.isCollapsed(s.title) {
            return NSEdgeInsets(top: 0, left: 0, bottom: 2, right: 0)
        }
        return ViewLayoutMetrics.Icon.sectionInset
    }

    func numberOfSections(in collectionView: NSCollectionView) -> Int { sections.count }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        let s = sections[section]
        if collapseState.isCollapsed(s.title) {
            return 0
        }
        return s.items.count
    }

    func collectionView(_ collectionView: NSCollectionView,
                        itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let cell = collectionView.makeItem(withIdentifier: FileIconItem.identifier, for: indexPath)
        if let iconItem = cell as? FileIconItem, let model = item(at: indexPath) {
            let active = isPaneActive && (window?.isKeyWindow ?? false)
            iconItem.configure(with: model, isPaneActive: active)
            iconItem.onCommitRename = { [weak self] newName in
                guard let self, let current = self.item(at: indexPath) else { return }
                self.performRename(item: current, newName: newName)
            }
        }
        return cell
    }

    func collectionView(_ collectionView: NSCollectionView,
                        viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
                        at indexPath: IndexPath) -> NSView {
        let view = collectionView.makeSupplementaryView(
            ofKind: kind,
            withIdentifier: IconSectionHeader.identifier,
            for: indexPath
        )
        if let header = view as? IconSectionHeader {
            let section = sections[indexPath.section]
            let isCollapsed = collapseState.isCollapsed(section.title)
            header.configure(title: section.title, count: section.items.count, collapsed: isCollapsed, hidden: section.title.isEmpty)
            header.onToggle = { [weak self] in
                self?.onActivate?()
                self?.toggleGroupCollapse(title: section.title)
            }
        }
        return view
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        onActivate?()
        onSelectionChange?(selectedURLs())
        updateVisibleSelectionStates()
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        onSelectionChange?(selectedURLs())
        updateVisibleSelectionStates()
    }

    // MARK: 拖拽数据源与接收

    func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool {
        return !indexPaths.isEmpty
    }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> (any NSPasteboardWriting)? {
        guard let item = item(at: indexPath) else { return nil }
        return item.url as NSURL
    }

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
        collection.didStartNativeDrag = true
    }

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation) {
    }

    func collectionView(_ collectionView: NSCollectionView, validateDrop draggingInfo: any NSDraggingInfo, proposedIndexPath proposedDropIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>, dropOperation proposedDropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        guard FileOperations.canAcceptDrop(from: draggingInfo) else { return [] }
        let ip = proposedDropIndexPath.pointee as IndexPath
        let destURL: URL
        if let targetItem = item(at: ip), targetItem.isDirectory {
            destURL = targetItem.url
            proposedDropOperation.pointee = .on
        } else {
            guard let current = currentFolderURL else { return [] }
            destURL = current
            proposedDropOperation.pointee = .before
        }
        return FileOperations.dragOperation(for: draggingInfo, destination: destURL)
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: any NSDraggingInfo, indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        let destURL: URL
        if dropOperation == .on, let targetItem = item(at: indexPath), targetItem.isDirectory {
            destURL = targetItem.url
        } else {
            guard let current = currentFolderURL else { return false }
            destURL = current
        }
        let urls = FileOperations.readURLs(from: draggingInfo)
        if !urls.isEmpty {
            let isCopy = FileOperations.shouldCopy(for: draggingInfo, destination: destURL)
            onDropFiles?(urls, destURL, isCopy)
            return true
        }
        return FileOperations.receiveFilePromises(from: draggingInfo, into: destURL)
    }

    /// 供窗口级统一拖拽分发调用：根据窗口坐标定位落盘目标目录（子文件夹图标优先，否则当前目录），并更新对应高亮。
    func resolveDropDestination(atWindowPoint windowPoint: NSPoint, showHighlight: Bool) -> URL? {
        collection.resolveExternalDropDestination(atWindowPoint: windowPoint, showHighlight: showHighlight)
    }

    func clearExternalDropHighlight() {
        collection.clearExternalDropHighlight()
        dropHighlightView.isHidden = true
    }

    // MARK: 容器兜底接收拖拽（空文件夹或列表外空白区域）

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard FileOperations.canAcceptDrop(from: sender), let destURL = currentFolderURL else { return [] }
        let op = FileOperations.dragOperation(for: sender, destination: destURL)
        dropHighlightView.isHidden = op.isEmpty
        return op
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        draggingEntered(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        dropHighlightView.isHidden = true
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        dropHighlightView.isHidden = true
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        dropHighlightView.isHidden = true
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

// MARK: - 集合视图子类

final class KeyCollectionView: NSCollectionView {
    var keyHandler: ((NSEvent) -> Bool)?
    var menuProvider: ((FileItem?) -> NSMenu?)?
    var onActivate: (() -> Void)?
    var itemProvider: ((IndexPath) -> FileItem?)?
    var onOpenItem: ((FileItem) -> Void)?
    var onSelectionChanged: (() -> Void)?
    var onFirstResponderChanged: (() -> Void)?
    var onTriggerRename: ((IndexPath) -> Void)?
    var isPointInName: ((IndexPath, NSPoint) -> Bool)?
    var currentFolderURLProvider: (() -> URL?)?
    var onDropFiles: (([URL], URL, Bool) -> Void)?
    var onDropHighlightChange: ((Bool) -> Void)?
    var didStartNativeDrag = false

    private weak var highlightedFolderItem: NSCollectionViewItem?

    private var pendingRenameWorkItem: DispatchWorkItem?
    private var mouseDidDrag = false
    private var dragStartPoint: NSPoint?
    private var dragStartWindowPoint: NSPoint?
    private var dragInitialSelection: Set<IndexPath> = []
    private var isRubberBandDragging = false
    private lazy var marqueeLayer: CALayer = {
        let l = CALayer()
        l.cornerRadius = 2
        l.borderWidth = 1
        l.isHidden = true
        l.zPosition = 999
        return l
    }()

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result { onFirstResponderChanged?() }
        return result
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result { onFirstResponderChanged?() }
        return result
    }

    /// 保证网格在内容较少时也能铺满滚动区域，使用户点击底部空白处也能正确激活窗格并取消选中或拉框选；
    /// 同时当窗格缩小时自动回缩至真实内容高度，不残留多余滚动条。
    override func setFrameSize(_ newSize: NSSize) {
        var size = newSize
        if let clip = enclosingScrollView?.contentView {
            let visibleSize = clip.bounds.size
            size.width = visibleSize.width
            let contentH = collectionViewLayout?.collectionViewContentSize.height ?? 0
            size.height = max(visibleSize.height, contentH)
        }
        super.setFrameSize(size)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if let field = InlineRenameField.activeField, field.isDescendant(of: self),
           let superview = self.superview {
            let ptInField = field.convert(point, from: superview)
            if field.bounds.insetBy(dx: -4, dy: -2).contains(ptInField) {
                return (field.currentEditor() as? NSTextView) ?? field
            }
        }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        pendingRenameWorkItem?.cancel()
        pendingRenameWorkItem = nil
        mouseDidDrag = false
        didStartNativeDrag = false
        dragStartWindowPoint = event.locationInWindow

        let wasEditingBeforeClick: Bool
        if let field = InlineRenameField.activeField, field.isDescendant(of: self) {
            if field.containsWindowPoint(event.locationInWindow) {
                (field.currentEditor() as? NSTextView)?.mouseDown(with: event)
                return
            }
            field.commitAndClose()
            wasEditingBeforeClick = true
        } else {
            wasEditingBeforeClick = InlineRenameTracker.didEndDuring(event: event)
        }

        window?.makeFirstResponder(self)
        NSCursor.arrow.set()
        let didEndEditingOnThisClick = wasEditingBeforeClick || InlineRenameTracker.didEndDuring(event: event)
        onActivate?()

        let point = convert(event.locationInWindow, from: nil)
        let clickedPath = indexPathForItem(at: point)
        dragStartPoint = point
        dragInitialSelection = selectionIndexPaths
        isRubberBandDragging = (clickedPath == nil)

        // 双击：立即打开对应项目（0 延迟原生手感）
        if event.clickCount >= 2 {
            if let path = clickedPath, let item = itemProvider?(path) {
                if !selectionIndexPaths.contains(path) {
                    selectionIndexPaths = [path]
                    onSelectionChanged?()
                }
                onOpenItem?(item)
                return
            }
        }

        // 判断该项在点击前是否已被选中（已选中 → 交由原生拖拽文件 / 触发重命名；未选中或空白处 → 按住拖拽框选）
        let wasAlreadySelected = (clickedPath != nil && selectionIndexPaths.contains(clickedPath!))
        let wasAlreadySingleSelected = (clickedPath != nil && selectionIndexPaths.count == 1 && wasAlreadySelected)
        let hitName: Bool
        if let path = clickedPath {
            hitName = isPointInName?(path, point) ?? false
        } else {
            hitName = false
        }

        let isShift = event.modifierFlags.contains(.shift)
        let isCmd = event.modifierFlags.contains(.command)

        // 空白处或未选中项目（非 Shift 连选）：按下直接进入框选追踪（未拖动仅松手则视为普通单击选中）
        if clickedPath == nil || (!wasAlreadySelected && !isShift) {
            trackMarqueeSelection(startEvent: event, clickedPath: clickedPath, isCmd: isCmd, isShift: isShift)
            return
        }

        let renameCandidate: IndexPath? = (!didEndEditingOnThisClick && wasAlreadySingleSelected && hitName && !isCmd && !isShift) ? clickedPath : nil

        // 已选中项目：全权交由 NSCollectionView 原生 mouseDown 处理拖拽文件与重命名
        super.mouseDown(with: event)
        onSelectionChanged?()

        // 若未发生拖拽，且是对已单选项文件名的单次单击：延迟双击间隔触发就地重命名
        if !didStartNativeDrag, !mouseDidDrag, let p = renameCandidate,
           selectionIndexPaths.count == 1, selectionIndexPaths.contains(p), event.clickCount == 1 {
            let delay = NSEvent.doubleClickInterval
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.mouseDidDrag, !self.didStartNativeDrag,
                      self.selectionIndexPaths.count == 1, self.selectionIndexPaths.contains(p) else { return }
                self.onTriggerRename?(p)
            }
            pendingRenameWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    /// 图标视图框选追踪（支持空白处或未选中项目按下拖拽拉框，跨全部分组，带原生半透明蓝框与边缘自动滚动）。
    private func trackMarqueeSelection(startEvent: NSEvent, clickedPath: IndexPath?, isCmd: Bool, isShift: Bool) {
        let initialSelection = selectionIndexPaths
        let startPoint = convert(startEvent.locationInWindow, from: nil)

        // 先即时反馈点击态（点击未选中项立即选中，点击空白处清空）
        if let path = clickedPath {
            if isCmd {
                var next = initialSelection
                if next.contains(path) { next.remove(path) } else { next.insert(path) }
                selectionIndexPaths = next
            } else {
                selectionIndexPaths = [path]
            }
            onSelectionChanged?()
        } else if !isCmd && !isShift && !initialSelection.isEmpty {
            deselectAll(nil)
            onSelectionChanged?()
        }

        guard let window else { return }

        wantsLayer = true
        if marqueeLayer.superlayer == nil {
            layer?.addSublayer(marqueeLayer)
        }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            marqueeLayer.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor
            marqueeLayer.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.65).cgColor
        }

        var didDrag = false
        window.trackEvents(matching: [.leftMouseDragged, .leftMouseUp],
                           timeout: NSEvent.foreverDuration,
                           mode: .eventTracking) { [weak self] event, stop in
            guard let self, let event else {
                stop.pointee = true
                return
            }
            if event.type == .leftMouseUp {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.marqueeLayer.isHidden = true
                CATransaction.commit()
                stop.pointee = true
                return
            }

            self.autoscroll(with: event)
            let current = self.convert(event.locationInWindow, from: nil)
            if !didDrag && hypot(current.x - startPoint.x, current.y - startPoint.y) < 3.0 {
                return
            }
            didDrag = true
            self.mouseDidDrag = true

            let rect = NSRect(
                x: min(startPoint.x, current.x),
                y: min(startPoint.y, current.y),
                width: max(1, abs(current.x - startPoint.x)),
                height: max(1, abs(current.y - startPoint.y))
            )

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.marqueeLayer.frame = rect
            self.marqueeLayer.isHidden = false
            CATransaction.commit()

            var touched = Set<IndexPath>()
            for section in 0..<self.numberOfSections {
                let count = self.numberOfItems(inSection: section)
                for item in 0..<count {
                    let ip = IndexPath(item: item, section: section)
                    if let attrs = self.layoutAttributesForItem(at: ip), attrs.frame.intersects(rect) {
                        touched.insert(ip)
                    }
                }
            }
            if let path = clickedPath {
                touched.insert(path)
            }

            let newSelection: Set<IndexPath>
            if isCmd {
                newSelection = initialSelection.symmetricDifference(touched)
            } else if isShift {
                newSelection = initialSelection.union(touched)
            } else {
                newSelection = touched
            }

            if self.selectionIndexPaths != newSelection {
                self.selectionIndexPaths = newSelection
                self.onSelectionChanged?()
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let curWindow = event.locationInWindow
        let startWindow = dragStartWindowPoint ?? curWindow
        let dist = hypot(curWindow.x - startWindow.x, curWindow.y - startWindow.y)
        if dist >= 3.0 {
            mouseDidDrag = true
            pendingRenameWorkItem?.cancel()
            pendingRenameWorkItem = nil
        }

        super.mouseDragged(with: event)

        // 框选模式：实时计算相交项并立即更新选中高亮，与访达一致
        if isRubberBandDragging, let start = dragStartPoint {
            let current = convert(event.locationInWindow, from: nil)
            let rect = NSRect(x: min(start.x, current.x),
                              y: min(start.y, current.y),
                              width: max(1, abs(current.x - start.x)),
                              height: max(1, abs(current.y - start.y)))

            let totalItems = numberOfItems(inSection: 0)
            var touched = Set<IndexPath>()
            for i in 0..<totalItems {
                let ip = IndexPath(item: i, section: 0)
                if let layoutAttrs = layoutAttributesForItem(at: ip) {
                    if layoutAttrs.frame.intersects(rect) {
                        touched.insert(ip)
                    }
                }
            }

            let newSelection: Set<IndexPath>
            if event.modifierFlags.contains(.command) {
                newSelection = dragInitialSelection.symmetricDifference(touched)
            } else if event.modifierFlags.contains(.shift) {
                newSelection = dragInitialSelection.union(touched)
            } else {
                newSelection = touched
            }

            if selectionIndexPaths != newSelection {
                selectionIndexPaths = newSelection
                onSelectionChanged?()
            }
        }
    }

    override func mouseUp(with event: NSEvent) {
        isRubberBandDragging = false
        dragStartPoint = nil
        dragStartWindowPoint = nil
        mouseDidDrag = false
        super.mouseUp(with: event)
        onSelectionChanged?()
    }

    private func resolveDropTarget(for sender: any NSDraggingInfo) -> ([URL], URL, IndexPath?)? {
        guard FileOperations.canAcceptDrop(from: sender) else { return nil }
        let urls = FileOperations.readURLs(from: sender)
        let localPoint = convert(sender.draggingLocation, from: nil)
        if let ip = indexPathForItem(at: localPoint),
           let targetItem = itemProvider?(ip),
           targetItem.isDirectory {
            return (urls, targetItem.url, ip)
        }
        guard let current = currentFolderURLProvider?() else { return nil }
        return (urls, current, nil)
    }

    private func clearDropHighlight() {
        onDropHighlightChange?(false)
        if let prev = highlightedFolderItem {
            DropHighlightStyle.clearItemHighlight(from: prev.view)
            highlightedFolderItem = nil
        }
    }

    private func updateDropHighlight(folderIndexPath: IndexPath?) {
        if let ip = folderIndexPath, let folderItem = item(at: ip) {
            onDropHighlightChange?(false)
            if highlightedFolderItem !== folderItem {
                if let prev = highlightedFolderItem {
                    DropHighlightStyle.clearItemHighlight(from: prev.view)
                }
                DropHighlightStyle.applyItemHighlight(to: folderItem.view)
                highlightedFolderItem = folderItem
            }
        } else {
            if let prev = highlightedFolderItem {
                DropHighlightStyle.clearItemHighlight(from: prev.view)
                highlightedFolderItem = nil
            }
            onDropHighlightChange?(true)
        }
    }

    func resolveExternalDropDestination(atWindowPoint windowPoint: NSPoint, showHighlight: Bool) -> URL? {
        let localPoint = convert(windowPoint, from: nil)
        if let ip = indexPathForItem(at: localPoint),
           let targetItem = itemProvider?(ip),
           targetItem.isDirectory {
            if showHighlight {
                updateDropHighlight(folderIndexPath: ip)
            }
            return targetItem.url
        }
        guard let current = currentFolderURLProvider?() else {
            clearDropHighlight()
            return nil
        }
        if showHighlight {
            updateDropHighlight(folderIndexPath: nil)
        }
        return current
    }

    func clearExternalDropHighlight() {
        clearDropHighlight()
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let (_, destURL, folderIP) = resolveDropTarget(for: sender) else {
            clearDropHighlight()
            return []
        }
        let op = FileOperations.dragOperation(for: sender, destination: destURL)
        if op.isEmpty {
            clearDropHighlight()
        } else {
            updateDropHighlight(folderIndexPath: folderIP)
        }
        return op
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let (_, destURL, folderIP) = resolveDropTarget(for: sender) else {
            clearDropHighlight()
            return []
        }
        let op = FileOperations.dragOperation(for: sender, destination: destURL)
        if op.isEmpty {
            clearDropHighlight()
        } else {
            updateDropHighlight(folderIndexPath: folderIP)
        }
        return op
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        clearDropHighlight()
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        clearDropHighlight()
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        return resolveDropTarget(for: sender) != nil
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        clearDropHighlight()
        guard let (urls, destURL, _) = resolveDropTarget(for: sender) else { return false }
        if !urls.isEmpty {
            let isCopy = FileOperations.shouldCopy(for: sender, destination: destURL)
            onDropFiles?(urls, destURL, isCopy)
            return true
        }
        return FileOperations.receiveFilePromises(from: sender, into: destURL)
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        clearDropHighlight()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        pendingRenameWorkItem?.cancel()
        pendingRenameWorkItem = nil

        window?.makeFirstResponder(self)
        onActivate?()

        let point = convert(event.locationInWindow, from: nil)
        let clickedItem: FileItem?
        if let indexPath = indexPathForItem(at: point) {
            // 右键未选中的项目时单选该项目；若已在多选集合中则保持多选
            if !selectionIndexPaths.contains(indexPath) {
                selectionIndexPaths = [indexPath]
                onSelectionChanged?()
            }
            clickedItem = itemProvider?(indexPath)
        } else {
            // 右键空白处：与访达一致清空选中，展示文件夹级菜单
            if !selectionIndexPaths.isEmpty {
                deselectAll(nil)
                onSelectionChanged?()
            }
            clickedItem = nil
        }
        return menuProvider?(clickedItem) ?? super.menu(for: event)
    }

    override func keyDown(with event: NSEvent) {
        if keyHandler?(event) == true { return }
        if event.keyCode == 36, let path = selectionIndexPaths.first, selectionIndexPaths.count == 1 {
            pendingRenameWorkItem?.cancel()
            pendingRenameWorkItem = nil
            onTriggerRename?(path)
            return
        }
        super.keyDown(with: event)
    }
}

// MARK: - 单元格（访达风格）

final class FileIconItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("FileIconItem")
    /// 由 FileIconView 统一注入，保证所有单元格的图标尺寸一致。
    static var iconSize: CGFloat = Theme.gridIconSize

    /// 窗格激活状态：激活显示系统主强调色（蓝），未激活或窗口失焦显示柔和中性灰
    var isPaneActive: Bool = false {
        didSet { updateSelectionVisuals() }
    }

    private let iconContainer = NSView()
    private let iconView = NSImageView()
    private let iconHighlight = NSView()

    /// 访达风格文本胶囊：仅在文件名周围紧凑包裹圆角高亮背景，而非染整个单元格
    private let textBubble = NSView()
    private let label = NSTextField(wrappingLabelWithString: "")
    private var model: FileItem?

    private var renameField: InlineRenameField?
    var isInlineEditing: Bool { renameField != nil }
    var onCommitRename: ((String) -> Void)?
    var onCancelRename: (() -> Void)?

    private var iconWidthConstraint: NSLayoutConstraint!
    private var iconHeightConstraint: NSLayoutConstraint!

    override func loadView() {
        view = NSView(frame: NSRect(origin: .zero, size: FileIconView.itemSize(for: Self.iconSize)))
        view.wantsLayer = true

        // 1. 选中时图标背景光晕（与访达一致：尺寸适度超出图标，左右留出呼吸边距）
        iconHighlight.translatesAutoresizingMaskIntoConstraints = false
        iconHighlight.wantsLayer = true
        iconHighlight.layer?.cornerRadius = 10
        iconHighlight.isHidden = true
        view.addSubview(iconHighlight)

        // 2. 图标容器
        iconContainer.translatesAutoresizingMaskIntoConstraints = false
        iconContainer.wantsLayer = true
        view.addSubview(iconContainer)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.unregisterDraggedTypes()
        iconContainer.addSubview(iconView)

        // 3. 文本高亮胶囊（在 label 下层，跟随 label 尺寸紧贴包裹）
        textBubble.translatesAutoresizingMaskIntoConstraints = false
        textBubble.wantsLayer = true
        textBubble.layer?.cornerRadius = 4.5
        textBubble.layer?.masksToBounds = true
        textBubble.isHidden = true
        view.addSubview(textBubble)

        // 4. 文件名文本
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: ViewLayoutMetrics.Icon.fontSize)
        label.alignment = .center
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byTruncatingMiddle
        label.isBordered = false
        label.drawsBackground = false
        label.isEditable = false
        label.isSelectable = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.addSubview(label)

        iconWidthConstraint = iconContainer.widthAnchor.constraint(equalToConstant: Self.iconSize)
        iconHeightConstraint = iconContainer.heightAnchor.constraint(equalToConstant: Self.iconSize)

        NSLayoutConstraint.activate([
            // 图标居中与尺寸
            iconContainer.topAnchor.constraint(equalTo: view.topAnchor, constant: 5),
            iconContainer.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            iconWidthConstraint,
            iconHeightConstraint,

            iconView.topAnchor.constraint(equalTo: iconContainer.topAnchor),
            iconView.bottomAnchor.constraint(equalTo: iconContainer.bottomAnchor),
            iconView.leadingAnchor.constraint(equalTo: iconContainer.leadingAnchor),
            iconView.trailingAnchor.constraint(equalTo: iconContainer.trailingAnchor),

            // 图标背后的选中圆角背景
            iconHighlight.topAnchor.constraint(equalTo: iconContainer.topAnchor, constant: -4),
            iconHighlight.bottomAnchor.constraint(equalTo: iconContainer.bottomAnchor, constant: 4),
            iconHighlight.leadingAnchor.constraint(equalTo: iconContainer.leadingAnchor, constant: -8),
            iconHighlight.trailingAnchor.constraint(equalTo: iconContainer.trailingAnchor, constant: 8),

            // 文本水平居中，两端留出安全内边距
            label.topAnchor.constraint(equalTo: iconContainer.bottomAnchor, constant: 5),
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -4),
            label.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -2),

            // 文本胶囊紧密环绕文本，形成访达同款标签效果
            textBubble.topAnchor.constraint(equalTo: label.topAnchor, constant: -2),
            textBubble.bottomAnchor.constraint(equalTo: label.bottomAnchor, constant: 2),
            textBubble.leadingAnchor.constraint(equalTo: label.leadingAnchor, constant: -6),
            textBubble.trailingAnchor.constraint(equalTo: label.trailingAnchor, constant: 6)
        ])
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        if let field = renameField {
            renameField = nil
            field.cancelSilently()
            label.isHidden = false
        }
        model = nil
        iconView.image = nil
        label.stringValue = ""
        isSelected = false
        updateSelectionVisuals()
    }

    // MARK: - 就地重命名（访达同款）

    func isPointInName(_ pointInCollection: NSPoint, in collection: NSCollectionView) -> Bool {
        guard !isInlineEditing else { return false }
        let local = view.convert(pointInCollection, from: collection)
        // 图标模式：仅点在下方文件名文字区域或胶囊上才视为点击文件名（就地重命名），点击图标或四周空白均不触发
        let hitRect = textBubble.isHidden ? label.frame.insetBy(dx: -4, dy: -2) : textBubble.frame.insetBy(dx: -2, dy: -2)
        return hitRect.contains(local)
    }

    private func layoutRenameField() {
        guard let field = renameField else { return }
        let font = field.font ?? .systemFont(ofSize: ViewLayoutMetrics.Icon.fontSize)
        let currentStr = (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
        let textW = (currentStr as NSString).size(withAttributes: [.font: font]).width
        let maxW = max(56, view.bounds.width - 6)
        let fieldW = min(maxW, max(56, ceil(textW) + 18))
        let fieldH: CGFloat = 20
        let fieldX = round((view.bounds.width - fieldW) / 2)
        let fieldY = round(label.frame.maxY - fieldH + 2)
        let targetFrame = NSRect(x: fieldX, y: max(2, fieldY), width: fieldW, height: fieldH)
        if field.frame != targetFrame {
            field.frame = targetFrame
        }
    }

    func startInlineEditing() {
        guard renameField == nil else { return }
        let original = model?.name ?? label.stringValue
        let isDir = model?.isNavigable ?? false
        let font = label.font ?? .systemFont(ofSize: ViewLayoutMetrics.Icon.fontSize)

        let field = InlineRenameField(text: original, isDirectory: isDir, font: font, alignment: .center)
        self.renameField = field
        textBubble.isHidden = true
        label.isHidden = true
        view.addSubview(field)
        layoutRenameField()

        field.onTextChange = { [weak self] _ in
            self?.layoutRenameField()
        }
        field.onEndEditing = { [weak self] rawText, commit in
            guard let self else { return }
            self.renameField = nil
            self.label.isHidden = false
            self.updateSelectionVisuals()

            if let collectionView = self.view.superview as? NSCollectionView {
                self.view.window?.makeFirstResponder(collectionView)
            }
            NSCursor.arrow.set()

            let orig = self.model?.name ?? ""
            if commit {
                let newName = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                if newName.isEmpty || newName == orig {
                    self.label.stringValue = orig
                } else {
                    self.label.stringValue = newName
                    self.onCommitRename?(newName)
                }
            } else {
                self.label.stringValue = orig
                self.onCancelRename?()
            }
        }

        if let win = view.window {
            field.beginEditing(in: win)
        }
    }

    func endInlineEditing(commit: Bool) {
        guard let field = renameField else { return }
        if commit {
            field.commitAndClose()
        } else {
            field.cancelAndClose()
        }
    }

    func configure(with item: FileItem, isPaneActive: Bool) {
        self.model = item
        self.isPaneActive = isPaneActive

        if iconWidthConstraint.constant != Self.iconSize {
            iconWidthConstraint.constant = Self.iconSize
            iconHeightConstraint.constant = Self.iconSize
        }

        IconCache.shared.applyIconOrThumbnail(for: item, maxDimension: Self.iconSize, to: iconView) { [weak self] in
            self?.model?.url
        }
        label.stringValue = item.name
        updateSelectionVisuals()
    }

    override var isSelected: Bool {
        didSet { updateSelectionVisuals() }
    }

    private func updateSelectionVisuals() {
        if isInlineEditing {
            textBubble.isHidden = true
            return
        }

        let windowActive = view.window?.isKeyWindow ?? false
        let effectiveActive = isPaneActive && windowActive

        if isSelected {
            iconHighlight.isHidden = false
            iconHighlight.layer?.backgroundColor = effectiveActive
                ? NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
                : NSColor.labelColor.withAlphaComponent(0.08).cgColor

            textBubble.isHidden = false
            textBubble.layer?.backgroundColor = effectiveActive
                ? NSColor.controlAccentColor.cgColor
                : NSColor(white: 0.5, alpha: 0.28).cgColor

            label.textColor = effectiveActive
                ? .white
                : .labelColor
        } else {
            iconHighlight.isHidden = true
            textBubble.isHidden = true
            textBubble.layer?.backgroundColor = NSColor.clear.cgColor
            label.textColor = (model?.isHidden ?? false) ? .secondaryLabelColor : .labelColor
        }
    }
}

// MARK: - 分组头视图（薄封装，复用共享组件 GroupHeaderContentView）

final class IconSectionHeader: NSView {
    static let identifier = NSUserInterfaceItemIdentifier("IconSectionHeader")

    private let headerView = GroupHeaderContentView(horizontalInset: 14)

    var onToggle: (() -> Void)? {
        get { headerView.onToggle }
        set { headerView.onToggle = newValue }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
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

    func configure(title: String, count: Int, collapsed: Bool, hidden: Bool) {
        isHidden = hidden
        headerView.configure(title: title, count: count, collapsed: collapsed)
    }
}
