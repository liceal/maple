import AppKit
import Foundation

/// Mac App Store 沙盒目录授权与 Security-Scoped Bookmark 管理器
final class SandboxBookmarkManager {
    static let shared = SandboxBookmarkManager()

    private let defaultsKey = "maple.sandbox.bookmarks.v1"
    private let promptShownKey = "maple.sandbox.initialPromptShown.v1"
    private var activeURLs: [URL] = []

    private init() {}

    /// 获取真实用户主目录（沙盒下 `NSHomeDirectory()` 会指向 Container，需要通过 POSIX `getpwuid` 获取真实路径）
    var realHomeDirectoryURL: URL {
        if let pw = getpwuid(getuid()), let dirPtr = pw.pointee.pw_dir {
            let path = String(cString: dirPtr)
            if !path.isEmpty {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    var authorizedURLs: [URL] {
        activeURLs
    }

    /// 应用启动时恢复已保存的 Security-Scoped Bookmarks
    func restoreAllBookmarks() {
        #if APP_STORE
        guard let stored = UserDefaults.standard.array(forKey: defaultsKey) as? [Data], !stored.isEmpty else {
            return
        }

        var refreshedData: [Data] = []
        var restoredURLs: [URL] = []

        for data in stored {
            var isStale = false
            do {
                let url = try URL(
                    resolvingBookmarkData: data,
                    options: [.withSecurityScope],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )
                if url.startAccessingSecurityScopedResource() {
                    restoredURLs.append(url)
                }
                if isStale, let fresh = try? url.bookmarkData(
                    options: .withSecurityScope,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                ) {
                    refreshedData.append(fresh)
                } else {
                    refreshedData.append(data)
                }
            } catch {
                continue
            }
        }

        activeURLs = restoredURLs
        if refreshedData.count != stored.count || !refreshedData.isEmpty {
            UserDefaults.standard.set(refreshedData, forKey: defaultsKey)
        }
        #endif
    }

    /// 首次在 App Store 沙盒环境下启动且尚未授权任何目录时，引导用户授权
    func promptInitialAccessIfNeeded(window: NSWindow?, onAuthorized: (() -> Void)? = nil) {
        #if APP_STORE
        if !activeURLs.isEmpty || UserDefaults.standard.bool(forKey: promptShownKey) {
            return
        }
        UserDefaults.standard.set(true, forKey: promptShownKey)

        let alert = NSAlert()
        alert.messageText = "授予文件夹访问权限".localized
        alert.informativeText = "由于 Mac App Store 安全沙盒限制，Maple 需要您授权访问磁盘目录（推荐直接选择您的用户主目录或常用文件夹），授权后即可自由浏览与管理文件。".localized
        alert.alertStyle = .informational
        alert.addButton(withTitle: "选择文件夹授权…".localized)
        alert.addButton(withTitle: "稍后再说".localized)

        let presentPanel = { [weak self] in
            self?.requestAccess(startingAt: self?.realHomeDirectoryURL, window: window) { url in
                if url != nil {
                    onAuthorized?()
                }
            }
        }

        if let window {
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn {
                    presentPanel()
                }
            }
        } else if alert.runModal() == .alertFirstButtonReturn {
            presentPanel()
        }
        #endif
    }

    /// 弹出系统面板让用户选择并持久化保存文件夹访问权限
    func requestAccess(startingAt directoryURL: URL? = nil, window: NSWindow? = nil, completion: ((URL?) -> Void)? = nil) {
        #if APP_STORE
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = "授权访问".localized
        panel.message = "请选择需要授予 Maple 访问权限的文件夹或磁盘".localized
        panel.directoryURL = directoryURL ?? realHomeDirectoryURL

        let handleResponse: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self = self, response == .OK, let url = panel.url else {
                completion?(nil)
                return
            }
            self.saveBookmark(for: url)
            completion?(url)
        }

        if let window {
            panel.beginSheetModal(for: window, completionHandler: handleResponse)
        } else {
            handleResponse(panel.runModal())
        }
        #else
        completion?(nil)
        #endif
    }

    func clearAllBookmarks() {
        #if APP_STORE
        for url in activeURLs {
            url.stopAccessingSecurityScopedResource()
        }
        activeURLs.removeAll()
        UserDefaults.standard.removeObject(forKey: defaultsKey)
        #endif
    }

    private func saveBookmark(for url: URL) {
        #if APP_STORE
        _ = url.startAccessingSecurityScopedResource()
        if !activeURLs.contains(where: { $0.standardizedFileURL == url.standardizedFileURL }) {
            activeURLs.append(url)
        }
        guard let data = try? url.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) else {
            return
        }
        var stored = (UserDefaults.standard.array(forKey: defaultsKey) as? [Data]) ?? []
        stored.append(data)
        UserDefaults.standard.set(stored, forKey: defaultsKey)
        #endif
    }
}
