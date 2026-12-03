import AppKit
import QuartzCore

// MARK: - 支持双指横向滑动手势的滚动容器

final class IconScrollView: OverlayScrollView {

    var canSwipe: (() -> Bool)?
    var canSwipeDirection: ((_ isBack: Bool) -> Bool)?
    var onSwipeBegin: (() -> Void)?
    var onSwipeChange: ((CGFloat) -> Void)?
    var onSwipeEnd: ((_ totalFingerDX: CGFloat, _ velocityX: CGFloat, _ cancelled: Bool) -> Void)?

    private enum GestureMode {
        case undecided
        case nativeScroll
        case horizontalSwipe
    }

    /// 起手防误触死区（pt）：手指明确横向滑过该距离且角度纯粹才进入前进/后退手势
    private static let swipeActivationDeadzone: CGFloat = 22

    private var mode: GestureMode = .undecided
    private var accumulatedFingerDX: CGFloat = 0
    private var accumulatedFingerDY: CGFloat = 0
    private var swipeStartOffsetX: CGFloat = 0
    private var lastVelocityX: CGFloat = 0
    private var suppressMomentum: Bool = false
    private var atLeftEdgeAtStart: Bool = true
    private var atRightEdgeAtStart: Bool = true

    override func scrollWheel(with event: NSEvent) {
        if let canSwipe, !canSwipe() {
            mode = .undecided
            suppressMomentum = false
            super.scrollWheel(with: event)
            return
        }
        guard event.hasPreciseScrollingDeltas else {
            super.scrollWheel(with: event)
            return
        }

        if event.momentumPhase != [] {
            if suppressMomentum { return }
            super.scrollWheel(with: event)
            return
        }

        if event.phase == .began || event.phase == .mayBegin {
            mode = .undecided
            accumulatedFingerDX = 0
            accumulatedFingerDY = 0
            swipeStartOffsetX = 0
            lastVelocityX = 0
            suppressMomentum = false
            updateHorizontalEdgeStateAtStart()
        }

        let fingerDX = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
        let fingerDY = event.isDirectionInvertedFromDevice ? event.scrollingDeltaY : -event.scrollingDeltaY

        if event.phase == .changed {
            accumulatedFingerDX += fingerDX
            accumulatedFingerDY += fingerDY
            lastVelocityX = fingerDX

            if mode == .undecided {
                let absX = abs(accumulatedFingerDX)
                let absY = abs(accumulatedFingerDY)

                if hasHorizontallyScrollableContent {
                    if accumulatedFingerDX > 3 && !atLeftEdgeAtStart {
                        mode = .nativeScroll
                    } else if accumulatedFingerDX < -3 && !atRightEdgeAtStart {
                        mode = .nativeScroll
                    }
                }

                if mode == .undecided {
                    if absY > 8 && absY > absX * 0.75 {
                        mode = .nativeScroll
                    } else if absX >= Self.swipeActivationDeadzone {
                        if absX > absY * 2.0 {
                            let isBack = (accumulatedFingerDX >= 0)
                            let edgeAllows = !hasHorizontallyScrollableContent
                                || (isBack ? atLeftEdgeAtStart : atRightEdgeAtStart)
                            if edgeAllows {
                                mode = .horizontalSwipe
                                swipeStartOffsetX = accumulatedFingerDX
                                suppressMomentum = true
                                onSwipeBegin?()
                            } else {
                                mode = .nativeScroll
                            }
                        } else {
                            mode = .nativeScroll
                        }
                    }
                }
            }

            if mode == .horizontalSwipe {
                let effectiveDX = accumulatedFingerDX - swipeStartOffsetX
                onSwipeChange?(effectiveDX)
                return
            }
        }

        if event.phase == .ended || event.phase == .cancelled {
            if mode == .horizontalSwipe {
                let cancelled = (event.phase == .cancelled)
                let effectiveDX = accumulatedFingerDX - swipeStartOffsetX
                onSwipeEnd?(effectiveDX, lastVelocityX, cancelled)
                mode = .undecided
                return
            }
            mode = .undecided
        }

        super.scrollWheel(with: event)
    }

    private var hasHorizontallyScrollableContent: Bool {
        guard hasHorizontalScroller, let doc = documentView else { return false }
        return doc.frame.width > contentView.bounds.width + 1.0
    }

