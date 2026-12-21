import AppKit

/// 通用交互式无框图标/文字按钮基类：
/// 统一托管悬停追踪（`NSTrackingArea`）、按住松开事件循环、手型光标与浅蓝悬停 / 深蓝按下配色，
/// 供主列表定位按钮、文件夹大小刷新按钮与空间清理定位按钮复用，避免重复事件追踪代码。
class InteractiveTintButton: NSButton {
    private var tracking: NSTrackingArea?
    private(set) var isHovered = false {
        didSet {
            guard oldValue != isHovered else { return }
            handleInteractionStateChanged()
        }
    }
    private(set) var isPressed = false {
        didSet {
            guard oldValue != isPressed else { return }
            handleInteractionStateChanged()
        }
    }
    var isEmphasizedRow = false {
        didSet {
            guard oldValue != isEmphasizedRow else { return }
            handleInteractionStateChanged()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        handleInteractionStateChanged()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func handleInteractionStateChanged() {}

    func resolvedInteractiveColor(normalEmphasizedAlpha: CGFloat) -> NSColor {
        if isPressed {
            return isEmphasizedRow
                ? NSColor(srgbRed: 0.08, green: 0.25, blue: 0.58, alpha: 1.0)
                : NSColor(srgbRed: 0.0, green: 0.36, blue: 0.82, alpha: 1.0)
        } else if isHovered {
            return isEmphasizedRow
                ? NSColor(srgbRed: 0.72, green: 0.89, blue: 1.0, alpha: 1.0)
                : NSColor.systemBlue.withAlphaComponent(0.9)
        } else {
            return isEmphasizedRow
                ? NSColor.white.withAlphaComponent(normalEmphasizedAlpha)
                : .secondaryLabelColor
        }
    }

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

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        NSCursor.pointingHand.set()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        defer { isPressed = false }
        guard let window else { return }
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let inside = bounds.contains(convert(next.locationInWindow, from: nil))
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
}
