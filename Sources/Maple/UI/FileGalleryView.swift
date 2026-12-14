import AppKit
import Quartz
import QuickLookThumbnailing

/// 画廊视图（1:1 对标 macOS 访达 Gallery View：`TGalleryPreviewViewController` + `TGalleryCollectionViewController`）：
/// - 上方主舞台：内嵌原生 `QLPreviewView` 大尺寸高清预览（图片、PDF、视频可播放、文本/代码等），多选时展示汇总计数卡，双击直接打开；
/// - 下方横向缩略图条：单行水平 `NSCollectionView` + `QLThumbnailGenerator` 异步真实缩略图 + 选中圆角强调框，支持键盘 ← / → 切换、⌘/⇧ 多选、原生跨窗格/跨窗口拖拽与统一拖入高亮。
final class FileGalleryView: NSView {

    var onOpen: ((FileItem) -> Void)?
    var onSelectionChange: ((Set<URL>) -> Void)?
    var onActivate: (() -> Void)?
    var keyHandler: ((NSEvent) -> Bool)?
    var menuProvider: ((FileItem?) -> NSMenu?)?
    var onFileRenamed: ((URL, URL) -> Void)?
    var currentFolderURL: URL?
    var onDropFiles: (([URL], URL, Bool) -> Void)?

    var isPaneActive: Bool = false {
        didSet {
            guard oldValue != isPaneActive else { return }
            updateVisibleSelectionStates()
        }
    }

    var thumbnailSize: CGFloat = AppSettings.galleryIconSize

    var selectedItems: [FileItem] {
        collection.selectionIndexPaths
            .sorted { ($0.section, $0.item) < ($1.section, $1.item) }
            .compactMap { item(at: $0) }
    }

    var isInlineEditing: Bool { renameField != nil }

    private var sections: [FileSection] = []
    private var flatItems: [FileItem] = []

    // MARK: - 上方主预览舞台

    private let stageContainer = NSView()
    private let previewHost = NSView()
    private var qlPreviewView: QLPreviewView?
    private let multiSelectContainer = NSStackView()
    private let multiSelectIcon = NSImageView()
    private let multiSelectLabel = NSTextField(labelWithString: "")
    private let captionLabel = NSTextField(labelWithString: "")
    private var renameField: InlineRenameField?
    private var previewedURL: URL?
    private var hasActivatedQLPreview = false

    // MARK: - 下方横向缩略图条

    private let separatorLine = Theme.hairlineView()
    private let stripScroll = GalleryStripScrollView()
    private let flowLayout = NSCollectionViewFlowLayout()
    private let collection = GalleryCollectionView()
    private let dropHighlightView = DropTargetOverlay()
    private var stripHeightConstraint: NSLayoutConstraint!

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        closePreviewView()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            closePreviewView()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let win = window {
            NotificationCenter.default.addObserver(self, selector: #selector(windowKeyChanged(_:)), name: NSWindow.didBecomeKeyNotification, object: win)
            NotificationCenter.default.addObserver(self, selector: #selector(windowKeyChanged(_:)), name: NSWindow.didResignKeyNotification, object: win)
        }
        if window != nil && !isHidden {
            refreshStagePreview()
        }
    }

    @objc private func windowKeyChanged(_ note: Notification) {
        guard let win = window, let sender = note.object as? NSWindow, win === sender else { return }
        updateVisibleSelectionStates()
    }

    override var isHidden: Bool {
        didSet {
            if isHidden {
                qlPreviewView?.previewItem = nil
                previewedURL = nil
                hasActivatedQLPreview = false
            } else if window != nil {
                refreshStagePreview()
            }
        }
    }

    func closePreviewView() {
        if let ql = qlPreviewView {
            ql.previewItem = nil
            if hasActivatedQLPreview && ql.window != nil && !ql.isHiddenOrHasHiddenAncestor {
                ql.close()
            }
            ql.removeFromSuperview()
            qlPreviewView = nil
        }
        previewedURL = nil
        hasActivatedQLPreview = false
    }

    private func setup() {
        wantsLayer = true
        layer?.masksToBounds = true

        // 1. 主预览舞台
        stageContainer.translatesAutoresizingMaskIntoConstraints = false
        stageContainer.wantsLayer = true
        addSubview(stageContainer)

        previewHost.translatesAutoresizingMaskIntoConstraints = false
        previewHost.wantsLayer = true
        stageContainer.addSubview(previewHost)

        multiSelectContainer.translatesAutoresizingMaskIntoConstraints = false
        multiSelectContainer.orientation = .vertical
        multiSelectContainer.alignment = .centerX
        multiSelectContainer.spacing = 8
        multiSelectContainer.isHidden = true
        multiSelectIcon.imageScaling = .scaleProportionallyUpOrDown
        multiSelectIcon.unregisterDraggedTypes()
        multiSelectIcon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            multiSelectIcon.widthAnchor.constraint(equalToConstant: 72),
            multiSelectIcon.heightAnchor.constraint(equalToConstant: 72)
        ])
        multiSelectLabel.font = .systemFont(ofSize: ViewLayoutMetrics.Gallery.multiSelectFontSize, weight: .medium)
        multiSelectLabel.textColor = .secondaryLabelColor
        multiSelectContainer.addArrangedSubview(multiSelectIcon)
        multiSelectContainer.addArrangedSubview(multiSelectLabel)
        stageContainer.addSubview(multiSelectContainer)

