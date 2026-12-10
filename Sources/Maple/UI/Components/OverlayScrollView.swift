import AppKit
import QuartzCore

/// 极简悬浮滚动条组件（对齐 macOS 访达视觉与 120Hz 原生滚动性能）：
/// - 内容区（`.content`，白底）：浅色静置 `#CECECE` / 悬停拖拽 `#909090`；深色 `#555555` / `#8A8A8A`；
/// - 侧栏与灰底窗面（`.sidebar`，毛玻璃/窗口底色）：浅色静置 `#B2B2B2` / 悬停拖拽 `#7F7F7E`；深色 `#666666` / `#9A9A9A`；
/// - 滚动热路径（`doubleValue` / `knobProportion`）仅做 O(1) 图层几何更新，零定时器、零每帧动画分配。
final class OverlayScroller: NSScroller {

    enum Tone {
        /// 白色内容区（文件列表、图标、分栏、画廊等）
        case content
        /// 侧边栏、毛玻璃与浅灰系统弹窗底面
        case sidebar
    }

    private static let contentLightIdle = NSColor(srgbRed: 0xCE / 255.0, green: 0xCE / 255.0, blue: 0xCE / 255.0, alpha: 1.0).cgColor
    private static let contentLightActive = NSColor(srgbRed: 0x90 / 255.0, green: 0x90 / 255.0, blue: 0x90 / 255.0, alpha: 1.0).cgColor
    private static let contentDarkIdle = NSColor(srgbRed: 0x55 / 255.0, green: 0x55 / 255.0, blue: 0x55 / 255.0, alpha: 1.0).cgColor
    private static let contentDarkActive = NSColor(srgbRed: 0x8A / 255.0, green: 0x8A / 255.0, blue: 0x8A / 255.0, alpha: 1.0).cgColor

    private static let sidebarLightIdle = NSColor(srgbRed: 0x9D / 255.0, green: 0x9D / 255.0, blue: 0x9C / 255.0, alpha: 1.0).cgColor
    private static let sidebarLightActive = NSColor(srgbRed: 0x69 / 255.0, green: 0x69 / 255.0, blue: 0x69 / 255.0, alpha: 1.0).cgColor
    private static let sidebarDarkIdle = NSColor(srgbRed: 0x66 / 255.0, green: 0x66 / 255.0, blue: 0x66 / 255.0, alpha: 1.0).cgColor
    private static let sidebarDarkActive = NSColor(srgbRed: 0x9A / 255.0, green: 0x9A / 255.0, blue: 0x9A / 255.0, alpha: 1.0).cgColor

    private static let knobThickness: CGFloat = 6.0
    private static let edgeInset: CGFloat = 3.0

    var tone: Tone = .content {
        didSet {
            guard oldValue != tone else { return }
            updateColors(animated: false)
        }
    }

    private let customKnob = CALayer()
    private var trackingArea: NSTrackingArea?

    private var isHovered = false {
        didSet {
            guard oldValue != isHovered else { return }
            updateColors(animated: true)
        }
    }

    private var isDragging = false {
        didSet {
            guard oldValue != isDragging else { return }
            updateColors(animated: false)
        }
    }

    override var alphaValue: CGFloat {
        get { super.alphaValue }
        set { super.alphaValue = canScroll ? 1.0 : 0.0 }
    }

    override class var isCompatibleWithOverlayScrollers: Bool { true }

