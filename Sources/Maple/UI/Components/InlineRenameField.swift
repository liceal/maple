import AppKit

/// 追踪就地重命名刚刚结束的时间点，防止「点击外部提交重命名」的那一次点击立刻重新触发重命名。
enum InlineRenameTracker {
    private static var lastEndUptime: TimeInterval = 0

    static func markEditingEnded() {
        lastEndUptime = ProcessInfo.processInfo.systemUptime
    }

    static func didEndDuring(event: NSEvent) -> Bool {
        return (ProcessInfo.processInfo.systemUptime - lastEndUptime) < 0.15
    }
}

/// 专用就地重命名输入框单元格：保持与原展示标签完全一致的文字内边距与垂直居中位置。
final class InlineRenameFieldCell: NSTextFieldCell {
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        let inset = NSRect(x: rect.origin.x + 2,
                           y: rect.origin.y + 1,
                           width: max(0, rect.width - 4),
                           height: max(0, rect.height - 2))
        return super.drawingRect(forBounds: inset)
    }

    override func titleRect(forBounds rect: NSRect) -> NSRect {
        return drawingRect(forBounds: rect)
    }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: drawingRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate, event: event)
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
        super.select(withFrame: drawingRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
    }
}

/// 统一、独立的就地重命名输入框（对齐 macOS 访达交互）：
/// - 仅在进入重命名时挂载到行/图标中，退出时立即从父视图移除（彻底杜绝 I-beam 竖线光标残留）；
/// - 优先绑定 delegate，支持回车/小键盘 Enter/Tab 确认、Esc 取消、点击外部自动确认保存；
/// - 正确处理 UTF-16 文件主名选中范围（排除扩展名，文件夹或点文件全选）。
final class InlineRenameField: NSTextField, NSTextFieldDelegate, NSTextViewDelegate {
    static weak var activeField: InlineRenameField?

    let originalText: String
    let isDirectory: Bool
    var onTextChange: ((String) -> Void)?
    var onEndEditing: ((String, Bool) -> Void)?

    private var didFinish = false
    private var isStarting = false

