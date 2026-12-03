import AppKit

/// 分栏列表行视图：仿访达四边圆角高亮。
/// - 左右内缩 (5pt)，避免紧贴分栏边界
/// - 单项选中：四角全圆角 (radius 5.5)
/// - 连续多选：首行顶角圆角、末行底角圆角、中间行无缝平滑拼接
class ColumnTableRowView: NSTableRowView {

    override var isSelected: Bool {
        didSet {
            needsDisplay = true
        }
    }

    override var isEmphasized: Bool {
        didSet {
            needsDisplay = true
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        needsDisplay = true
    }

    override func drawBackground(in dirtyRect: NSRect) {
        let baseColor = NSColor.controlBackgroundColor
        guard AppSettings.showZebraStripes else {
            baseColor.setFill()
            bounds.fill()
            return
        }

        var candidateView: NSView? = superview
        var table: NSTableView?
        while let v = candidateView {
            if let t = v as? NSTableView {
                table = t
                break
            }
            candidateView = v.superview
        }
        guard let table else {
            baseColor.setFill()
            bounds.fill()
            return
        }

        let row = table.row(for: self)
        guard row >= 0 else {
            baseColor.setFill()
            bounds.fill()
            return
        }

        let stripeColor = NSColor.alternatingContentBackgroundColors.count > 1
            ? NSColor.alternatingContentBackgroundColors[1]
            : (baseColor.blended(withFraction: 0.04, of: .labelColor) ?? baseColor)
        let color = (row % 2 == 1) ? stripeColor : baseColor
        color.setFill()
        bounds.fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard isSelected else { return }

        let horizontalInset: CGFloat = 5.0
        let cornerRadius: CGFloat = 5.5

        guard let table = superview as? NSTableView else {
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: horizontalInset, dy: 0),
                                    xRadius: cornerRadius, yRadius: cornerRadius)
            let color = isEmphasized ? NSColor.selectedContentBackgroundColor : NSColor.unemphasizedSelectedContentBackgroundColor
            color.setFill()
            path.fill()
            return
        }

        let row = table.row(for: self)
        guard row >= 0 else { return }

        let prevSelected = row > 0 && table.isRowSelected(row - 1)
        let nextSelected = row < table.numberOfRows - 1 && table.isRowSelected(row + 1)

        let topY: CGFloat = prevSelected ? -0.5 : 0
        let bottomY: CGFloat = nextSelected ? bounds.height + 0.5 : bounds.height

        let visibleWidth: CGFloat
        if let clip = table.enclosingScrollView?.contentView, clip.bounds.width > 0 {
            visibleWidth = clip.bounds.width
        } else if table.visibleRect.width > 0 {
            visibleWidth = table.visibleRect.width
        } else {
            visibleWidth = bounds.width
        }
        let effectiveWidth = min(bounds.width, visibleWidth)

        let rect = NSRect(x: horizontalInset,
                          y: topY,
                          width: max(0, effectiveWidth - horizontalInset * 2),
                          height: max(0, bottomY - topY))

        let path = ColumnTableRowView.selectionPath(rect: rect,
                                                    roundTop: !prevSelected,
                                                    roundBottom: !nextSelected,
                                                    radius: cornerRadius)

        let color = isEmphasized ? NSColor.selectedContentBackgroundColor : NSColor.unemphasizedSelectedContentBackgroundColor
        color.setFill()
        path.fill()
    }

    static func selectionPath(rect: NSRect, roundTop: Bool, roundBottom: Bool, radius: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        let minX = rect.minX
        let maxX = rect.maxX
        let minY = rect.minY
        let maxY = rect.maxY
        let r = min(radius, rect.width / 2, rect.height / 2)

        path.move(to: NSPoint(x: minX + (roundTop ? r : 0), y: minY))

        if roundTop {
            path.line(to: NSPoint(x: maxX - r, y: minY))
            path.appendArc(from: NSPoint(x: maxX, y: minY), to: NSPoint(x: maxX, y: minY + r), radius: r)
        } else {
            path.line(to: NSPoint(x: maxX, y: minY))
        }

        if roundBottom {
            path.line(to: NSPoint(x: maxX, y: maxY - r))
            path.appendArc(from: NSPoint(x: maxX, y: maxY), to: NSPoint(x: maxX - r, y: maxY), radius: r)
        } else {
            path.line(to: NSPoint(x: maxX, y: maxY))
        }

        if roundBottom {
            path.line(to: NSPoint(x: minX + r, y: maxY))
            path.appendArc(from: NSPoint(x: minX, y: maxY), to: NSPoint(x: minX, y: maxY - r), radius: r)
        } else {
            path.line(to: NSPoint(x: minX, y: maxY))
        }

        if roundTop {
            path.line(to: NSPoint(x: minX, y: minY + r))
            path.appendArc(from: NSPoint(x: minX, y: minY), to: NSPoint(x: minX + r, y: minY), radius: r)
        } else {
            path.line(to: NSPoint(x: minX, y: minY))
        }

        path.close()
        return path
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// 分组标题行视图：完全独立于斑马线，始终使用统一纯色底色与顶部细腻分隔线
final class GroupTableRowView: NSTableRowView {
    var isFirstGroup: Bool = false
    override var isFlipped: Bool { true }

    override func drawBackground(in dirtyRect: NSRect) {
        Theme.paneBackground.setFill()
        bounds.fill()

        if !isFirstGroup {
            Theme.hairline.setFill()
            NSRect(x: 10, y: 0, width: bounds.width - 20, height: 1).fill()
        }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        // 分组标题行不可选中
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// 列表文件行视图：支持组内独立斑马线交替底色与四边拉满高亮（树形/列表视图四边拉满无圆角，圆角仅保留给分栏视图）
final class FileListRowView: ColumnTableRowView {

    override func drawSelection(in dirtyRect: NSRect) {
        guard isSelected else { return }
        let color = isEmphasized ? NSColor.selectedContentBackgroundColor : NSColor.unemphasizedSelectedContentBackgroundColor
        color.setFill()
        bounds.fill()
    }

    override func drawBackground(in dirtyRect: NSRect) {
        let baseColor = NSColor.controlBackgroundColor
        guard AppSettings.showZebraStripes else {
            baseColor.setFill()
            bounds.fill()
            return
        }

        var candidateView: NSView? = superview
        var table: NSOutlineView?
        while let v = candidateView {
            if let t = v as? NSOutlineView {
                table = t
                break
            }
            candidateView = v.superview
        }
        guard let table else {
            baseColor.setFill()
            bounds.fill()
            return
        }
        let row = table.row(for: self)
        guard row >= 0 else {
            baseColor.setFill()
            bounds.fill()
            return
        }

        let fileIndexWithinGroup: Int
        if let listOwner = table.dataSource as? FileListView, !listOwner.hasGroupHeaders {
            fileIndexWithinGroup = row
        } else {
            var idx = 0
            for r in (0..<row).reversed() {
                if let item = table.item(atRow: r), item is FileListView.GroupNode {
                    break
                }
                idx += 1
            }
            fileIndexWithinGroup = idx
        }

        let stripeColor = NSColor.alternatingContentBackgroundColors.count > 1
            ? NSColor.alternatingContentBackgroundColors[1]
            : (baseColor.blended(withFraction: 0.04, of: .labelColor) ?? baseColor)
        let color = (fileIndexWithinGroup % 2 == 1) ? stripeColor : baseColor
        color.setFill()
        bounds.fill()
    }
}