    convenience init(tone: Tone) {
        self.init(frame: .zero)
        self.tone = tone
        updateColors(animated: false)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        alphaValue = 1.0

        customKnob.cornerRadius = Self.knobThickness / 2
        layer?.addSublayer(customKnob)
        updateColors(animated: false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors(animated: false)
    }

    private var isDarkAppearance: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private func updateColors(animated: Bool) {
        let active = isHovered || isDragging
        let knobColor: CGColor
        switch (tone, isDarkAppearance) {
        case (.content, false):
            knobColor = active ? Self.contentLightActive : Self.contentLightIdle
        case (.content, true):
            knobColor = active ? Self.contentDarkActive : Self.contentDarkIdle
        case (.sidebar, false):
            knobColor = active ? Self.sidebarLightActive : Self.sidebarLightIdle
        case (.sidebar, true):
            knobColor = active ? Self.sidebarDarkActive : Self.sidebarDarkIdle
        }

        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        if animated {
            CATransaction.setAnimationDuration(0.14)
        }
        customKnob.backgroundColor = knobColor
        CATransaction.commit()
    }

    override var floatValue: Float {
        didSet { updateKnobGeometry() }
    }

    override var doubleValue: Double {
        didSet { updateKnobGeometry() }
    }

    override var knobProportion: CGFloat {
        didSet { updateKnobGeometry() }
    }

    /// 供外层 `OverlayScrollView` 在 `reflectScrolledClipView` / `tile` 时主动同步滑块尺寸与显隐。
    func syncKnobGeometry() {
        hideSystemSublayers()
        updateKnobGeometry()
    }

    override func layout() {
        super.layout()
        hideSystemSublayers()
        updateKnobGeometry()
    }

    private var parentScrollView: NSScrollView? {
        (superview as? NSScrollView) ?? enclosingScrollView
    }

    private var isHorizontal: Bool {
        if let scrollView = parentScrollView {
            if self === scrollView.horizontalScroller { return true }
            if self === scrollView.verticalScroller { return false }
        }
        return bounds.width > bounds.height
    }

    var canScroll: Bool {
        guard let scrollView = parentScrollView, let docView = scrollView.documentView else { return false }
        let insets = scrollView.contentView.contentInsets
        if isHorizontal {
            return docView.frame.width + insets.left + insets.right > scrollView.contentView.bounds.width + 1.0
        } else {
            return docView.frame.height + insets.top + insets.bottom > scrollView.contentView.bounds.height + 1.0
        }
    }

    private func hideSystemSublayers() {
        guard let sublayers = layer?.sublayers else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for sub in sublayers where sub !== customKnob {
            sub.isHidden = true
        }
        CATransaction.commit()
    }

    /// 滚动热路径：固定滑块粗细（6pt）与贴边位置，不受系统 `.overlay` 悬停/点击加粗影响，只同步滑块长度与位置。
    private func updateKnobGeometry() {
        let isHoriz = isHorizontal
        let scrollable = canScroll

        if isHidden != !scrollable {
            isHidden = !scrollable
        }
        super.alphaValue = scrollable ? 1.0 : 0.0

        if !wantsLayer {
            wantsLayer = true
        }
        if let rootLayer = layer {
            if customKnob.superlayer !== rootLayer {
                rootLayer.addSublayer(customKnob)
            }
            if customKnob.backgroundColor == nil {
                updateColors(animated: false)
            }
        }

        var knob = rect(for: .knob)
        if scrollable, let scrollView = parentScrollView, let docView = scrollView.documentView {
            let clipBounds = scrollView.contentView.bounds
            let insets = scrollView.contentView.contentInsets
            if isHoriz && knob.width < 4 && bounds.width > 0 {
                let docW = max(1, docView.frame.width + insets.left + insets.right)
                let prop = min(1, max(0.08, clipBounds.width / docW))
                let maxScroll = max(1, docW - clipBounds.width)
                let frac = min(1, max(0, (clipBounds.origin.x + insets.left) / maxScroll))
                let kw = max(24, bounds.width * prop)
                knob = NSRect(x: frac * max(0, bounds.width - kw), y: 0, width: kw, height: bounds.height)
            } else if !isHoriz && knob.height < 4 && bounds.height > 0 {
                let docH = max(1, docView.frame.height + insets.top + insets.bottom)
                let prop = min(1, max(0.08, clipBounds.height / docH))
                let maxScroll = max(1, docH - clipBounds.height)
                let frac = min(1, max(0, (clipBounds.origin.y + insets.top) / maxScroll))
                let kh = max(24, bounds.height * prop)
                knob = NSRect(x: 0, y: frac * max(0, bounds.height - kh), width: bounds.width, height: kh)
            }
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.opacity = scrollable ? 1.0 : 0.0
        if isHoriz {
            let y = isFlipped ? (bounds.maxY - Self.edgeInset - Self.knobThickness) : (bounds.minY + Self.edgeInset)
            let w = max(Self.knobThickness, knob.width - 4)
            customKnob.frame = CGRect(x: knob.minX + 2, y: y, width: w, height: Self.knobThickness)
        } else {
            let x = bounds.maxX - Self.edgeInset - Self.knobThickness
            let h = max(Self.knobThickness, knob.height - 4)
            customKnob.frame = CGRect(x: x, y: knob.minY + 2, width: Self.knobThickness, height: h)
        }
        customKnob.zPosition = 999
        customKnob.cornerRadius = Self.knobThickness / 2
        customKnob.isHidden = !scrollable
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self,
                                  userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, canScroll, let superview else { return nil }
        let local = convert(point, from: superview)
        return bounds.contains(local) ? self : nil
    }

    override func testPart(_ point: NSPoint) -> NSScroller.Part {
        guard bounds.contains(point), canScroll else { return .noPart }
        let knob = rect(for: .knob)
        if knob.contains(point) {
            return .knob
        }
        if rect(for: .knobSlot).contains(point) {
            let isHoriz = bounds.width > bounds.height
            if isHoriz {
                return point.x < knob.minX ? .decrementPage : .incrementPage
            } else {
                let isFlipped = parentScrollView?.contentView.isFlipped ?? true
                return isFlipped ? (point.y < knob.minY ? .decrementPage : .incrementPage)
                                 : (point.y < knob.minY ? .incrementPage : .decrementPage)
            }
        }
        return .noPart
    }

    override func mouseDown(with event: NSEvent) {
        guard let scrollView = parentScrollView, canScroll else {
            super.mouseDown(with: event)
            return
        }

        let local = convert(event.locationInWindow, from: nil)
        let knob = rect(for: .knob)
        let isHoriz = bounds.width > bounds.height

        isDragging = true

        // 无论点击在滑块上还是滑块稍宽判定区，均作为滑块拖拽处理
        let isOnKnob = isHoriz ? (local.x >= knob.minX - 4 && local.x <= knob.maxX + 4)
                               : (local.y >= knob.minY - 4 && local.y <= knob.maxY + 4)

        if isOnKnob {
            trackKnobDrag(with: event, scrollView: scrollView, isHoriz: isHoriz)
        } else {
            // 点击滑道空白区域：按页滚动
            let isBefore = isHoriz ? (local.x < knob.minX) : (local.y < knob.minY)
            let clipSize = scrollView.contentView.bounds.size
            let docSize = scrollView.documentView?.frame.size ?? clipSize
            let pageDelta = 0.85 * Double(isHoriz ? clipSize.width : clipSize.height)
            let maxScroll = max(1.0, Double(isHoriz ? (docSize.width - clipSize.width) : (docSize.height - clipSize.height)))
            let fractionDelta = pageDelta / maxScroll

            let newFraction = isBefore ? max(0.0, doubleValue - fractionDelta) : min(1.0, doubleValue + fractionDelta)
            scroll(toFraction: newFraction, scrollView: scrollView, isHoriz: isHoriz)
        }

        isDragging = false
        if let window {
            let endLocal = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            isHovered = bounds.contains(endLocal)
        }
    }

    private func trackKnobDrag(with initialEvent: NSEvent, scrollView: NSScrollView, isHoriz: Bool) {
        guard let window else { return }
        let slot = rect(for: .knobSlot)
        let knob = rect(for: .knob)

        let initialFraction = doubleValue
        let initialMouseWindow = initialEvent.locationInWindow
        let trackLength = isHoriz ? max(1, slot.width - knob.width) : max(1, slot.height - knob.height)

        while true {
            guard let nextEvent = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) else { break }
            if nextEvent.type == .leftMouseUp {
                break
            }
            let currentMouseWindow = nextEvent.locationInWindow
            let delta: CGFloat = isHoriz ? (currentMouseWindow.x - initialMouseWindow.x)
                                         : (initialMouseWindow.y - currentMouseWindow.y)
            let fractionDelta = Double(delta / trackLength)
            let newFraction = min(1.0, max(0.0, initialFraction + fractionDelta))
            scroll(toFraction: newFraction, scrollView: scrollView, isHoriz: isHoriz)
        }
    }

    private func scroll(toFraction fraction: Double, scrollView: NSScrollView, isHoriz: Bool) {
        let clip = scrollView.contentView
        let isFlipped = clip.isFlipped
        guard let docView = scrollView.documentView else { return }
        let docSize = docView.frame.size
        let clipSize = clip.bounds.size

        var pt = clip.bounds.origin
        if isHoriz {
            let maxScrollX = max(0, docSize.width - clipSize.width)
            pt.x = CGFloat(fraction) * maxScrollX
        } else {
            let maxScrollY = max(0, docSize.height - clipSize.height)
            if isFlipped {
                pt.y = CGFloat(fraction) * maxScrollY
            } else {
                pt.y = (1.0 - CGFloat(fraction)) * maxScrollY
            }
        }
        clip.scroll(to: pt)
        scrollView.reflectScrolledClipView(clip)
        updateKnobGeometry()
    }
}

/// 始终使用悬浮滚动条（`OverlayScroller`）的通用滚动容器：
/// 即使外接鼠标或系统开启「始终显示滚动条」，也不在边缘预留固定空白槽位，
/// 并保持 120Hz 原生跟手滚动与访达一致的悬停/拖拽变色体验。
class OverlayScrollView: NSScrollView {

