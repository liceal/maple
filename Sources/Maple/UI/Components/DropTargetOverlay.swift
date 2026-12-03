import AppKit

/// 三种文件视图（图标 / 列表 / 分栏）统一的拖入高亮视觉规范（单一数据源）：
/// 使用与 macOS 访达 / NSTableView 一致的柔和浅蓝强调色边框，确保三视图视觉 100% 统一。
enum DropHighlightStyle {
    static let borderWidth: CGFloat = 2.0
    static let containerCornerRadius: CGFloat = 4.0
    static let itemCornerRadius: CGFloat = 6.0

    static func accentBorderCGColor(for appearance: NSAppearance) -> CGColor {
        var result: CGColor = NSColor.controlAccentColor.withAlphaComponent(0.55).cgColor
        appearance.performAsCurrentDrawingAppearance {
            result = NSColor.controlAccentColor.withAlphaComponent(0.55).cgColor
        }
        return result
    }

    static func applyItemHighlight(to view: NSView) {
        view.wantsLayer = true
        view.layer?.cornerRadius = itemCornerRadius
        view.layer?.borderWidth = borderWidth
        view.layer?.borderColor = accentBorderCGColor(for: view.effectiveAppearance)
    }

    static func clearItemHighlight(from view: NSView) {
        view.layer?.borderWidth = 0
        view.layer?.borderColor = nil
        view.layer?.cornerRadius = 0
    }
}

/// 统一的文件拖入边缘高亮层：供图标视图、列表视图、分栏列及空白画布共用，点击与拖拽事件完全穿透。
final class DropTargetOverlay: NSView {

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.borderWidth = DropHighlightStyle.borderWidth
        layer?.cornerRadius = DropHighlightStyle.containerCornerRadius
        layer?.backgroundColor = nil
        updateAppearanceColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearanceColors()
    }

    private func updateAppearanceColors() {
        layer?.borderColor = DropHighlightStyle.accentBorderCGColor(for: effectiveAppearance)
        layer?.backgroundColor = nil
    }
}