        captionLabel.translatesAutoresizingMaskIntoConstraints = false
        captionLabel.font = .systemFont(ofSize: ViewLayoutMetrics.Gallery.captionFontSize, weight: .medium)
        captionLabel.textColor = .secondaryLabelColor
        captionLabel.alignment = .center
        captionLabel.lineBreakMode = .byTruncatingMiddle
        captionLabel.isSelectable = false
        stageContainer.addSubview(captionLabel)

        let doubleClick = NSClickGestureRecognizer(target: self, action: #selector(handleStageDoubleClick))
        doubleClick.numberOfClicksRequired = 2
        stageContainer.addGestureRecognizer(doubleClick)

        // 2. 分隔线
        separatorLine.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separatorLine)

        // 3. 底部横向缩略图条
        flowLayout.scrollDirection = .horizontal
        flowLayout.minimumInteritemSpacing = ViewLayoutMetrics.Gallery.itemSpacing
        flowLayout.minimumLineSpacing = ViewLayoutMetrics.Gallery.itemSpacing
        flowLayout.sectionInset = ViewLayoutMetrics.Gallery.sectionInset
        flowLayout.itemSize = Self.cellSize(for: thumbnailSize)

        collection.wantsLayer = true
        collection.collectionViewLayout = flowLayout
        collection.isSelectable = true
        collection.allowsMultipleSelection = true
        collection.allowsEmptySelection = false
        collection.backgroundColors = [.controlBackgroundColor]
        collection.dataSource = self
        collection.delegate = self
        collection.register(GalleryThumbnailItem.self, forItemWithIdentifier: GalleryThumbnailItem.identifier)
        collection.register(GallerySectionHeader.self,
                            forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
                            withIdentifier: GallerySectionHeader.identifier)
        collection.setDraggingSourceOperationMask(.every, forLocal: true)
        collection.setDraggingSourceOperationMask(.every, forLocal: false)

        collection.onActivate = { [weak self] in self?.onActivate?() }
        collection.itemProvider = { [weak self] ip in
            self?.item(at: ip)
        }
        collection.onOpenItem = { [weak self] item in self?.onOpen?(item) }
        collection.keyHandler = { [weak self] event in self?.handleGalleryKey(event) ?? false }
        collection.menuProvider = { [weak self] item in self?.menuProvider?(item) }
        collection.onSelectionChanged = { [weak self] in self?.handleSelectionChanged() }
        collection.onFirstResponderChanged = { [weak self] in self?.updateVisibleSelectionStates() }
        collection.currentFolderURLProvider = { [weak self] in self?.currentFolderURL }
        collection.onDropFiles = { [weak self] urls, dest, isCopy in self?.onDropFiles?(urls, dest, isCopy) }
        collection.onDropHighlightChange = { [weak self] active in self?.dropHighlightView.isHidden = !active }

