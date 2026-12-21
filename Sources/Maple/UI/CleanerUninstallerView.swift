import AppKit

// MARK: - 应用卸载视图（顶部切换「应用卸载」进入：秒速列出所有第三方软件，支持精确关联残留清理与「重置应用」）

final class CleanerUninstallerView: NSView, NSTableViewDataSource, NSTableViewDelegate {

    var onLocateInMaple: ((URL) -> Void)?
    var hostWindowProvider: (() -> NSWindow?)?

    private enum SortMode: Int {
        case bySize
        case byName
        case byIdle
    }

    private enum ArtifactRow {
        case header(AppArtifactKind, [Int], Int64)
        case item(Int)
    }

    private var allApps: [InstalledAppEntry] = []
    private var filteredApps: [InstalledAppEntry] = []
    private var selectedAppID: String?
    private var artifactRows: [ArtifactRow] = []

    private var hasLoadedOnce = false
    private var isLoadingApps = false
    private var isLoadingArtifacts = false
    private var isOperating = false
    private var onlyUnused90 = false
    private var sortMode: SortMode = .bySize
    private var searchQuery: String = ""

    private var appListToken: CleanerCancellationToken?
    private var artifactToken: CleanerCancellationToken?

    private var sidebarWidthConstraint: NSLayoutConstraint?
    private var sidebarWidthAtDragStart: CGFloat = 290
    private static let minSidebarWidth: CGFloat = 240
    private static let maxSidebarWidth: CGFloat = 420
    private static let sidebarWidthPrefKey = "MapleUninstallerSidebarWidth"

    // MARK: - UI 控件
    private let headerTitleLabel = NSTextField(labelWithString: "")
    private let headerSubtitleLabel = NSTextField(labelWithString: "")
    private let refreshButton = CleanerPillButton(title: "刷新".localized, symbolName: "arrow.clockwise", style: .soft, height: 28, horizontalPadding: 11, fontSize: 12)
    private let searchField = CleanerSearchFieldView()
    private let filterBar = CleanerFilterBarView()
    private let sortBar = CleanerFilterBarView()

    private let appTable = NSTableView()
    private let appEmptyLabel = NSTextField(labelWithString: "")
    private let appLoadingSpinner = NSProgressIndicator()

    private let detailIconView = NSImageView()
    private let detailTitleLabel = NSTextField(labelWithString: "")
    private let detailRunningBadge = CleanerPillBadge()
    private let detailMetaLabel = NSTextField(labelWithString: "")
    private let detailSizeLabel = NSTextField(labelWithString: "")
    private let toggleAllButton = CleanerPillButton(title: "取消全选".localized, style: .soft, height: 26, horizontalPadding: 11, fontSize: 11.5)
    private let artifactTable = NSTableView()
    private let artifactEmptyLabel = NSTextField(labelWithString: "")
    private let artifactSpinner = NSProgressIndicator()
    private let detailProgressBar = NSProgressIndicator()
    private let actionProgressBar = NSProgressIndicator()

    private let footerSummaryLabel = NSTextField(labelWithString: "")
    private let resetAppButton = CleanerPillButton(title: "重置应用".localized, symbolName: "arrow.counterclockwise", style: .soft, height: 32, horizontalPadding: 14, fontSize: 12.5)
    private let resetInfoIcon = NSImageView()
    private let permanentDeleteButton = CleanerPillButton(title: "彻底删除…".localized, style: .destructive, height: 32, horizontalPadding: 15, fontSize: 12.5)
    private let uninstallTrashButton = CleanerPillButton(title: "移到废纸篓卸载".localized, style: .primary, height: 32, horizontalPadding: 17, fontSize: 12.5)

    // MARK: - 左侧应用行单元格

    private final class AppRowCellView: NSTableCellView {
        private let iconView = NSImageView()
        private let nameLabel = NSTextField(labelWithString: "")
        private let subLabel = NSTextField(labelWithString: "")
        private let runningBadge = CleanerPillBadge()
        private let sizeLabel = NSTextField(labelWithString: "")

        init(identifier: NSUserInterfaceItemIdentifier) {
            super.init(frame: .zero)
            self.identifier = identifier

            iconView.translatesAutoresizingMaskIntoConstraints = false
            iconView.imageScaling = .scaleProportionallyDown
            addSubview(iconView)

            nameLabel.translatesAutoresizingMaskIntoConstraints = false
            nameLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
            nameLabel.textColor = .labelColor
            nameLabel.lineBreakMode = .byTruncatingTail
            nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            addSubview(nameLabel)

            runningBadge.translatesAutoresizingMaskIntoConstraints = false
            runningBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
            runningBadge.isHidden = true
            addSubview(runningBadge)

            subLabel.translatesAutoresizingMaskIntoConstraints = false
            subLabel.font = .systemFont(ofSize: 10.5)
            subLabel.textColor = .secondaryLabelColor
            subLabel.lineBreakMode = .byTruncatingTail
            subLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            addSubview(subLabel)

            sizeLabel.translatesAutoresizingMaskIntoConstraints = false
            sizeLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
            sizeLabel.textColor = .secondaryLabelColor
            sizeLabel.alignment = .right
            sizeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
            addSubview(sizeLabel)

            NSLayoutConstraint.activate([
                iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
                iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
                iconView.widthAnchor.constraint(equalToConstant: 28),
                iconView.heightAnchor.constraint(equalToConstant: 28),

                nameLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 9),
                nameLabel.topAnchor.constraint(equalTo: topAnchor, constant: 8),

                runningBadge.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 5),
                runningBadge.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),
                runningBadge.trailingAnchor.constraint(lessThanOrEqualTo: sizeLabel.leadingAnchor, constant: -6),

                subLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
                subLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
                subLabel.trailingAnchor.constraint(lessThanOrEqualTo: sizeLabel.leadingAnchor, constant: -6),

                sizeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
                sizeLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func configure(app: InstalledAppEntry) {
            iconView.image = CleanerIconCache.appIcon(forPath: app.url.path)
            nameLabel.stringValue = app.name
            if app.isRunning {
                runningBadge.isHidden = false
                runningBadge.configure(text: "运行中".localized, color: .systemGreen)
            } else {
                runningBadge.isHidden = true
            }

            var parts: [String] = []
            if !app.version.isEmpty { parts.append("v\(app.version)") }
            if let days = app.daysUnused {
                if app.lastUsedDate != nil {
                    parts.append(days == 0 ? "今天打开过".localized : String(format: "%d 天未打开".localized, days))
                } else if app.isUnused90Days {
                    parts.append(String(format: "闲置超 %d 天".localized, days))
                }
            }
            subLabel.stringValue = parts.isEmpty ? app.bundleID : parts.joined(separator: " · ")
            sizeLabel.stringValue = Format.bytes(app.totalSize)
            sizeLabel.textColor = app.isUnused90Days ? .systemIndigo : .secondaryLabelColor
            self.toolTip = "\(app.name)\n\(app.bundleID)\n\(app.url.path)"
        }
    }