    /// 悬浮滚动条轨道宽度，同时作为横竖滚动条交叉时的统一角落避让距离。
    static let scrollerBreadth: CGFloat = 15
    /// 列表/分栏内容底部统一预留填充高度，确保最后一行滚到底部时不被横向滚动条遮挡。
    static let bottomSafePadding: CGFloat = 16

    var scrollerTone: OverlayScroller.Tone = .content {
        didSet {
            (verticalScroller as? OverlayScroller)?.tone = scrollerTone
            (horizontalScroller as? OverlayScroller)?.tone = scrollerTone
        }
    }

    /// 当前是否正在显示可滚动的横向滚动条（供嵌套子滚动视图自动做底部避让）。
    var isHorizontalScrollerActive: Bool {
        hasHorizontalScroller && ((horizontalScroller as? OverlayScroller)?.canScroll ?? false)
    }

    private var hasAncestorActiveHorizontalScroller: Bool {
        var cur = superview
        while let view = cur {
            if let ancestorScroll = view as? OverlayScrollView, ancestorScroll.isHorizontalScrollerActive {
                return true
            }
            cur = view.superview
        }
        return false
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureOverlayScrollers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureOverlayScrollers()
    }

    private func configureOverlayScrollers() {
        super.scrollerStyle = .overlay
        super.autohidesScrollers = false
        verticalScroller = OverlayScroller(tone: scrollerTone)
        horizontalScroller = OverlayScroller(tone: scrollerTone)
    }