    private func updateHorizontalEdgeStateAtStart() {
        guard hasHorizontallyScrollableContent, let doc = documentView else {
            atLeftEdgeAtStart = true
            atRightEdgeAtStart = true
            return
        }
        let clipBounds = contentView.bounds
        atLeftEdgeAtStart = clipBounds.minX <= 1.0
        atRightEdgeAtStart = clipBounds.maxX >= doc.frame.width - 1.0
    }
}

// MARK: - 浏览器风格边缘滑动指示器（圆形箭头徽标）

final class SwipeIndicatorBadge: NSView {
    static let diameter: CGFloat = 40

    private let circleLayer = CAShapeLayer()
    private let arrowView = NSImageView()
    private var isBackDirection: Bool = true
    private var isArmedState: Bool = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        circleLayer.frame = NSRect(x: 0, y: 0, width: Self.diameter, height: Self.diameter)
        circleLayer.path = CGPath(ellipseIn: circleLayer.bounds, transform: nil)
        circleLayer.lineWidth = 1
        circleLayer.shadowColor = NSColor.black.cgColor
        circleLayer.shadowOpacity = 0.22
        circleLayer.shadowRadius = 6
        circleLayer.shadowOffset = CGSize(width: 0, height: -1)
        layer?.addSublayer(circleLayer)

        arrowView.translatesAutoresizingMaskIntoConstraints = false
        arrowView.imageScaling = .scaleProportionallyDown
        arrowView.wantsLayer = true
        addSubview(arrowView)

        NSLayoutConstraint.activate([
            arrowView.centerXAnchor.constraint(equalTo: centerXAnchor),
            arrowView.centerYAnchor.constraint(equalTo: centerYAnchor),
            arrowView.widthAnchor.constraint(equalToConstant: 18),
            arrowView.heightAnchor.constraint(equalToConstant: 18)
        ])

        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(isBack: Bool, progress: CGFloat, isArmed: Bool) {
        let directionChanged = (isBackDirection != isBack)
        let armedChanged = (isArmedState != isArmed)
        isBackDirection = isBack
        isArmedState = isArmed

        if directionChanged || arrowView.image == nil {
            let symbolName = isBack ? "chevron.left" : "chevron.right"
            arrowView.image = Theme.symbol(symbolName, size: 14, weight: .bold)
        }

        if armedChanged || directionChanged {
            updateAppearance()
        }

        let clamped = min(1.0, max(0.0, progress))
        let ease = sin(clamped * .pi / 2)
        let scale: CGFloat
        if isArmed {
            scale = 1.0 + min(0.08, max(0.0, progress - 1.0) * 0.22)
        } else {
            scale = 0.35 + 0.65 * ease
        }

        let center = CGPoint(x: Self.diameter * 0.5, y: Self.diameter * 0.5)
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, center.x, center.y, 0)
        t = CATransform3DScale(t, scale, scale, 1)
        t = CATransform3DTranslate(t, -center.x, -center.y, 0)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.layer?.transform = t
        CATransaction.commit()
    }

    func resetScale(animated: Bool) {
        let center = CGPoint(x: Self.diameter * 0.5, y: Self.diameter * 0.5)
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, center.x, center.y, 0)
        t = CATransform3DScale(t, 0.35, 0.35, 1)
        t = CATransform3DTranslate(t, -center.x, -center.y, 0)

        if animated {
            let anim = CABasicAnimation(keyPath: "transform")
            anim.fromValue = self.layer?.transform
            anim.toValue = t
            anim.duration = 0.16
            anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
            self.layer?.add(anim, forKey: "swipeResetScale")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.layer?.transform = t
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if isArmedState {
            circleLayer.fillColor = NSColor.controlAccentColor.cgColor
            circleLayer.strokeColor = NSColor.white.withAlphaComponent(0.25).cgColor
            arrowView.contentTintColor = .white
        } else {
            circleLayer.fillColor = NSColor.windowBackgroundColor.withAlphaComponent(0.95).cgColor
            circleLayer.strokeColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor
            arrowView.contentTintColor = .labelColor
        }
        CATransaction.commit()
    }
}
