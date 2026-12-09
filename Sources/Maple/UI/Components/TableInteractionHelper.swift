import AppKit

/// 表格/大纲视图共用的就地重命名命中测试与焦点校验工具，避免 KeyTableView / KeyOutlineView 重复实现。
enum TableInlineRenameHelper {

    static func hitTestActiveField(in view: NSView, point: NSPoint) -> NSView? {
        guard let field = InlineRenameField.activeField,
              field.isDescendant(of: view),
              let superview = view.superview else { return nil }
        let winPoint = superview.convert(point, to: nil)
        guard field.containsWindowPoint(winPoint) else { return nil }
        return field.currentEditor() ?? field
    }

    static func shouldAllowFirstResponder(_ responder: NSResponder) -> Bool {
        if responder is NSTextView || responder is InlineRenameField {
            return true
        }
        if let tf = responder as? NSTextField, tf.isEditable {
            return true
        }
        return false
    }
}

/// 表格/大纲视图共用的空白区/空目录拖拽兜底状态机，消除 KeyTableView 与 KeyOutlineView 重复代码。
final class TableDropFallbackHelper {
    var onValidateDrop: ((any NSDraggingInfo) -> NSDragOperation)?
    var onPerformDrop: ((any NSDraggingInfo) -> Bool)?
    private var isUsingFallback = false

    func draggingEntered(_ sender: any NSDraggingInfo, superOp: NSDragOperation) -> NSDragOperation {
        isUsingFallback = false
        if !superOp.isEmpty { return superOp }
        let fallback = onValidateDrop?(sender) ?? []
        isUsingFallback = !fallback.isEmpty
        return fallback
    }

    func draggingUpdated(_ sender: any NSDraggingInfo, superOp: NSDragOperation) -> NSDragOperation {
        if !superOp.isEmpty {
            isUsingFallback = false
            return superOp
        }
        let fallback = onValidateDrop?(sender) ?? []
        isUsingFallback = !fallback.isEmpty
        return fallback
    }

    func draggingExited() {
        isUsingFallback = false
    }

    func prepareForDragOperation(_ sender: any NSDraggingInfo, superResult: () -> Bool) -> Bool {
        if isUsingFallback { return true }
        if superResult() { return true }
        let fallback = onValidateDrop?(sender) ?? []
        if !fallback.isEmpty {
            isUsingFallback = true
            return true
        }
        return false
    }

    private var handledByFallback = false

    func performDragOperation(_ sender: any NSDraggingInfo, superResult: () -> Bool) -> Bool {
        if !isUsingFallback {
            if superResult() {
                handledByFallback = false
                return true
            }
        }
        isUsingFallback = false
        handledByFallback = true
        return onPerformDrop?(sender) ?? false
    }

    func concludeDragOperation(superConclude: () -> Void) {
        let wasFallback = handledByFallback
        handledByFallback = false
        isUsingFallback = false
        if !wasFallback {
            superConclude()
        }
    }
}

/// 列表与分栏视图共用的「空白处 / 未选中行按住上拉/下拉无框多选」控制器：
/// - 从空白处或未选中行按下并向上/向下拖动时，实时选中纵向区间内经过的所有可选行（自动跳过分组标题行）；
/// - 若按下未选中行后直接松手（未拖动），则视为普通单击选中该行；
/// - 不绘制任何虚线/实线选框，支持 ⌘ 反选、⇧ 追加以及边缘自动滚动。
enum BlankAreaMarqueeSelector {

    static func track(in table: NSTableView,
                      startEvent: NSEvent,
                      clickedRow: Int? = nil,
                      isRowSelectable: (Int) -> Bool = { _ in true }) {
        let modifiers = startEvent.modifierFlags
        let isCmd = modifiers.contains(.command)
        let isShift = modifiers.contains(.shift)
        let initialSelection = table.selectedRowIndexes

        if let r = clickedRow, r >= 0, r < table.numberOfRows, isRowSelectable(r) {
            if isCmd {
                var next = initialSelection
                if next.contains(r) { next.remove(r) } else { next.insert(r) }
                table.selectRowIndexes(next, byExtendingSelection: false)
            } else if isShift {
                var next = initialSelection
                next.insert(r)
                table.selectRowIndexes(next, byExtendingSelection: false)
            } else {
                table.selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false)
            }
        } else if !isCmd && !isShift && !initialSelection.isEmpty {
            table.deselectAll(nil)
        }

        guard table.allowsMultipleSelection, table.numberOfRows > 0, let window = table.window else {
            return
        }

        let startPoint = table.convert(startEvent.locationInWindow, from: nil)
        let startY = startPoint.y
        var didMove = false

        window.trackEvents(matching: [.leftMouseDragged, .leftMouseUp],
                           timeout: NSEvent.foreverDuration,
                           mode: .eventTracking) { event, stop in
            guard let event else {
                stop.pointee = true
                return
            }
            if event.type == .leftMouseUp {
                stop.pointee = true
                return
            }

            table.autoscroll(with: event)
            let curPoint = table.convert(event.locationInWindow, from: nil)
            if !didMove && hypot(curPoint.x - startPoint.x, curPoint.y - startY) < 3.0 {
                return
            }
            didMove = true

            let minY = min(startY, curPoint.y)
            let maxY = max(startY, curPoint.y)
            var touched = IndexSet()

            let range = table.rows(in: NSRect(x: 0, y: minY, width: max(1, table.bounds.width), height: max(1, maxY - minY)))
            if range.length > 0 {
                for r in range.location..<(range.location + range.length) {
                    if r >= 0 && r < table.numberOfRows && isRowSelectable(r) {
                        touched.insert(r)
                    }
                }
            }
            if let r = clickedRow, r >= 0, r < table.numberOfRows, isRowSelectable(r) {
                touched.insert(r)
            }

            let targetSelection: IndexSet
            if isCmd {
                targetSelection = initialSelection.symmetricDifference(touched)
            } else if isShift {
                targetSelection = initialSelection.union(touched)
            } else {
                targetSelection = touched
            }

            if table.selectedRowIndexes != targetSelection {
                table.selectRowIndexes(targetSelection, byExtendingSelection: false)
            }
        }
    }
}

