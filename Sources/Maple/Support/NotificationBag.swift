import Foundation

/// 轻量通知监听生命周期管理器：
/// 统一托管 `NotificationCenter.addObserver(forName:object:queue:using:)` 返回的 token，
/// 在宿主对象释放（`deinit`）时自动注销，彻底根治 block 监听永久滞留导致的内存泄漏。
final class NotificationBag {
    private var entries: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    func observe(on center: NotificationCenter = .default,
                 name: Notification.Name,
                 object: Any? = nil,
                 queue: OperationQueue? = .main,
                 using block: @escaping (Notification) -> Void) {
        let token = center.addObserver(forName: name, object: object, queue: queue, using: block)
        entries.append((center, token))
    }

    func removeAll() {
        for entry in entries {
            entry.center.removeObserver(entry.token)
        }
        entries.removeAll()
    }

    deinit {
        removeAll()
    }
}