    override var autohidesScrollers: Bool {
        get { false }
        set { super.autohidesScrollers = false }
    }

    override var hasVerticalScroller: Bool {
        didSet {
            if hasVerticalScroller && (verticalScroller as? OverlayScroller) == nil {
                verticalScroller = OverlayScroller(tone: scrollerTone)
            }
        }
    }

    override var hasHorizontalScroller: Bool {
        didSet {
            if hasHorizontalScroller && (horizontalScroller as? OverlayScroller) == nil {
                horizontalScroller = OverlayScroller(tone: scrollerTone)
            }
        }
    }

    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }

    override func reflectScrolledClipView(_ cView: NSClipView) {
        super.reflectScrolledClipView(cView)
        (verticalScroller as? OverlayScroller)?.syncKnobGeometry()
        (horizontalScroller as? OverlayScroller)?.syncKnobGeometry()
    }

    override func tile() {
        super.scrollerStyle = .overlay
        if hasVerticalScroller && (verticalScroller as? OverlayScroller) == nil {
            verticalScroller = OverlayScroller(tone: scrollerTone)
        }
        if hasHorizontalScroller && (horizontalScroller as? OverlayScroller) == nil {
            horizontalScroller = OverlayScroller(tone: scrollerTone)
        }
        super.tile()

        let scrollerBreadth = Self.scrollerBreadth
        let showVert = hasVerticalScroller && ((verticalScroller as? OverlayScroller)?.canScroll ?? false)
        let showHoriz = isHorizontalScrollerActive
        let reserveBottom = showHoriz || hasAncestorActiveHorizontalScroller

        if let vs = verticalScroller as? OverlayScroller {
            if showVert {
                let h = max(0, bounds.height - (reserveBottom ? scrollerBreadth : 0))
                vs.frame = NSRect(x: bounds.maxX - scrollerBreadth, y: 0, width: scrollerBreadth, height: h)
            }
            addSubview(vs, positioned: .above, relativeTo: contentView)
            vs.syncKnobGeometry()
        }
        if let hs = horizontalScroller as? OverlayScroller {
            if showHoriz {
                let w = max(0, bounds.width - (showVert ? scrollerBreadth : 0))
                let y = isFlipped ? (bounds.maxY - scrollerBreadth) : 0
                hs.frame = NSRect(x: 0, y: y, width: w, height: scrollerBreadth)
            }
            addSubview(hs, positioned: .above, relativeTo: contentView)
            hs.syncKnobGeometry()
        }
    }

    override func layout() {
        super.layout()
        tile()
    }
}