        stripScroll.translatesAutoresizingMaskIntoConstraints = false
        stripScroll.documentView = collection
        stripScroll.hasHorizontalScroller = true
        stripScroll.hasVerticalScroller = false
        stripScroll.borderType = .noBorder
        stripScroll.drawsBackground = true
        stripScroll.backgroundColor = .controlBackgroundColor
        addSubview(stripScroll)

        dropHighlightView.translatesAutoresizingMaskIntoConstraints = false
        dropHighlightView.isHidden = true
        addSubview(dropHighlightView)

        stripHeightConstraint = stripScroll.heightAnchor.constraint(equalToConstant: Self.stripHeight(for: thumbnailSize))

        NSLayoutConstraint.activate([
            stageContainer.topAnchor.constraint(equalTo: topAnchor),
            stageContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            stageContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            stageContainer.bottomAnchor.constraint(equalTo: separatorLine.topAnchor),

            previewHost.topAnchor.constraint(equalTo: stageContainer.topAnchor, constant: 16),
            previewHost.leadingAnchor.constraint(equalTo: stageContainer.leadingAnchor, constant: 20),
            previewHost.trailingAnchor.constraint(equalTo: stageContainer.trailingAnchor, constant: -20),
            previewHost.bottomAnchor.constraint(equalTo: captionLabel.topAnchor, constant: -10),

            multiSelectContainer.centerXAnchor.constraint(equalTo: previewHost.centerXAnchor),
            multiSelectContainer.centerYAnchor.constraint(equalTo: previewHost.centerYAnchor),

            captionLabel.leadingAnchor.constraint(equalTo: stageContainer.leadingAnchor, constant: 24),
            captionLabel.trailingAnchor.constraint(equalTo: stageContainer.trailingAnchor, constant: -24),
            captionLabel.bottomAnchor.constraint(equalTo: stageContainer.bottomAnchor, constant: -10),
            captionLabel.heightAnchor.constraint(equalToConstant: 20),

            separatorLine.leadingAnchor.constraint(equalTo: leadingAnchor),
            separatorLine.trailingAnchor.constraint(equalTo: trailingAnchor),
            separatorLine.heightAnchor.constraint(equalToConstant: 1),
            separatorLine.bottomAnchor.constraint(equalTo: stripScroll.topAnchor),

            stripScroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            stripScroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            stripScroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            stripHeightConstraint,

            dropHighlightView.topAnchor.constraint(equalTo: topAnchor),
            dropHighlightView.bottomAnchor.constraint(equalTo: bottomAnchor),
            dropHighlightView.leadingAnchor.constraint(equalTo: leadingAnchor),
            dropHighlightView.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        bounds.fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        collection.backgroundColors = [.controlBackgroundColor]
        stripScroll.backgroundColor = .controlBackgroundColor
        needsDisplay = true
        updateVisibleSelectionStates()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        focus()
        onActivate?()
        super.mouseDown(with: event)
    }

    @objc private func handleStageDoubleClick() {
        guard selectedItems.count == 1, let item = selectedItems.first else { return }
        onOpen?(item)
    }

    // MARK: - 尺寸与数据更新

    private static func cellSize(for thumbSize: CGFloat) -> NSSize {
        NSSize(width: thumbSize + 14, height: thumbSize + 14)
    }

    private static func stripHeight(for thumbSize: CGFloat) -> CGFloat {
        thumbSize + 36
    }

    func applyThumbnailSize(_ size: CGFloat) {
        let clamped = max(44, min(96, size))
        thumbnailSize = clamped
        flowLayout.itemSize = Self.cellSize(for: clamped)
        stripHeightConstraint.constant = Self.stripHeight(for: clamped)
        flowLayout.invalidateLayout()
        collection.reloadData()
        updateVisibleSelectionStates()
    }

    private func item(at indexPath: IndexPath) -> FileItem? {
        guard indexPath.section >= 0, indexPath.section < sections.count else { return nil }
        let items = sections[indexPath.section].items
        guard indexPath.item >= 0, indexPath.item < items.count else { return nil }
        return items[indexPath.item]
    }

    private func flatIndex(for indexPath: IndexPath) -> Int? {
        guard indexPath.section >= 0, indexPath.section < sections.count else { return nil }
        var offset = 0
        for s in 0..<indexPath.section {
            offset += sections[s].items.count
        }
        guard indexPath.item >= 0, indexPath.item < sections[indexPath.section].items.count else { return nil }
        return offset + indexPath.item
    }

    private func indexPath(forFlatIndex index: Int) -> IndexPath? {
        guard index >= 0 else { return nil }
        var remaining = index
        for (s, section) in sections.enumerated() {
            if remaining < section.items.count {
                return IndexPath(item: remaining, section: s)
            }
            remaining -= section.items.count
        }
        return nil
    }

    func update(sections: [FileSection]) {
        let prevURLs = Set(selectedItems.map { $0.url })
        self.sections = sections
        flatItems = sections.flatMap { $0.items }
        flowLayout.invalidateLayout()
        collection.reloadData()

        if flatItems.isEmpty {
            collection.selectionIndexPaths = []
            refreshStagePreview()
            return
        }

        // 尽量恢复之前选中项；若无则默认选中第一项（与访达画廊一致）
        var restored = Set<IndexPath>()
        for (sIdx, section) in sections.enumerated() {
            for (iIdx, item) in section.items.enumerated() where prevURLs.contains(item.url) {
                restored.insert(IndexPath(item: iIdx, section: sIdx))
            }
        }
        if restored.isEmpty, let firstIP = indexPath(forFlatIndex: 0) {
            restored.insert(firstIP)
        }
        collection.selectionIndexPaths = restored
        if let first = restored.min(by: { ($0.section, $0.item) < ($1.section, $1.item) }) {
            collection.scrollToItems(at: [first], scrollPosition: .centeredHorizontally)
        }
        updateVisibleSelectionStates()
        refreshStagePreview()
    }

    func select(urls: Set<URL>) {
        let paths = Set(urls.map { $0.standardizedFileURL.path })
        var matched = Set<IndexPath>()
        for (sIdx, section) in sections.enumerated() {
            for (iIdx, item) in section.items.enumerated() where paths.contains(item.url.standardizedFileURL.path) {
                matched.insert(IndexPath(item: iIdx, section: sIdx))
            }
        }
        if !matched.isEmpty {
            collection.selectionIndexPaths = matched
            if let first = matched.min(by: { ($0.section, $0.item) < ($1.section, $1.item) }) {
                collection.scrollToItems(at: [first], scrollPosition: .centeredHorizontally)
            }
            updateVisibleSelectionStates()
            refreshStagePreview()
        }
    }

    func selectAll() {
        guard !flatItems.isEmpty else { return }
        var all = Set<IndexPath>()
        for (sIdx, section) in sections.enumerated() {
            for iIdx in section.items.indices {
                all.insert(IndexPath(item: iIdx, section: sIdx))
            }
        }
        collection.selectionIndexPaths = all
        handleSelectionChanged()
    }

    func deselectAll() {
        collection.selectionIndexPaths = []
        handleSelectionChanged()
    }

    func focus() {
        window?.makeFirstResponder(collection)
        updateVisibleSelectionStates()
    }

    func scrollToTop() {
        if let first = indexPath(forFlatIndex: 0) {
            collection.scrollToItems(at: [first], scrollPosition: .leadingEdge)
        }
    }

    func moveSelection(by delta: Int) {
        guard !flatItems.isEmpty else { return }
        let current = collection.selectionIndexPaths.compactMap { flatIndex(for: $0) }.sorted().last ?? -1
        let target: Int
        if current < 0 {
            target = delta >= 0 ? 0 : flatItems.count - 1
        } else {
            target = max(0, min(flatItems.count - 1, current + delta))
        }
        guard let ip = indexPath(forFlatIndex: target) else { return }
        collection.selectionIndexPaths = [ip]
        collection.scrollToItems(at: [ip], scrollPosition: .centeredHorizontally)
        handleSelectionChanged()
    }

    // MARK: - 就地重命名

    func startRenameSelected() {
        guard selectedItems.count == 1, let item = selectedItems.first, let win = window else { return }
        guard renameField == nil else { return }
        let field = InlineRenameField(text: item.name, isDirectory: item.isDirectory, font: captionLabel.font ?? .systemFont(ofSize: 12), alignment: .center)
        renameField = field
        captionLabel.isHidden = true
        stageContainer.addSubview(field)
        let w = min(max(180, stageContainer.bounds.width - 60), 420)
        field.frame = NSRect(x: round((stageContainer.bounds.width - w) / 2), y: captionLabel.frame.minY - 1, width: w, height: 22)
        field.onEndEditing = { [weak self] newName, commit in
            guard let self else { return }
            self.renameField = nil
            self.captionLabel.isHidden = false
            self.focus()
            if commit {
                FileOperations.performRename(item: item, newName: newName, window: self.window) { [weak self] oldURL, newURL in
                    self?.onFileRenamed?(oldURL, newURL)
                }
            }
        }
        field.beginEditing(in: win)
    }

    // MARK: - 键盘与选中联动

    private func handleGalleryKey(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods.isEmpty {
            switch event.keyCode {
            case 123: // ←
                moveSelection(by: -1)
                return true
            case 124: // →
                moveSelection(by: 1)
                return true
            case 36: // Return
                startRenameSelected()
                return true
            default:
                break
            }
        } else if mods == [.shift] {
            if event.keyCode == 123 || event.keyCode == 124 {
                extendSelection(by: event.keyCode == 123 ? -1 : 1)
                return true
            }
        }
        return keyHandler?(event) ?? false
    }

    private func extendSelection(by delta: Int) {
        guard !flatItems.isEmpty else { return }
        let sorted = collection.selectionIndexPaths.compactMap { flatIndex(for: $0) }.sorted()
        let edge = delta < 0 ? (sorted.first ?? 0) : (sorted.last ?? 0)
        let next = max(0, min(flatItems.count - 1, edge + delta))
        guard let ip = indexPath(forFlatIndex: next) else { return }
        var set = collection.selectionIndexPaths
        set.insert(ip)
        collection.selectionIndexPaths = set
        collection.scrollToItems(at: [ip], scrollPosition: .centeredHorizontally)
        handleSelectionChanged()
    }

    private func handleSelectionChanged() {
        let urls = Set(selectedItems.map { $0.url })
        onSelectionChange?(urls)
        updateVisibleSelectionStates()
        refreshStagePreview()
    }

    private func updateVisibleSelectionStates() {
        let active = isPaneActive && (window?.isKeyWindow ?? false)
        for item in collection.visibleItems() {
            (item as? GalleryThumbnailItem)?.applySelectionStyle(isPaneActive: active)
        }
    }

    // MARK: - 主舞台预览渲染

    private func refreshStagePreview() {
        guard !isHidden, window != nil else { return }
        let sel = selectedItems
        if sel.isEmpty {
            qlPreviewView?.previewItem = nil
            previewedURL = nil
            hasActivatedQLPreview = false
            previewHost.isHidden = true
            multiSelectContainer.isHidden = true
            captionLabel.stringValue = ""
            return
        }

        if sel.count > 1 {
            qlPreviewView?.previewItem = nil
            previewedURL = nil
            hasActivatedQLPreview = false
            previewHost.isHidden = true
            multiSelectContainer.isHidden = false
            multiSelectIcon.image = IconCache.shared.icon(for: sel[0])
            multiSelectLabel.stringValue = String(format: "已选 %d 个项目".localized, sel.count)
            captionLabel.stringValue = String(format: "共 %d 个项目".localized, sel.count)
            return
        }

        let item = sel[0]
        multiSelectContainer.isHidden = true
        previewHost.isHidden = false
        if let firstIP = collection.selectionIndexPaths.first,
           firstIP.section < sections.count,
           !sections[firstIP.section].title.isEmpty {
            captionLabel.stringValue = "\(sections[firstIP.section].title)  ·  \(item.name)"
        } else {
            captionLabel.stringValue = item.name
        }

        if previewedURL == item.url, qlPreviewView != nil {
            return
        }
        previewedURL = item.url

        let ql: QLPreviewView
        if let existing = qlPreviewView {
            ql = existing
        } else if let created = QLPreviewView(frame: previewHost.bounds, style: .normal) {
            created.translatesAutoresizingMaskIntoConstraints = false
            created.autostarts = false
            created.shouldCloseWithWindow = false
            previewHost.addSubview(created)
            NSLayoutConstraint.activate([
                created.topAnchor.constraint(equalTo: previewHost.topAnchor),
                created.bottomAnchor.constraint(equalTo: previewHost.bottomAnchor),
                created.leadingAnchor.constraint(equalTo: previewHost.leadingAnchor),
                created.trailingAnchor.constraint(equalTo: previewHost.trailingAnchor)
            ])
            qlPreviewView = created
            ql = created
        } else {
            return
        }
        ql.previewItem = item.url as NSURL
        hasActivatedQLPreview = true
    }

    // MARK: - 舞台区域兜底接收拖拽

    /// 供窗口级统一拖拽分发调用：根据窗口坐标定位画廊缩略图文件夹或当前目录，并更新高亮。
    func resolveDropDestination(atWindowPoint windowPoint: NSPoint, showHighlight: Bool) -> URL? {
        collection.resolveExternalDropDestination(atWindowPoint: windowPoint, showHighlight: showHighlight)
    }

    func clearExternalDropHighlight() {
        collection.clearExternalDropHighlight()
        dropHighlightView.isHidden = true
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard FileOperations.canAcceptDrop(from: sender), let destURL = currentFolderURL else {
            dropHighlightView.isHidden = true
            return []
        }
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

// MARK: - 数据源与代理

extension FileGalleryView: NSCollectionViewDataSource, NSCollectionViewDelegate, NSCollectionViewDelegateFlowLayout {

    func numberOfSections(in collectionView: NSCollectionView) -> Int {
        sections.count
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        guard section >= 0, section < sections.count else { return 0 }
        return sections[section].items.count
    }

    func collectionView(_ collectionView: NSCollectionView,
                        layout collectionViewLayout: NSCollectionViewLayout,
                        referenceSizeForHeaderInSection section: Int) -> NSSize {
        guard section >= 0, section < sections.count else { return .zero }
        let s = sections[section]
        guard !s.title.isEmpty else { return .zero }
        let width = GallerySectionHeader.idealWidth(title: s.title, count: s.items.count)
        return NSSize(width: width, height: Self.stripHeight(for: thumbnailSize))
    }

    func collectionView(_ collectionView: NSCollectionView,
                        viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
                        at indexPath: IndexPath) -> NSView {
        let view = collectionView.makeSupplementaryView(
            ofKind: kind,
            withIdentifier: GallerySectionHeader.identifier,
            for: indexPath
        )
        if let header = view as? GallerySectionHeader, indexPath.section < sections.count {
            let s = sections[indexPath.section]
            header.configure(title: s.title, count: s.items.count, showLeadingDivider: indexPath.section > 0)
        }
        return view
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let cell = collectionView.makeItem(withIdentifier: GalleryThumbnailItem.identifier, for: indexPath)
        if let thumb = cell as? GalleryThumbnailItem, let model = item(at: indexPath) {
            let active = isPaneActive && (window?.isKeyWindow ?? false)
            thumb.configure(with: model, thumbSize: thumbnailSize, isPaneActive: active)
        }
        return cell
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        onActivate?()
        handleSelectionChanged()
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        handleSelectionChanged()
    }

    func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool {
        !indexPaths.isEmpty
    }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> (any NSPasteboardWriting)? {
        guard let model = item(at: indexPath) else { return nil }
        return model.url as NSURL
    }
}

// MARK: - 画廊分组分隔标头（横向缩略图条内的轻量分组标识）

private final class GallerySectionHeader: NSView {
    static let identifier = NSUserInterfaceItemIdentifier("GallerySectionHeader")

    private let divider = NSView()
    private let pill = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")

    static func idealWidth(title: String, count: Int) -> CGFloat {
        let titleFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let countFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        let tw = (title as NSString).size(withAttributes: [.font: titleFont]).width
        let cw = ("\(count)" as NSString).size(withAttributes: [.font: countFont]).width
        return min(max(ceil(tw + cw + 34), 46), 130)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.wantsLayer = true
        addSubview(divider)

        pill.translatesAutoresizingMaskIntoConstraints = false
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 9
        addSubview(pill)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        pill.addSubview(titleLabel)

        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        countLabel.textColor = .tertiaryLabelColor
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        pill.addSubview(countLabel)

        NSLayoutConstraint.activate([
            divider.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            divider.centerYAnchor.constraint(equalTo: centerYAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            divider.heightAnchor.constraint(equalTo: heightAnchor, multiplier: 0.56),

            pill.leadingAnchor.constraint(equalTo: divider.trailingAnchor, constant: 8),
            pill.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            pill.centerYAnchor.constraint(equalTo: centerYAnchor),
            pill.heightAnchor.constraint(equalToConstant: 20),

            titleLabel.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 7),
            titleLabel.centerYAnchor.constraint(equalTo: pill.centerYAnchor),

            countLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 4),
            countLabel.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -7),
            countLabel.centerYAnchor.constraint(equalTo: pill.centerYAnchor)
        ])

        updateColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        divider.layer?.backgroundColor = Theme.hairline.cgColor
        pill.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
    }

    func configure(title: String, count: Int, showLeadingDivider: Bool) {
        divider.isHidden = !showLeadingDivider
        titleLabel.stringValue = title
        countLabel.stringValue = "\(count)"
    }
}

// MARK: - 横向滚轮转发滚动视图

private final class GalleryStripScrollView: OverlayScrollView {
    /// 鼠标在底部画廊条上上下滚动滚轮时，自动转为左右横向滚动（与访达画廊体验一致）。
    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) && abs(event.scrollingDeltaY) > 0.1 {
            let clip = contentView
            guard let doc = documentView else {
                super.scrollWheel(with: event)
                return
            }
            let maxX = max(0, doc.frame.width - clip.bounds.width)
            if maxX > 0 {
                let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 14
                var origin = clip.bounds.origin
                origin.x = max(0, min(maxX, origin.x - delta))
                clip.scroll(to: origin)
                reflectScrolledClipView(clip)
                return
            }
        }
        super.scrollWheel(with: event)
    }
}