    init(text: String, isDirectory: Bool, font: NSFont, alignment: NSTextAlignment = .left) {
        self.originalText = text
        self.isDirectory = isDirectory
        super.init(frame: .zero)

        let customCell = InlineRenameFieldCell(textCell: text)
        customCell.isEditable = true
        customCell.isSelectable = true
        customCell.isBezeled = false
        customCell.isBordered = false
        customCell.drawsBackground = true
        customCell.backgroundColor = .textBackgroundColor
        customCell.textColor = .labelColor
        customCell.font = font
        customCell.alignment = alignment
        customCell.lineBreakMode = .byClipping
        customCell.isScrollable = true
        customCell.wraps = false
        customCell.usesSingleLineMode = true
        customCell.focusRingType = .none
        self.cell = customCell

        self.stringValue = text
        self.font = font
        self.alignment = alignment
        self.isEditable = true
        self.isSelectable = true
        self.isBezeled = false
        self.isBordered = false
        self.drawsBackground = true
        self.backgroundColor = .textBackgroundColor
        self.textColor = .labelColor
        self.focusRingType = .none

        self.wantsLayer = true
        self.layer?.cornerRadius = 3.5
        self.layer?.masksToBounds = true
        self.layer?.borderWidth = 1.2
        self.layer?.borderColor = NSColor.controlAccentColor.cgColor
        self.delegate = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .iBeam)
    }

    override func setFrameSize(_ newSize: NSSize) {
        guard abs(frame.width - newSize.width) > 0.5 || abs(frame.height - newSize.height) > 0.5 else { return }
        super.setFrameSize(newSize)
        let inner = cell?.drawingRect(forBounds: bounds) ?? bounds.insetBy(dx: 2, dy: 1)
        for sub in subviews {
            if sub.frame != inner {
                sub.frame = inner
            }
        }
        if let editor = currentEditor() as? NSTextView {
            if editor.frame.width < inner.width {
                editor.frame.size.width = inner.width
            }
        }
    }

    func containsWindowPoint(_ windowPoint: NSPoint) -> Bool {
        guard window != nil, superview != nil else { return false }
        let local = convert(windowPoint, from: nil)
        return bounds.insetBy(dx: -3, dy: -2).contains(local)
    }

    static func initialSelectionRange(for text: String, isDirectory: Bool) -> NSRange {
        let nsText = text as NSString
        let fullLen = nsText.length
        guard fullLen > 0 else { return NSRange(location: 0, length: 0) }
        let ext = nsText.pathExtension
        if isDirectory || ext.isEmpty || text.hasPrefix(".") {
            return NSRange(location: 0, length: fullLen)
        }
        let stem = nsText.deletingPathExtension as NSString
        return NSRange(location: 0, length: min(fullLen, max(0, stem.length)))
    }

    func beginEditing(in window: NSWindow) {
        if let existing = Self.activeField, existing !== self {
            existing.commitAndClose()
        }
        Self.activeField = self
        isStarting = true
        self.delegate = self

        let selRange = Self.initialSelectionRange(for: originalText, isDirectory: isDirectory)
        window.makeFirstResponder(self)

        if let editor = currentEditor() as? NSTextView {
            configureEditor(editor, selectionRange: selRange)
        }

        isStarting = false
        window.invalidateCursorRects(for: self)

        DispatchQueue.main.async { [weak self] in
            guard let self, !self.didFinish, Self.activeField === self else { return }
            if let editor = self.currentEditor() as? NSTextView {
                self.configureEditor(editor, selectionRange: nil)
            }
        }
    }

    private func configureEditor(_ editor: NSTextView, selectionRange: NSRange?) {
        editor.allowsUndo = true
        editor.isFieldEditor = true
        editor.delegate = self
        editor.isHorizontallyResizable = true
        editor.isVerticallyResizable = false
        editor.maxSize = NSSize(width: 10000, height: 1000)
        editor.textContainer?.containerSize = NSSize(width: 10000, height: 1000)
        editor.textContainer?.widthTracksTextView = false
        editor.textColor = .labelColor
        editor.insertionPointColor = .labelColor
        editor.drawsBackground = true
        editor.backgroundColor = .textBackgroundColor
        var attrs = editor.typingAttributes
        attrs[.foregroundColor] = NSColor.labelColor
        if let font = self.font {
            attrs[.font] = font
        }
        editor.typingAttributes = attrs
        if let selectionRange {
            editor.selectedRange = selectionRange
        }
    }

    /// 处理行内重命名时的 ⌘ + Backspace：
    /// - 未选中任何文字时：删除光标左侧直至行首的全部文字；
    /// - 已选中文字时：静默退出重命名并返回 false，交由文件菜单执行「移到废纸篓」（删除文件）。
    func handleCommandBackspace() -> Bool {
        guard let editor = currentEditor() as? NSTextView else { return false }
        let sel = editor.selectedRange()
        if sel.length > 0 {
            cancelSilently()
            return false
        }
        guard sel.location > 0 else { return true }
        let rangeToLeft = NSRange(location: 0, length: sel.location)
        if editor.shouldChangeText(in: rangeToLeft, replacementString: "") {
            editor.replaceCharacters(in: rangeToLeft, with: "")
            editor.didChangeText()
            editor.setSelectedRange(NSRange(location: 0, length: 0))
            controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: self))
        }
        return true
    }

    func commitAndClose() {
        let latest = (currentEditor() as? NSTextView)?.string ?? stringValue
        finishEditing(text: latest, commit: true)
    }

    func cancelAndClose() {
        finishEditing(text: originalText, commit: false)
    }

    func cancelSilently() {
        guard !didFinish else { return }
        didFinish = true
        if Self.activeField === self {
            Self.activeField = nil
        }
        InlineRenameTracker.markEditingEnded()
        let savedWindow = self.window
        self.onEndEditing = nil
        self.onTextChange = nil
        self.delegate = nil
        if let w = savedWindow, let editor = self.currentEditor(), (w.firstResponder === editor || w.firstResponder === self) {
            w.makeFirstResponder(nil)
        }
        self.removeFromSuperview()
        if let w = savedWindow, let contentView = w.contentView {
            w.invalidateCursorRects(for: contentView)
        }
        NSCursor.arrow.set()
    }

    func finishEditing(text: String, commit: Bool) {
        guard !didFinish else { return }
        didFinish = true
        if Self.activeField === self {
            Self.activeField = nil
        }
        InlineRenameTracker.markEditingEnded()

        let savedWindow = self.window
        let callback = self.onEndEditing
        self.onEndEditing = nil
        self.onTextChange = nil
        self.delegate = nil

        if let w = savedWindow, let editor = self.currentEditor(), (w.firstResponder === editor || w.firstResponder === self) {
            w.makeFirstResponder(nil)
        }

        self.removeFromSuperview()

        if let w = savedWindow, let contentView = w.contentView {
            w.invalidateCursorRects(for: contentView)
        }
        NSCursor.arrow.set()
        DispatchQueue.main.async {
            if InlineRenameField.activeField == nil {
                NSCursor.arrow.set()
            }
        }

        callback?(text, commit)
    }

    // MARK: - NSTextViewDelegate（对齐访达：文件名最大 255 字节）

    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard let replacement = replacementString else { return true }

        // 访达同款：禁止键入冒号“:”与斜杠“/”，蜂鸣拒绝
        if replacement.contains(":") || replacement.contains("/") {
            NSSound.beep()
            return false
        }

        let current = (textView.string as NSString)
        let proposed = current.replacingCharacters(in: affectedCharRange, with: replacement)

        let maxBytes = 255
        if proposed.utf8.count > maxBytes {
            NSSound.beep()

            let currentBytesExcludingRange = current.replacingCharacters(in: affectedCharRange, with: "").utf8.count
            let remainingBytes = max(0, maxBytes - currentBytesExcludingRange)

            if remainingBytes > 0 && !replacement.isEmpty {
                var safeReplacement = ""
                var acc = 0
                for ch in replacement {
                    let chBytes = String(ch).utf8.count
                    if acc + chBytes <= remainingBytes {
                        safeReplacement.append(ch)
                        acc += chBytes
                    } else {
                        break
                    }
                }
                if !safeReplacement.isEmpty {
                    textView.replaceCharacters(in: affectedCharRange, with: safeReplacement)
                    controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: self))
                }
            }
            return false
        }
        return true
    }

    // MARK: - NSTextFieldDelegate

    func controlTextDidChange(_ obj: Notification) {
        guard !didFinish else { return }
        var current = (currentEditor() as? NSTextView)?.string ?? stringValue
        if current.utf8.count > 255 {
            var safe = ""
            var acc = 0
            for ch in current {
                let chBytes = String(ch).utf8.count
                if acc + chBytes <= 255 {
                    safe.append(ch)
                    acc += chBytes
                } else {
                    break
                }
            }
            current = safe
            if let editor = currentEditor() as? NSTextView {
                editor.string = safe
            } else {
                stringValue = safe
            }
            NSSound.beep()
        }
        onTextChange?(current)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard !isStarting, !didFinish else { return }
        let latest = (obj.object as? NSTextView)?.string ?? (currentEditor() as? NSTextView)?.string ?? stringValue
        finishEditing(text: latest, commit: true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) ||
           commandSelector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)) ||
           commandSelector == #selector(NSResponder.insertTab(_:)) {
            finishEditing(text: textView.string, commit: true)
            return true
        } else if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            finishEditing(text: originalText, commit: false)
            return true
        } else if commandSelector == Selector(("undo:")) {
            textView.undoManager?.undo()
            return true
        } else if commandSelector == Selector(("redo:")) {
            textView.undoManager?.redo()
            return true
        }
        return false
    }
}
