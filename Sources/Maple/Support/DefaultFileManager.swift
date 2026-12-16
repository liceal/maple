import Foundation
import CoreServices
import AppKit

/// 默认文件管理器（Launch Services + 全局 NSFileViewer）管理与状态检测辅助类
enum DefaultFileManager {
    static let mapleBundleId = "com.liceal.maple"
    static let finderBundleId = "com.apple.finder"
    private static let fileViewerKey = "NSFileViewer" as CFString

    /// 当前系统 `public.folder` 的默认打开应用 Bundle Identifier
    static var currentDefaultHandler: String? {
        if let handler = LSCopyDefaultRoleHandlerForContentType("public.folder" as CFString, .all)?.takeRetainedValue() as String? {
            return handler
        }
        return nil
    }

    /// 检测 Maple 是否为当前系统的默认文件管理器（打开文件夹）
    static var isMapleDefault: Bool {
        guard let current = currentDefaultHandler else { return false }
        return current.caseInsensitiveCompare(mapleBundleId) == .orderedSame
    }

    /// 当前全局 `NSFileViewer`（控制第三方应用「在访达中显示 / Reveal in Finder」）
    static var currentFileViewer: String? {
        CFPreferencesCopyAppValue(fileViewerKey, kCFPreferencesAnyApplication) as? String
    }

    /// 检测第三方应用的「在访达中显示」是否已设置为由 Maple 接管
    static var isMapleFileViewer: Bool {
        guard let current = currentFileViewer else { return false }
        return current.caseInsensitiveCompare(mapleBundleId) == .orderedSame
    }

    /// 将 Maple 设为系统默认文件管理器（public.folder 与 public.directory）
    @discardableResult
    static func setAsDefault() -> Bool {
        let status1 = LSSetDefaultRoleHandlerForContentType("public.folder" as CFString, .all, mapleBundleId as CFString)
        let status2 = LSSetDefaultRoleHandlerForContentType("public.directory" as CFString, .all, mapleBundleId as CFString)
        let success = (status1 == noErr && status2 == noErr)
        NotificationCenter.default.post(name: .defaultFileManagerDidChange, object: nil)
        return success
    }

    /// 恢复系统访达（Finder）为默认文件管理器（同时还原全局 NSFileViewer）
    @discardableResult
    static func restoreFinder() -> Bool {
        let status1 = LSSetDefaultRoleHandlerForContentType("public.folder" as CFString, .all, finderBundleId as CFString)
        let status2 = LSSetDefaultRoleHandlerForContentType("public.directory" as CFString, .all, finderBundleId as CFString)
        if isMapleFileViewer {
            restoreFinderFileViewer()
        }
        let success = (status1 == noErr && status2 == noErr)
        NotificationCenter.default.post(name: .defaultFileManagerDidChange, object: nil)
        return success
    }

    /// 设置全局 `NSFileViewer` 为 Maple，使第三方应用的「在访达中显示」由 Maple 接管（等价于 `defaults write -g NSFileViewer -string com.liceal.maple`）
    @discardableResult
    static func setFileViewerAsMaple() -> Bool {
        updateFileViewer(mapleBundleId as CFString)
    }

    /// 恢复全局 `NSFileViewer` 为系统默认访达（等价于 `defaults delete -g NSFileViewer`）
    @discardableResult
    static func restoreFinderFileViewer() -> Bool {
        updateFileViewer(nil)
    }

    private static func updateFileViewer(_ value: CFString?) -> Bool {
        CFPreferencesSetValue(
            fileViewerKey,
            value,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        let ok = CFPreferencesSynchronize(
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        NotificationCenter.default.post(name: .defaultFileManagerDidChange, object: nil)
        return ok
    }
}