// MARK: - 画廊底部缩略图 CollectionView

private final class GalleryCollectionView: NSCollectionView {
    var keyHandler: ((NSEvent) -> Bool)?
    var menuProvider: ((FileItem?) -> NSMenu?)?
    var onActivate: (() -> Void)?
    var itemProvider: ((IndexPath) -> FileItem?)?
    var onOpenItem: ((FileItem) -> Void)?
    var onSelectionChanged: (() -> Void)?
    var onFirstResponderChanged: (() -> Void)?
    var currentFolderURLProvider: (() -> URL?)?
    var onDropFiles: (([URL], URL, Bool) -> Void)?
    var onDropHighlightChange: ((Bool) -> Void)?

    private weak var highlightedFolderItem: NSCollectionViewItem?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFirstResponderChanged?() }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onFirstResponderChanged?() }
        return ok
    }

    override func keyDown(with event: NSEvent) {
        if keyHandler?(event) == true { return }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        onActivate?()
        let point = convert(event.locationInWindow, from: nil)
        let clickedPath = indexPathForItem(at: point)

        if event.clickCount >= 2, let path = clickedPath, let item = itemProvider?(path) {
            if !selectionIndexPaths.contains(path) {
                selectionIndexPaths = [path]
                onSelectionChanged?()
            }
            onOpenItem?(item)
            return
        }

        super.mouseDown(with: event)
        onSelectionChanged?()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        window?.makeFirstResponder(self)
        onActivate?()
        let point = convert(event.locationInWindow, from: nil)
        if let ip = indexPathForItem(at: point) {
            if !selectionIndexPaths.contains(ip) {
                selectionIndexPaths = [ip]
                onSelectionChanged?()
            }
            return menuProvider?(itemProvider?(ip))
        }
        return menuProvider?(nil)
    }

    // MARK: 统一拖入接收

    private func resolveDropTarget(for sender: any NSDraggingInfo) -> ([URL], URL, IndexPath?)? {
        guard FileOperations.canAcceptDrop(from: sender) else { return nil }
        let urls = FileOperations.readURLs(from: sender)
        let localPoint = convert(sender.draggingLocation, from: nil)
        if let ip = indexPathForItem(at: localPoint), let item = itemProvider?(ip), item.isDirectory {
            return (urls, item.url, ip)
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

    private func updateDropHighlight(folderIP: IndexPath?) {
        if let ip = folderIP, let folderItem = item(at: ip) {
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
        if bounds.contains(localPoint),
           let ip = indexPathForItem(at: localPoint),
           let targetItem = itemProvider?(ip),
           targetItem.isDirectory {
            if showHighlight {
                updateDropHighlight(folderIP: ip)
            }
            return targetItem.url
        }
        guard let current = currentFolderURLProvider?() else {
            clearDropHighlight()
            return nil
        }
        if showHighlight {
            updateDropHighlight(folderIP: nil)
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
        if op.isEmpty { clearDropHighlight() } else { updateDropHighlight(folderIP: folderIP) }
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

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        resolveDropTarget(for: sender) != nil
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
}

// MARK: - 画廊单张缩略图单元格（对标访达 TGalleryIconView + TGalleryIconSelectionView）

private final class GalleryThumbnailItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("GalleryThumbnailItem")

    private let selectionRing = NSView()
    private let thumbView = NSImageView()
    private var currentURL: URL?
    private var activePane = false

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 78, height: 78))
        view.wantsLayer = true

        selectionRing.translatesAutoresizingMaskIntoConstraints = false
        selectionRing.wantsLayer = true
        selectionRing.layer?.cornerRadius = 7
        selectionRing.layer?.borderWidth = 0
        view.addSubview(selectionRing)

        thumbView.translatesAutoresizingMaskIntoConstraints = false
        thumbView.imageScaling = .scaleProportionallyUpOrDown
        thumbView.unregisterDraggedTypes()
        thumbView.wantsLayer = true
        thumbView.layer?.cornerRadius = 4
        thumbView.layer?.masksToBounds = true
        selectionRing.addSubview(thumbView)

        NSLayoutConstraint.activate([
            selectionRing.topAnchor.constraint(equalTo: view.topAnchor, constant: 1),
            selectionRing.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -1),
            selectionRing.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 1),
            selectionRing.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -1),

            thumbView.topAnchor.constraint(equalTo: selectionRing.topAnchor, constant: 5),
            thumbView.bottomAnchor.constraint(equalTo: selectionRing.bottomAnchor, constant: -5),
            thumbView.leadingAnchor.constraint(equalTo: selectionRing.leadingAnchor, constant: 5),
            thumbView.trailingAnchor.constraint(equalTo: selectionRing.trailingAnchor, constant: -5)
        ])
    }

    override var isSelected: Bool {
        didSet { applySelectionStyle(isPaneActive: activePane) }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        currentURL = nil
        thumbView.image = nil
        isSelected = false
    }

    func configure(with item: FileItem, thumbSize: CGFloat, isPaneActive: Bool) {
        self.activePane = isPaneActive
        self.currentURL = item.url
        self.thumbView.image = IconCache.shared.icon(for: item)
        self.view.toolTip = item.name
        applySelectionStyle(isPaneActive: isPaneActive)

        guard !item.isDirectory else { return }
        let targetURL = item.url
        let scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let req = QLThumbnailGenerator.Request(
            fileAt: targetURL,
            size: CGSize(width: thumbSize, height: thumbSize),
            scale: scale,
            representationTypes: .thumbnail
        )
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { [weak self] rep, _ in
            guard let rep else { return }
            DispatchQueue.main.async {
                guard let self, self.currentURL == targetURL else { return }
                self.thumbView.image = rep.nsImage
            }
        }
    }

    func applySelectionStyle(isPaneActive: Bool) {
        self.activePane = isPaneActive
        guard let layer = selectionRing.layer else { return }
        if isSelected {
            layer.borderWidth = 2.5
            let color = isPaneActive ? NSColor.controlAccentColor : NSColor.unemphasizedSelectedContentBackgroundColor
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                layer.borderColor = color.cgColor
                layer.backgroundColor = color.withAlphaComponent(0.10).cgColor
            }
        } else {
            layer.borderWidth = 0
            layer.borderColor = nil
            layer.backgroundColor = nil
        }
    }
}