    // MARK: - 右侧关联残留行单元格

    private final class ArtifactRowCellView: NSTableCellView {
        private let checkbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
        private let iconView = NSImageView()
        private let nameLabel = NSTextField(labelWithString: "")
        private let adminBadge = CleanerPillBadge()
        private let pathLabel = NSTextField(labelWithString: "")
        private let sizeLabel = NSTextField(labelWithString: "")
        private let locateBtn = CleanerLocateButton()

        var onToggleCheck: ((Bool) -> Void)?
        var onLocate: (() -> Void)?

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
            addSubview(nameLabel)

            adminBadge.translatesAutoresizingMaskIntoConstraints = false
            adminBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
            adminBadge.isHidden = true
            addSubview(adminBadge)

            pathLabel.translatesAutoresizingMaskIntoConstraints = false
            pathLabel.font = .systemFont(ofSize: 11)
            pathLabel.textColor = .secondaryLabelColor
            pathLabel.lineBreakMode = .byTruncatingMiddle
            pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            addSubview(pathLabel)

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

                adminBadge.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 6),
                adminBadge.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),
                adminBadge.trailingAnchor.constraint(lessThanOrEqualTo: sizeLabel.leadingAnchor, constant: -10),

                pathLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
                pathLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
                pathLabel.trailingAnchor.constraint(lessThanOrEqualTo: sizeLabel.leadingAnchor, constant: -10),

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

        func configure(item: AppArtifactItem) {
            checkbox.isEnabled = !item.requiresAdmin
            checkbox.state = item.isSelected ? .on : .off
            iconView.image = CleanerIconCache.icon(forFilePath: item.url.path, isDirectory: item.isDirectory, appBundlePath: item.kind == .appBundle ? item.url.path : nil)
            nameLabel.stringValue = item.name
            pathLabel.stringValue = (item.url.path as NSString).abbreviatingWithTildeInPath
            sizeLabel.stringValue = Format.bytes(item.size)
            if item.requiresAdmin {
                adminBadge.isHidden = false
                adminBadge.configure(text: "需管理员权限".localized, color: .systemOrange)
                self.toolTip = "\(item.url.path)\n" + "此项位于系统目录或无删除权限，请自行用管理员权限移除。".localized
            } else {
                adminBadge.isHidden = true
                self.toolTip = item.url.path
            }
        }

        @objc private func checkChanged() {
            onToggleCheck?(checkbox.state == .on)
        }

        @objc private func locateClicked() {
            onLocate?()
        }
    }

    // MARK: - 初始化与布局

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        buildUI()
        refreshLocalizedStrings()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildUI() {
        wantsLayer = true

        // 1. 顶部工具条
        let headerView = NSView()
        headerView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(headerView)

        headerTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        headerTitleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        headerTitleLabel.textColor = .labelColor
        headerView.addSubview(headerTitleLabel)

        headerSubtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        headerSubtitleLabel.font = .systemFont(ofSize: 11.5)
        headerSubtitleLabel.textColor = .secondaryLabelColor
        headerSubtitleLabel.lineBreakMode = .byTruncatingTail
        headerView.addSubview(headerSubtitleLabel)

        refreshButton.translatesAutoresizingMaskIntoConstraints = false
        refreshButton.onClick = { [weak self] in self?.reloadApps() }
        headerView.addSubview(refreshButton)

        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.onTextChange = { [weak self] text in
            guard let self else { return }
            self.searchQuery = text
            self.applyFilterAndSort(preserveSelection: true)
        }
        headerView.addSubview(searchField)

        filterBar.translatesAutoresizingMaskIntoConstraints = false
        filterBar.onSelect = { [weak self] id in
            guard let self else { return }
            self.onlyUnused90 = (id == "unused90")
            self.applyFilterAndSort(preserveSelection: true)
        }
        headerView.addSubview(filterBar)

        sortBar.translatesAutoresizingMaskIntoConstraints = false
        sortBar.onSelect = { [weak self] id in
            guard let self else { return }
            switch id {
            case "name": self.sortMode = .byName
            case "idle": self.sortMode = .byIdle
            default:     self.sortMode = .bySize
            }
            self.applyFilterAndSort(preserveSelection: true)
        }
        headerView.addSubview(sortBar)

        actionProgressBar.translatesAutoresizingMaskIntoConstraints = false
        actionProgressBar.style = .bar
        actionProgressBar.isIndeterminate = false
        actionProgressBar.minValue = 0
        actionProgressBar.maxValue = 1
        actionProgressBar.controlSize = .small
        actionProgressBar.isHidden = true
        addSubview(actionProgressBar)

        let topDivider = Theme.hairlineView()
        addSubview(topDivider)

        // 2. 主体双栏
        let bodyView = NSView()
        bodyView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bodyView)

        let sidebarBg = NSVisualEffectView()
        sidebarBg.translatesAutoresizingMaskIntoConstraints = false
        sidebarBg.material = .sidebar
        sidebarBg.blendingMode = .withinWindow
        sidebarBg.state = .followsWindowActiveState
        bodyView.addSubview(sidebarBg)

        let appScroll = OverlayScrollView()
        appScroll.translatesAutoresizingMaskIntoConstraints = false
        appScroll.drawsBackground = false
        appScroll.borderType = .noBorder
        appScroll.hasVerticalScroller = true
        appScroll.autohidesScrollers = true

        let appCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("app"))
        appCol.resizingMask = .autoresizingMask
        appTable.addTableColumn(appCol)
        appTable.headerView = nil
        appTable.backgroundColor = .clear
        appTable.rowHeight = 48
        appTable.intercellSpacing = NSSize(width: 0, height: 2)
        appTable.wantsLayer = true
        appTable.dataSource = self
        appTable.delegate = self
        appScroll.documentView = appTable
        sidebarBg.addSubview(appScroll)

        appEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        appEmptyLabel.font = .systemFont(ofSize: 12)
        appEmptyLabel.textColor = .secondaryLabelColor
        appEmptyLabel.alignment = .center
        appEmptyLabel.isHidden = true
        sidebarBg.addSubview(appEmptyLabel)

        appLoadingSpinner.translatesAutoresizingMaskIntoConstraints = false
        appLoadingSpinner.style = .spinning
        appLoadingSpinner.controlSize = .regular
        appLoadingSpinner.isHidden = true
        sidebarBg.addSubview(appLoadingSpinner)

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

        // 右侧应用概要头
        let detailHeader = NSView()
        detailHeader.translatesAutoresizingMaskIntoConstraints = false
        detailArea.addSubview(detailHeader)

        detailIconView.translatesAutoresizingMaskIntoConstraints = false
        detailIconView.imageScaling = .scaleProportionallyDown
        detailHeader.addSubview(detailIconView)

        detailTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        detailTitleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        detailTitleLabel.textColor = .labelColor
        detailTitleLabel.lineBreakMode = .byTruncatingTail
        detailHeader.addSubview(detailTitleLabel)

        detailRunningBadge.translatesAutoresizingMaskIntoConstraints = false
        detailRunningBadge.isHidden = true
        detailHeader.addSubview(detailRunningBadge)

        detailMetaLabel.translatesAutoresizingMaskIntoConstraints = false
        detailMetaLabel.font = .systemFont(ofSize: 11)
        detailMetaLabel.textColor = .secondaryLabelColor
        detailMetaLabel.lineBreakMode = .byTruncatingMiddle
        detailHeader.addSubview(detailMetaLabel)

        detailSizeLabel.translatesAutoresizingMaskIntoConstraints = false
        detailSizeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        detailSizeLabel.textColor = .tertiaryLabelColor
        detailSizeLabel.lineBreakMode = .byTruncatingTail
        detailHeader.addSubview(detailSizeLabel)

        toggleAllButton.translatesAutoresizingMaskIntoConstraints = false
        toggleAllButton.onClick = { [weak self] in self?.toggleAllArtifacts() }
        detailHeader.addSubview(toggleAllButton)

        let detailDivider = Theme.hairlineView()
        detailArea.addSubview(detailDivider)

        detailProgressBar.translatesAutoresizingMaskIntoConstraints = false
        detailProgressBar.style = .bar
        detailProgressBar.isIndeterminate = false
        detailProgressBar.minValue = 0
        detailProgressBar.maxValue = 1
        detailProgressBar.controlSize = .small
        detailProgressBar.isHidden = true
        detailArea.addSubview(detailProgressBar)

        let artifactScroll = OverlayScrollView()
        artifactScroll.translatesAutoresizingMaskIntoConstraints = false
        artifactScroll.drawsBackground = true
        artifactScroll.backgroundColor = .controlBackgroundColor
        artifactScroll.borderType = .noBorder
        artifactScroll.hasVerticalScroller = true
        artifactScroll.autohidesScrollers = true

        let artCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("artifact"))
        artCol.resizingMask = .autoresizingMask
        artifactTable.addTableColumn(artCol)
        artifactTable.headerView = nil
        artifactTable.backgroundColor = .controlBackgroundColor
        artifactTable.rowHeight = 46
        artifactTable.intercellSpacing = NSSize(width: 0, height: 1)
        artifactTable.wantsLayer = true
        artifactTable.dataSource = self
        artifactTable.delegate = self
        artifactScroll.documentView = artifactTable
        detailArea.addSubview(artifactScroll)

        artifactEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        artifactEmptyLabel.font = .systemFont(ofSize: 12.5)
        artifactEmptyLabel.textColor = .secondaryLabelColor
        artifactEmptyLabel.alignment = .center
        detailArea.addSubview(artifactEmptyLabel)

        artifactSpinner.translatesAutoresizingMaskIntoConstraints = false
        artifactSpinner.style = .spinning
        artifactSpinner.controlSize = .regular
        artifactSpinner.isHidden = true
        detailArea.addSubview(artifactSpinner)

        // 3. 底部操作栏
        let bottomDivider = Theme.hairlineView()
        addSubview(bottomDivider)

        let footerView = NSView()
        footerView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(footerView)

        footerSummaryLabel.translatesAutoresizingMaskIntoConstraints = false
        footerSummaryLabel.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        footerSummaryLabel.textColor = .labelColor
        footerSummaryLabel.lineBreakMode = .byTruncatingMiddle
        footerSummaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        footerView.addSubview(footerSummaryLabel)

        let resetTip = "保留应用本体，仅将该软件的偏好设置、缓存与应用数据移到废纸篓，使其恢复为刚安装时的初始状态（常用于修复应用闪退或配置异常；所有移除文件均可从废纸篓恢复）".localized
        resetAppButton.translatesAutoresizingMaskIntoConstraints = false
        resetAppButton.toolTip = resetTip
        resetAppButton.onClick = { [weak self] in self?.resetAppClicked() }
        footerView.addSubview(resetAppButton)

        resetInfoIcon.translatesAutoresizingMaskIntoConstraints = false
        resetInfoIcon.image = Theme.symbol("info.circle", size: 13.5, weight: .regular)
        resetInfoIcon.contentTintColor = .tertiaryLabelColor
        resetInfoIcon.toolTip = resetTip
        footerView.addSubview(resetInfoIcon)

        permanentDeleteButton.translatesAutoresizingMaskIntoConstraints = false
        permanentDeleteButton.onClick = { [weak self] in self?.uninstallClicked(mode: .permanent) }
        footerView.addSubview(permanentDeleteButton)

        uninstallTrashButton.translatesAutoresizingMaskIntoConstraints = false
        uninstallTrashButton.onClick = { [weak self] in self?.uninstallClicked(mode: .trash) }
        footerView.addSubview(uninstallTrashButton)

        let savedWidth = UserDefaults.standard.double(forKey: Self.sidebarWidthPrefKey)
        let initialWidth: CGFloat = savedWidth >= Double(Self.minSidebarWidth) && savedWidth <= Double(Self.maxSidebarWidth)
            ? CGFloat(savedWidth)
            : 290
        let widthConstraint = sidebarBg.widthAnchor.constraint(equalToConstant: initialWidth)
        sidebarWidthConstraint = widthConstraint

        NSLayoutConstraint.activate([
            headerView.topAnchor.constraint(equalTo: topAnchor),
            headerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerView.heightAnchor.constraint(equalToConstant: 86),

            headerTitleLabel.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 16),
            headerTitleLabel.topAnchor.constraint(equalTo: headerView.topAnchor, constant: 12),

            headerSubtitleLabel.leadingAnchor.constraint(equalTo: headerTitleLabel.trailingAnchor, constant: 10),
            headerSubtitleLabel.centerYAnchor.constraint(equalTo: headerTitleLabel.centerYAnchor),
            headerSubtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: refreshButton.leadingAnchor, constant: -12),

            refreshButton.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -16),
            refreshButton.centerYAnchor.constraint(equalTo: headerTitleLabel.centerYAnchor),

            searchField.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 16),
            searchField.bottomAnchor.constraint(equalTo: headerView.bottomAnchor, constant: -12),
            searchField.widthAnchor.constraint(equalToConstant: 240),
            searchField.heightAnchor.constraint(equalToConstant: 28),

            filterBar.leadingAnchor.constraint(equalTo: searchField.trailingAnchor, constant: 6),
            filterBar.centerYAnchor.constraint(equalTo: searchField.centerYAnchor),
            filterBar.heightAnchor.constraint(equalToConstant: 28),
            filterBar.widthAnchor.constraint(equalToConstant: 220),

            sortBar.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -6),
            sortBar.leadingAnchor.constraint(greaterThanOrEqualTo: filterBar.trailingAnchor, constant: 4),
            sortBar.centerYAnchor.constraint(equalTo: searchField.centerYAnchor),
            sortBar.heightAnchor.constraint(equalToConstant: 28),

            actionProgressBar.topAnchor.constraint(equalTo: headerView.bottomAnchor, constant: -2),
            actionProgressBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            actionProgressBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            actionProgressBar.heightAnchor.constraint(equalToConstant: 3),

            topDivider.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            topDivider.leadingAnchor.constraint(equalTo: leadingAnchor),
            topDivider.trailingAnchor.constraint(equalTo: trailingAnchor),
            topDivider.heightAnchor.constraint(equalToConstant: 1),

            bodyView.topAnchor.constraint(equalTo: topDivider.bottomAnchor),
            bodyView.leadingAnchor.constraint(equalTo: leadingAnchor),
            bodyView.trailingAnchor.constraint(equalTo: trailingAnchor),
            bodyView.bottomAnchor.constraint(equalTo: bottomDivider.topAnchor),

            sidebarBg.topAnchor.constraint(equalTo: bodyView.topAnchor),
            sidebarBg.leadingAnchor.constraint(equalTo: bodyView.leadingAnchor),
            sidebarBg.bottomAnchor.constraint(equalTo: bodyView.bottomAnchor),
            widthConstraint,

            appScroll.topAnchor.constraint(equalTo: sidebarBg.topAnchor, constant: 6),
            appScroll.leadingAnchor.constraint(equalTo: sidebarBg.leadingAnchor),
            appScroll.trailingAnchor.constraint(equalTo: sidebarBg.trailingAnchor),
            appScroll.bottomAnchor.constraint(equalTo: sidebarBg.bottomAnchor, constant: -6),

            appEmptyLabel.centerXAnchor.constraint(equalTo: sidebarBg.centerXAnchor),
            appEmptyLabel.centerYAnchor.constraint(equalTo: sidebarBg.centerYAnchor),
            appEmptyLabel.widthAnchor.constraint(lessThanOrEqualTo: sidebarBg.widthAnchor, constant: -24),

            appLoadingSpinner.centerXAnchor.constraint(equalTo: sidebarBg.centerXAnchor),
            appLoadingSpinner.centerYAnchor.constraint(equalTo: sidebarBg.centerYAnchor),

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

            detailHeader.topAnchor.constraint(equalTo: detailArea.topAnchor),
            detailHeader.leadingAnchor.constraint(equalTo: detailArea.leadingAnchor),
            detailHeader.trailingAnchor.constraint(equalTo: detailArea.trailingAnchor),
            detailHeader.heightAnchor.constraint(equalToConstant: 68),

            detailIconView.leadingAnchor.constraint(equalTo: detailHeader.leadingAnchor, constant: 16),
            detailIconView.centerYAnchor.constraint(equalTo: detailHeader.centerYAnchor),
            detailIconView.widthAnchor.constraint(equalToConstant: 40),
            detailIconView.heightAnchor.constraint(equalToConstant: 40),

            detailTitleLabel.leadingAnchor.constraint(equalTo: detailIconView.trailingAnchor, constant: 12),
            detailTitleLabel.topAnchor.constraint(equalTo: detailHeader.topAnchor, constant: 10),

            detailRunningBadge.leadingAnchor.constraint(equalTo: detailTitleLabel.trailingAnchor, constant: 8),
            detailRunningBadge.centerYAnchor.constraint(equalTo: detailTitleLabel.centerYAnchor),
            detailRunningBadge.trailingAnchor.constraint(lessThanOrEqualTo: toggleAllButton.leadingAnchor, constant: -10),

            detailMetaLabel.leadingAnchor.constraint(equalTo: detailTitleLabel.leadingAnchor),
            detailMetaLabel.topAnchor.constraint(equalTo: detailTitleLabel.bottomAnchor, constant: 2),
            detailMetaLabel.trailingAnchor.constraint(lessThanOrEqualTo: toggleAllButton.leadingAnchor, constant: -10),

            detailSizeLabel.leadingAnchor.constraint(equalTo: detailTitleLabel.leadingAnchor),
            detailSizeLabel.topAnchor.constraint(equalTo: detailMetaLabel.bottomAnchor, constant: 2),
            detailSizeLabel.trailingAnchor.constraint(lessThanOrEqualTo: toggleAllButton.leadingAnchor, constant: -10),

            toggleAllButton.trailingAnchor.constraint(equalTo: detailHeader.trailingAnchor, constant: -14),
            toggleAllButton.centerYAnchor.constraint(equalTo: detailHeader.centerYAnchor),

            detailDivider.topAnchor.constraint(equalTo: detailHeader.bottomAnchor),
            detailDivider.leadingAnchor.constraint(equalTo: detailArea.leadingAnchor),
            detailDivider.trailingAnchor.constraint(equalTo: detailArea.trailingAnchor),
            detailDivider.heightAnchor.constraint(equalToConstant: 1),

            detailProgressBar.topAnchor.constraint(equalTo: detailHeader.bottomAnchor, constant: -2),
            detailProgressBar.leadingAnchor.constraint(equalTo: detailArea.leadingAnchor),
            detailProgressBar.trailingAnchor.constraint(equalTo: detailArea.trailingAnchor),
            detailProgressBar.heightAnchor.constraint(equalToConstant: 3),

            artifactScroll.topAnchor.constraint(equalTo: detailDivider.bottomAnchor),
            artifactScroll.leadingAnchor.constraint(equalTo: detailArea.leadingAnchor),
            artifactScroll.trailingAnchor.constraint(equalTo: detailArea.trailingAnchor),
            artifactScroll.bottomAnchor.constraint(equalTo: detailArea.bottomAnchor),

            artifactEmptyLabel.centerXAnchor.constraint(equalTo: artifactScroll.centerXAnchor),
            artifactEmptyLabel.centerYAnchor.constraint(equalTo: artifactScroll.centerYAnchor),
            artifactEmptyLabel.widthAnchor.constraint(lessThanOrEqualTo: artifactScroll.widthAnchor, constant: -48),

            artifactSpinner.centerXAnchor.constraint(equalTo: artifactScroll.centerXAnchor),
            artifactSpinner.centerYAnchor.constraint(equalTo: artifactScroll.centerYAnchor),

            bottomDivider.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomDivider.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomDivider.bottomAnchor.constraint(equalTo: footerView.topAnchor),
            bottomDivider.heightAnchor.constraint(equalToConstant: 1),

            footerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            footerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            footerView.bottomAnchor.constraint(equalTo: bottomAnchor),
            footerView.heightAnchor.constraint(equalToConstant: 56),

            footerSummaryLabel.leadingAnchor.constraint(equalTo: footerView.leadingAnchor, constant: 16),
            footerSummaryLabel.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),
            footerSummaryLabel.trailingAnchor.constraint(lessThanOrEqualTo: resetAppButton.leadingAnchor, constant: -12),

            resetAppButton.trailingAnchor.constraint(equalTo: resetInfoIcon.leadingAnchor, constant: -4),
            resetAppButton.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),

            resetInfoIcon.trailingAnchor.constraint(equalTo: permanentDeleteButton.leadingAnchor, constant: -12),
            resetInfoIcon.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),
            resetInfoIcon.widthAnchor.constraint(equalToConstant: 15),
            resetInfoIcon.heightAnchor.constraint(equalToConstant: 15),

            permanentDeleteButton.trailingAnchor.constraint(equalTo: uninstallTrashButton.leadingAnchor, constant: -10),
            permanentDeleteButton.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),

            uninstallTrashButton.trailingAnchor.constraint(equalTo: footerView.trailingAnchor, constant: -16),
            uninstallTrashButton.centerYAnchor.constraint(equalTo: footerView.centerYAnchor)
        ])

        refreshDetailAndFooter()
    }

    // MARK: - 公开生命周期接口

    func ensureLoaded() {
        if !hasLoadedOnce && !isLoadingApps {
            reloadApps()
        }
    }

    func cancelActiveTasks() {
        appListToken?.cancel()
        appListToken = nil
        artifactToken?.cancel()
        artifactToken = nil
        isLoadingApps = false
        isLoadingArtifacts = false
        appLoadingSpinner.stopAnimation(nil)
        appLoadingSpinner.isHidden = true
        artifactSpinner.stopAnimation(nil)
        artifactSpinner.isHidden = true
        if !isOperating {
            actionProgressBar.isHidden = true
        }
        detailProgressBar.isHidden = true
    }

    func refreshLocalizedStrings() {
        headerTitleLabel.stringValue = "应用卸载".localized
        refreshButton.title = "刷新".localized
        searchField.placeholderString = "搜索应用名称或 Bundle ID…".localized
        let resetTip = "保留应用本体，仅将该软件的偏好设置、缓存与应用数据移到废纸篓，使其恢复为刚安装时的初始状态（常用于修复应用闪退或配置异常；所有移除文件均可从废纸篓恢复）".localized
        resetAppButton.title = "重置应用".localized
        resetAppButton.toolTip = resetTip
        resetInfoIcon.toolTip = resetTip
        permanentDeleteButton.title = "彻底删除…".localized
        uninstallTrashButton.title = "移到废纸篓卸载".localized
        updateFilterAndSortBars()
        refreshHeaderSubtitle()
        refreshDetailAndFooter()
    }

    // MARK: - 数据加载与筛选排序

    private func reloadApps() {
        guard !isOperating else { return }
        appListToken?.cancel()
        artifactToken?.cancel()
        let token = CleanerCancellationToken()
        appListToken = token
        isLoadingApps = true
        refreshButton.isEnabled = false
        appLoadingSpinner.isHidden = false
        appLoadingSpinner.startAnimation(nil)
        appEmptyLabel.isHidden = true
        actionProgressBar.isHidden = false
        actionProgressBar.doubleValue = 0.05
        headerSubtitleLabel.stringValue = "正在扫描已安装的第三方应用…".localized

        AppUninstallerEngine.shared.scanInstalledApps(
            token: token,
            onProgress: { [weak self] frac, completed, total, currentName in
                guard let self, self.appListToken === token else { return }
                self.actionProgressBar.doubleValue = max(0.05, min(1.0, frac))
                if total > 0 && !currentName.isEmpty {
                    self.headerSubtitleLabel.stringValue = String(
                        format: "正在扫描第三方应用 (%d/%d)：%@".localized,
                        completed,
                        total,
                        currentName
                    )
                }
            },
            onComplete: { [weak self] entries in
                guard let self, self.appListToken === token else { return }
                self.isLoadingApps = false
                self.hasLoadedOnce = true
                self.refreshButton.isEnabled = true
                self.appLoadingSpinner.stopAnimation(nil)
                self.appLoadingSpinner.isHidden = true
                if !self.isOperating {
                    self.actionProgressBar.doubleValue = 1.0
                    self.actionProgressBar.isHidden = true
                }
                self.allApps = entries
                self.applyFilterAndSort(preserveSelection: true)
            }
        )
    }

    private func applyFilterAndSort(preserveSelection: Bool) {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var list = allApps.filter { app in
            if onlyUnused90 && !app.isUnused90Days { return false }
            if !query.isEmpty {
                return app.name.lowercased().contains(query) || app.bundleID.lowercased().contains(query)
            }
            return true
        }

        switch sortMode {
        case .bySize:
            list.sort { $0.totalSize > $1.totalSize }
        case .byName:
            list.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .byIdle:
            list.sort { ($0.daysUnused ?? -1) > ($1.daysUnused ?? -1) }
        }

        filteredApps = list
        updateFilterAndSortBars()
        refreshHeaderSubtitle()
        appTable.reloadData()

        if filteredApps.isEmpty {
            appEmptyLabel.stringValue = isLoadingApps ? "" : "没有匹配的第三方应用".localized
            appEmptyLabel.isHidden = isLoadingApps
            selectedAppID = nil
            refreshDetailAndFooter()
            return
        }
        appEmptyLabel.isHidden = true

        if preserveSelection, let sid = selectedAppID, let idx = filteredApps.firstIndex(where: { $0.id == sid }) {
            appTable.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
        } else {
            selectedAppID = filteredApps[0].id
            appTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            loadArtifactsForSelectedAppIfNeeded()
        }
        refreshDetailAndFooter()
    }

    private func updateFilterAndSortBars() {
        let unusedCount = allApps.filter(\.isUnused90Days).count
        let filterOpts: [CleanerFilterBarView.FilterOption] = [
            .init(id: "all", title: "全部应用".localized, count: allApps.count, accent: .controlAccentColor, toolTip: nil),
            .init(id: "unused90", title: "超 90 天未用".localized, count: unusedCount, accent: .systemIndigo, toolTip: nil)
        ]
        filterBar.update(options: filterOpts, selectedID: onlyUnused90 ? "unused90" : "all")

        let sortOpts: [CleanerFilterBarView.FilterOption] = [
            .init(id: "size", title: "按体积".localized, count: nil, accent: .controlAccentColor, toolTip: nil),
            .init(id: "name", title: "按名称".localized, count: nil, accent: .controlAccentColor, toolTip: nil),
            .init(id: "idle", title: "按闲置".localized, count: nil, accent: .controlAccentColor, toolTip: nil)
        ]
        let selSortID: String
        switch sortMode {
        case .bySize: selSortID = "size"
        case .byName: selSortID = "name"
        case .byIdle: selSortID = "idle"
        }
        sortBar.update(options: sortOpts, selectedID: selSortID)
    }

    private func refreshHeaderSubtitle() {
        let totalBytes = allApps.reduce(Int64(0)) { $0 + max(0, $1.appSize) }
        if allApps.isEmpty {
            headerSubtitleLabel.stringValue = isLoadingApps ? "正在扫描已安装的第三方应用…".localized : "未发现第三方独立应用".localized
        } else {
            headerSubtitleLabel.stringValue = String(format: "共 %d 款第三方应用 · 本体合计 %@".localized, allApps.count, Format.bytes(totalBytes))
        }
    }

    private func selectedAppIndexInAll() -> Int? {
        guard let sid = selectedAppID else { return nil }
        return allApps.firstIndex(where: { $0.id == sid })
    }

    private func loadArtifactsForSelectedAppIfNeeded() {
        guard let idx = selectedAppIndexInAll() else { return }
        if allApps[idx].artifacts != nil {
            refreshDetailAndFooter()
            return
        }
        let targetApp = allApps[idx]
        artifactToken?.cancel()
        let token = CleanerCancellationToken()
        artifactToken = token
        isLoadingArtifacts = true
        artifactRows = []
        artifactTable.reloadData()
        artifactEmptyLabel.isHidden = true
        artifactSpinner.isHidden = false
        artifactSpinner.startAnimation(nil)
        detailProgressBar.isHidden = false
        detailProgressBar.doubleValue = 0.1
        refreshDetailAndFooter()

        AppUninstallerEngine.shared.scanArtifacts(
            for: targetApp,
            token: token,
            onProgress: { [weak self] frac, _ in
                guard let self, self.artifactToken === token else { return }
                self.detailProgressBar.doubleValue = max(0.1, min(1.0, frac))
            },
            onComplete: { [weak self] items in
                guard let self, self.artifactToken === token else { return }
                self.isLoadingArtifacts = false
                self.artifactSpinner.stopAnimation(nil)
                self.artifactSpinner.isHidden = true
                self.detailProgressBar.doubleValue = 1.0
                self.detailProgressBar.isHidden = true
                if let curIdx = self.allApps.firstIndex(where: { $0.id == targetApp.id }) {
                    self.allApps[curIdx].artifacts = items
                }
                if let fIdx = self.filteredApps.firstIndex(where: { $0.id == targetApp.id }) {
                    self.filteredApps[fIdx].artifacts = items
                    self.appTable.reloadData(forRowIndexes: IndexSet(integer: fIdx), columnIndexes: IndexSet(integer: 0))
                }
                self.refreshDetailAndFooter()
            }
        )
    }

    private func rebuildArtifactRows(for app: InstalledAppEntry) {
        artifactRows.removeAll(keepingCapacity: true)
        guard let artifacts = app.artifacts else { return }
        for kind in AppArtifactKind.allCases {
            var indices: [Int] = []
            var sum: Int64 = 0
            for (i, item) in artifacts.enumerated() where item.kind == kind {
                indices.append(i)
                sum += max(0, item.size)
            }
            guard !indices.isEmpty else { continue }
            artifactRows.append(.header(kind, indices, sum))
            for i in indices {
                artifactRows.append(.item(i))
            }
        }
    }

    private func refreshDetailAndFooter() {
        guard let idx = selectedAppIndexInAll() else {
            detailIconView.image = nil
            detailTitleLabel.stringValue = ""
            detailRunningBadge.isHidden = true
            detailMetaLabel.stringValue = ""
            detailSizeLabel.stringValue = ""
            toggleAllButton.isHidden = true
            artifactRows = []
            artifactTable.reloadData()
            artifactEmptyLabel.stringValue = hasLoadedOnce ? "请在左侧选择一款应用".localized : ""
            artifactEmptyLabel.isHidden = !hasLoadedOnce
            footerSummaryLabel.stringValue = ""
            resetAppButton.isEnabled = false
            permanentDeleteButton.isEnabled = false
            uninstallTrashButton.isEnabled = false
            return
        }

        let app = allApps[idx]
        detailIconView.image = CleanerIconCache.appIcon(forPath: app.url.path)
        detailTitleLabel.stringValue = app.version.isEmpty ? app.name : "\(app.name)  v\(app.version)"
        if app.isRunning {
            detailRunningBadge.isHidden = false
            detailRunningBadge.configure(text: "运行中".localized, color: .systemGreen)
        } else {
            detailRunningBadge.isHidden = true
        }
        let abbrevPath = (app.url.path as NSString).abbreviatingWithTildeInPath
        detailMetaLabel.stringValue = app.bundleID.isEmpty ? abbrevPath : "\(app.bundleID) · \(abbrevPath)"

        if let artifacts = app.artifacts {
            let assocSize = app.associatedTotalSize
            detailSizeLabel.stringValue = String(format: "本体 %@ + 关联数据 %@（共 %@）".localized, Format.bytes(app.appSize), Format.bytes(assocSize), Format.bytes(app.totalSize))
            rebuildArtifactRows(for: app)
            artifactTable.reloadData()
            artifactEmptyLabel.isHidden = !artifacts.isEmpty

            let selectable = artifacts.filter { !$0.requiresAdmin }
            let selected = selectable.filter(\.isSelected)
            let selBytes = selected.reduce(Int64(0)) { $0 + max(0, $1.size) }
            let resettable = selectable.filter { $0.kind != .appBundle }

            toggleAllButton.isHidden = selectable.isEmpty
            let allChecked = !selectable.isEmpty && selected.count == selectable.count
            toggleAllButton.title = allChecked ? "取消全选".localized : "全选".localized

            if selected.isEmpty {
                footerSummaryLabel.stringValue = "请勾选要卸载或清理的项目".localized
            } else {
                footerSummaryLabel.stringValue = String(format: "已选 %d 项 · 共 %@".localized, selected.count, Format.bytes(selBytes))
            }

            let canOperate = !isOperating && !isLoadingArtifacts
            uninstallTrashButton.isEnabled = canOperate && !selected.isEmpty
            permanentDeleteButton.isEnabled = canOperate && !selected.isEmpty
            resetAppButton.isEnabled = canOperate && !resettable.isEmpty
        } else {
            detailSizeLabel.stringValue = isLoadingArtifacts ? "正在分析关联数据与缓存…".localized : ""
            toggleAllButton.isHidden = true
            artifactRows = []
            artifactTable.reloadData()
            artifactEmptyLabel.isHidden = true
            footerSummaryLabel.stringValue = "正在扫描关联数据…".localized
            resetAppButton.isEnabled = false
            permanentDeleteButton.isEnabled = false
            uninstallTrashButton.isEnabled = false
        }
    }

    // MARK: - 勾选与卸载/重置动作

    private func toggleAllArtifacts() {
        guard let idx = selectedAppIndexInAll(), var artifacts = allApps[idx].artifacts else { return }
        let selectable = artifacts.filter { !$0.requiresAdmin }
        let targetState = !selectable.allSatisfy(\.isSelected)
        for i in artifacts.indices where !artifacts[i].requiresAdmin {
            artifacts[i].isSelected = targetState
        }
        allApps[idx].artifacts = artifacts
        refreshDetailAndFooter()
    }

    private func resetAppClicked() {
        guard let idx = selectedAppIndexInAll(),
              let artifacts = allApps[idx].artifacts else { return }
        let app = allApps[idx]
        let resetTargets = artifacts.filter { $0.kind != .appBundle && !$0.requiresAdmin }
        guard !resetTargets.isEmpty else { return }
        let resetBytes = resetTargets.reduce(Int64(0)) { $0 + max(0, $1.size) }
        guard let win = hostWindowProvider?() ?? window else { return }

        // 第一次确认：明确提示重置应用的风险与影响
        let riskAlert = NSAlert()
        riskAlert.messageText = String(format: "确定要重置「%@」吗？请先确认风险".localized, app.name)
        riskAlert.informativeText = "重置操作会保留应用本体，但会移除该软件的本地配置与数据，可能带来以下影响：\n• 账号退出登录，需重新验证或重新激活授权\n• 个性化偏好设置、快捷键与本地配置恢复默认\n• 保存在 Application Support / Containers 中的本地数据（如聊天记录、离线笔记、本地数据库等）将被移除；若未开启云同步，请先手动备份\n\n所有移除项均会先移入废纸篓（不直接彻底删除），但手动逐项还原较繁琐。".localized
        riskAlert.alertStyle = .warning
        riskAlert.addButton(withTitle: "已知晓风险，继续…".localized)
        riskAlert.addButton(withTitle: "取消".localized)

        riskAlert.beginSheetModal(for: win) { [weak self] resp in
            guard let self, resp == .alertFirstButtonReturn else { return }
            DispatchQueue.main.async {
                guard let hostWin = self.hostWindowProvider?() ?? self.window else { return }
                // 第二次最终确认：展示具体移除项数量与总体积
                let finalAlert = NSAlert()
                finalAlert.messageText = String(format: "最终确认：立即重置「%@」？".localized, app.name)
                var finalInfo = String(format: "将保留「%@.app」本体，把其余 %d 项配置、缓存与应用数据（共 %@）安全移到废纸篓。".localized, app.name, resetTargets.count, Format.bytes(resetBytes))
                if app.isRunning {
                    finalInfo = String(format: "「%@」当前正在运行中，执行前将先尝试退出它。\n\n".localized, app.name) + finalInfo
                }
                finalAlert.informativeText = finalInfo
                finalAlert.alertStyle = .critical
                let confirmBtn = finalAlert.addButton(withTitle: app.isRunning ? "先退出并确认重置".localized : "确认重置".localized)
                confirmBtn.hasDestructiveAction = true
                finalAlert.addButton(withTitle: "取消".localized)
                finalAlert.beginSheetModal(for: hostWin) { [weak self] finalResp in
                    if finalResp == .alertFirstButtonReturn {
                        self?.performOperation(app: app, items: resetTargets, mode: .trash, isReset: true)
                    }
                }
            }
        }
    }

    private func uninstallClicked(mode: CleanerDeleteMode) {
        guard let idx = selectedAppIndexInAll(),
              let artifacts = allApps[idx].artifacts else { return }
        let app = allApps[idx]
        let targets = artifacts.filter { $0.isSelected && !$0.requiresAdmin }
        guard !targets.isEmpty else { return }
        let totalBytes = targets.reduce(Int64(0)) { $0 + max(0, $1.size) }
        let includesAppBundle = targets.contains { $0.kind == .appBundle }

        let alert = NSAlert()
        if mode == .permanent {
            alert.messageText = String(format: "确定要彻底删除「%@」的 %d 个项目吗？".localized, app.name, targets.count)
            alert.alertStyle = .critical
            var info = String(format: "将直接释放约 %@ 空间，绕过废纸篓且无法撤销。".localized, Format.bytes(totalBytes))
            if app.isRunning {
                info = String(format: "「%@」正在运行中，执行前将先尝试退出。\n\n".localized, app.name) + info
            }
            alert.informativeText = info
            let delBtn = alert.addButton(withTitle: app.isRunning ? "先退出并彻底删除".localized : "彻底删除".localized)
            delBtn.hasDestructiveAction = true
            alert.addButton(withTitle: "取消".localized)
        } else {
            alert.messageText = includesAppBundle
                ? String(format: "确定要卸载「%@」吗？".localized, app.name)
                : String(format: "确认清理「%@」所选的 %d 个残留项目？".localized, app.name, targets.count)
            alert.alertStyle = app.isRunning ? .warning : .informational
            var info = String(format: "将把共 %@ 的项目安全移到废纸篓（随时可从废纸篓恢复）。".localized, Format.bytes(totalBytes))
            if app.isRunning {
                info = String(format: "「%@」正在运行中，卸载前将先尝试退出它。\n\n".localized, app.name) + info
            }
            alert.informativeText = info
            alert.addButton(withTitle: app.isRunning ? "先退出并卸载".localized : "移到废纸篓卸载".localized)
            alert.addButton(withTitle: "取消".localized)
        }

        if let win = hostWindowProvider?() ?? window {
            alert.beginSheetModal(for: win) { [weak self] resp in
                if resp == .alertFirstButtonReturn {
                    self?.performOperation(app: app, items: targets, mode: mode, isReset: false)
                }
            }
        }
    }

    private func performOperation(app: InstalledAppEntry, items: [AppArtifactItem], mode: CleanerDeleteMode, isReset: Bool) {
        isOperating = true
        actionProgressBar.isHidden = false
        actionProgressBar.doubleValue = 0.08
        refreshButton.isEnabled = false
        resetAppButton.isEnabled = false
        permanentDeleteButton.isEnabled = false
        uninstallTrashButton.isEnabled = false
        footerSummaryLabel.stringValue = isReset ? "正在重置应用…".localized : "正在卸载清理…".localized

        let onProgress: (Double, String) -> Void = { [weak self] frac, name in
            guard let self else { return }
            self.actionProgressBar.doubleValue = max(0.08, frac)
            if !name.isEmpty {
                self.footerSummaryLabel.stringValue = name
            }
        }

        let onComplete: (CleanerExecutionSummary) -> Void = { [weak self] summary in
            guard let self else { return }
            self.isOperating = false
            self.actionProgressBar.isHidden = true
            self.refreshButton.isEnabled = true

            let appRemoved = !FileManager.default.fileExists(atPath: app.url.path)
            if appRemoved {
                self.allApps.removeAll { $0.id == app.id }
                self.selectedAppID = nil
                self.applyFilterAndSort(preserveSelection: false)
            } else if let curIdx = self.allApps.firstIndex(where: { $0.id == app.id }) {
                self.allApps[curIdx].isRunning = NSWorkspace.shared.runningApplications.contains {
                    $0.bundleURL?.standardizedFileURL.path == app.url.standardizedFileURL.path || (!app.bundleID.isEmpty && $0.bundleIdentifier == app.bundleID)
                }
                self.allApps[curIdx].artifacts = nil
                self.loadArtifactsForSelectedAppIfNeeded()
            }

            let title = isReset
                ? String(format: "已重置「%@」（移入废纸篓 %@）".localized, app.name, Format.bytes(summary.freedBytes))
                : String(format: "已清理 %d 项（释放 %@）".localized, summary.deletedCount, Format.bytes(summary.freedBytes))
            self.footerSummaryLabel.stringValue = title

            if summary.failedCount > 0 {
                let alert = NSAlert()
                alert.messageText = String(format: "清理完成，%d 项因受系统保护或正在使用未移除".localized, summary.failedCount)
                alert.informativeText = summary.failedSamples.joined(separator: "\n")
                alert.alertStyle = .informational
                alert.addButton(withTitle: "好".localized)
                if let win = self.hostWindowProvider?() ?? self.window {
                    alert.beginSheetModal(for: win, completionHandler: nil)
                }
            }
        }

        if isReset {
            AppUninstallerEngine.shared.executeReset(
                app: app,
                artifacts: app.artifacts ?? items,
                quitIfRunning: app.isRunning,
                onProgress: onProgress,
                onComplete: onComplete
            )
        } else {
            AppUninstallerEngine.shared.executeUninstall(
                app: app,
                items: items,
                mode: mode,
                quitIfRunning: app.isRunning,
                onProgress: onProgress,
                onComplete: onComplete
            )
        }
    }

    // MARK: - NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === appTable {
            return filteredApps.count
        }
        return artifactRows.count
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if tableView === appTable { return 48 }
        guard artifactRows.indices.contains(row) else { return 46 }
        switch artifactRows[row] {
        case .header: return 32
        case .item:   return 46
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if tableView === appTable { return true }
        guard artifactRows.indices.contains(row) else { return false }
        if case .item = artifactRows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === appTable {
            guard filteredApps.indices.contains(row) else { return nil }
            let id = NSUserInterfaceItemIdentifier("AppRowCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? AppRowCellView)
                ?? AppRowCellView(identifier: id)
            cell.configure(app: filteredApps[row])
            return cell
        }

        guard artifactRows.indices.contains(row),
              let appIdx = selectedAppIndexInAll(),
              let artifacts = allApps[appIdx].artifacts else { return nil }

        switch artifactRows[row] {
        case let .header(kind, indices, totalSize):
            let id = NSUserInterfaceItemIdentifier("AppArtifactHeaderCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? CleanerSectionHeaderCell)
                ?? CleanerSectionHeaderCell(identifier: id)
            let selectableIndices = indices.filter { !artifacts[$0].requiresAdmin }
            let allChecked = !selectableIndices.isEmpty && selectableIndices.allSatisfy { artifacts[$0].isSelected }
            cell.configure(
                title: String(format: "%@（%d 项）".localized, kind.title, indices.count),
                trailingText: Format.bytes(totalSize),
                symbolName: kind.symbolName,
                accentColor: kind.accentColor,
                actionTitle: allChecked ? "取消本组".localized : "全选本组".localized,
                onAction: { [weak self] in
                    guard let self, let curIdx = self.selectedAppIndexInAll(), var list = self.allApps[curIdx].artifacts else { return }
                    let targetState = !allChecked
                    for i in selectableIndices where list.indices.contains(i) {
                        list[i].isSelected = targetState
                    }
                    self.allApps[curIdx].artifacts = list
                    self.refreshDetailAndFooter()
                }
            )
            return cell

        case let .item(itemIdx):
            guard artifacts.indices.contains(itemIdx) else { return nil }
            let id = NSUserInterfaceItemIdentifier("AppArtifactRowCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? ArtifactRowCellView)
                ?? ArtifactRowCellView(identifier: id)
            let item = artifacts[itemIdx]
            cell.configure(item: item)
            cell.onToggleCheck = { [weak self] checked in
                guard let self,
                      let curIdx = self.selectedAppIndexInAll(),
                      self.allApps[curIdx].artifacts?.indices.contains(itemIdx) == true else { return }
                self.allApps[curIdx].artifacts?[itemIdx].isSelected = checked
                self.refreshDetailAndFooter()
            }
            cell.onLocate = { [weak self] in
                self?.onLocateInMaple?(item.url)
            }
            return cell
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard notification.object as AnyObject === appTable else { return }
        let row = appTable.selectedRow
        guard filteredApps.indices.contains(row) else { return }
        let nextID = filteredApps[row].id
        guard nextID != selectedAppID else { return }
        selectedAppID = nextID
        loadArtifactsForSelectedAppIfNeeded()
    }
}
