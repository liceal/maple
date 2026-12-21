import AppKit
import Foundation

// MARK: - 清理项安全等级与知识识别器

enum CleanerSafetyLevel: Int {
    /// 纯缓存/日志/系统残留：删除后程序会自动重建，无数据丢失风险
    case safe
    /// 开发构建产物/包缓存：可完全重新下载或编译，但可能消耗网络或时间
    case rebuildable
    /// 用户文件/旧安装包/重复副本/废纸篓：请人工核对后再清理
    case review
    /// 疑似程序内部存储/代码仓库核心数据/数据库/虚拟机：高危慎删
    case caution

    var badgeTitle: String {
        switch self {
        case .safe:        return "安全可清".localized
        case .rebuildable: return "可重建".localized
        case .review:      return "请核对".localized
        case .caution:     return "疑似程序数据 · 慎删".localized
        }
    }

    var badgeColor: NSColor {
        switch self {
        case .safe:        return .systemGreen
        case .rebuildable: return .systemOrange
        case .review:      return .secondaryLabelColor
        case .caution:     return .systemRed
        }
    }
}

struct CleanerRecognition {
    let displayName: String
    let explanation: String
    let safetyLevel: CleanerSafetyLevel
    let appBundlePath: String?
    let isOrphanedApp: Bool
}

/// 清理项智能识别中心：
/// 1. 优先查内置高置信度知识库（系统服务、国产与常用软件、开发工具、常见文件类型）；
/// 2. 对 `com.xxx.yyy` 等反向域名目录，动态查询本机已安装 App 的真实名称与图标；
/// 3. 自动发现「原应用已卸载」的孤立残留缓存，让用户一眼看懂“它是干嘛的、能不能放心删”。
final class CleanerRecognizer {

    static let shared = CleanerRecognizer()

    private let lock = NSLock()
    private var bundleLookupCache: [String: (name: String, path: String)?] = [:]
    private var repoDirCache: [String: Bool] = [:]

    private init() {}

    /// 每次新一轮扫描前清空动态 App 查询缓存与代码仓库目录缓存，反映最新安装/卸载状态。
    func resetDynamicCache() {
        lock.lock()
        bundleLookupCache.removeAll(keepingCapacity: true)
        repoDirCache.removeAll(keepingCapacity: true)
        lock.unlock()
    }

    // MARK: - 内置高置信度系统/常见目录知识库

    private struct DirectoryProfile {
        let title: String
        let explanation: String
        let safety: CleanerSafetyLevel
        let bundleID: String?
    }

    private static let knownDirectories: [String: DirectoryProfile] = [
        // 系统与 Apple 服务缓存
        "GeoServices": DirectoryProfile(title: "Apple 地图离线缓存", explanation: "系统地图瓦片与地理定位缓存，清理后按需重新加载", safety: .safe, bundleID: "com.apple.Maps"),
        "com.apple.helpd": DirectoryProfile(title: "macOS 帮助索引缓存", explanation: "系统帮助中心搜索索引缓存", safety: .safe, bundleID: nil),
        "com.apple.Music": DirectoryProfile(title: "Apple Music 缓存", explanation: "音乐专辑封面与流媒体播放缓存", safety: .safe, bundleID: "com.apple.Music"),
        "com.apple.podcasts": DirectoryProfile(title: "Apple 播客缓存", explanation: "播客节目封面与临时音频缓冲", safety: .safe, bundleID: "com.apple.podcasts"),
        "com.apple.TV": DirectoryProfile(title: "Apple TV 缓存", explanation: "视频封面与播放临时缓冲", safety: .safe, bundleID: "com.apple.TV"),
        "com.apple.Preview": DirectoryProfile(title: "预览 App 缓存", explanation: "图片/PDF 预览生成的临时缓存", safety: .safe, bundleID: "com.apple.Preview"),
        "com.apple.Spotlight": DirectoryProfile(title: "聚焦搜索建议缓存", explanation: "Spotlight 网页与建议预览缓存", safety: .safe, bundleID: nil),
        "com.apple.iWork.Pages": DirectoryProfile(title: "Pages 文稿缓存", explanation: "模板预览与渲染缓存", safety: .safe, bundleID: "com.apple.iWork.Pages"),
        "com.apple.iWork.Numbers": DirectoryProfile(title: "Numbers 表格缓存", explanation: "模板预览与渲染缓存", safety: .safe, bundleID: "com.apple.iWork.Numbers"),
        "com.apple.iWork.Keynote": DirectoryProfile(title: "Keynote 讲演缓存", explanation: "模板预览与渲染缓存", safety: .safe, bundleID: "com.apple.iWork.Keynote"),
        "com.apple.dt.Xcode": DirectoryProfile(title: "Xcode 应用缓存", explanation: "Xcode 界面与文档索引缓存", safety: .rebuildable, bundleID: "com.apple.dt.Xcode"),
        "com.apple.AppStore": DirectoryProfile(title: "App Store 缓存", explanation: "商店页面图片与更新列表缓存", safety: .safe, bundleID: "com.apple.AppStore"),
        "com.apple.akd": DirectoryProfile(title: "Apple 认证服务缓存", explanation: "系统账户图标与配置缓存", safety: .safe, bundleID: nil),
        "com.apple.parsecd": DirectoryProfile(title: "Siri 搜索建议缓存", explanation: "Siri 知识图谱与网络建议缓存", safety: .safe, bundleID: nil),
        "com.apple.nsservicescache": DirectoryProfile(title: "系统服务菜单缓存", explanation: "右键服务扩展列表缓存", safety: .safe, bundleID: nil),
        "com.apple.proactive.eventtracker": DirectoryProfile(title: "Siri 建议统计缓存", explanation: "本地使用习惯预测临时数据", safety: .safe, bundleID: nil),
        "com.apple.passd": DirectoryProfile(title: "钱包卡片缓存", explanation: "Apple Wallet 卡面素材缓存", safety: .safe, bundleID: nil),
        "com.apple.gamed": DirectoryProfile(title: "Game Center 缓存", explanation: "游戏中心头像与排行榜缓存", safety: .safe, bundleID: nil),
        "com.apple.weather": DirectoryProfile(title: "天气 App 缓存", explanation: "天气图标与历史预报缓存", safety: .safe, bundleID: "com.apple.weather"),
        "com.apple.stocks": DirectoryProfile(title: "股市 App 缓存", explanation: "行情走势与新闻预览缓存", safety: .safe, bundleID: "com.apple.stocks"),
        "com.apple.news": DirectoryProfile(title: "Apple News 缓存", explanation: "新闻图片与离线排版缓存", safety: .safe, bundleID: "com.apple.news"),
        "com.apple.Notes": DirectoryProfile(title: "备忘录渲染缓存", explanation: "附件缩略图与排版缓存（不影响笔记内容）", safety: .safe, bundleID: "com.apple.Notes"),
        "com.apple.mail": DirectoryProfile(title: "邮件附件预览缓存", explanation: "邮件图片预览临时缓存（不影响邮件本体）", safety: .safe, bundleID: "com.apple.mail"),
        "com.apple.finder": DirectoryProfile(title: "访达临时缓存", explanation: "访达图标预览临时缓存", safety: .safe, bundleID: "com.apple.finder"),
        "FamilyCircle": DirectoryProfile(title: "家人共享头像缓存", explanation: "iCloud 家庭成员头像缓存", safety: .safe, bundleID: nil),
        "DiagnosticReports": DirectoryProfile(title: "系统崩溃诊断报告", explanation: "历史应用闪退日志（.ips / .crash），可安全清理", safety: .safe, bundleID: nil),
        "CrashReporter": DirectoryProfile(title: "崩溃日志", explanation: "历史应用崩溃记录文件，可安全清理", safety: .safe, bundleID: nil),
        "CoreSimulator": DirectoryProfile(title: "iOS 模拟器日志", explanation: "Xcode 模拟器运行日志，可安全清理", safety: .safe, bundleID: "com.apple.dt.Xcode"),

        // 常见浏览器
        "Google": DirectoryProfile(title: "Google / Chrome 缓存", explanation: "Chrome 网页磁盘与脚本缓存（不影响书签/密码）", safety: .safe, bundleID: "com.google.Chrome"),
        "com.google.Chrome": DirectoryProfile(title: "Google Chrome 缓存", explanation: "浏览器网页图片与脚本缓存（不影响书签/密码）", safety: .safe, bundleID: "com.google.Chrome"),
        "Microsoft Edge": DirectoryProfile(title: "Microsoft Edge 缓存", explanation: "浏览器网页磁盘缓存（不影响书签/密码）", safety: .safe, bundleID: "com.microsoft.edgemac"),
        "com.microsoft.edgemac": DirectoryProfile(title: "Microsoft Edge 缓存", explanation: "浏览器网页磁盘缓存（不影响书签/密码）", safety: .safe, bundleID: "com.microsoft.edgemac"),
        "Firefox": DirectoryProfile(title: "Firefox 缓存", explanation: "火狐浏览器网页与媒体缓存（不影响书签/密码）", safety: .safe, bundleID: "org.mozilla.firefox"),
        "org.mozilla.firefox": DirectoryProfile(title: "Firefox 缓存", explanation: "火狐浏览器网页与媒体缓存（不影响书签/密码）", safety: .safe, bundleID: "org.mozilla.firefox"),
        "Arc": DirectoryProfile(title: "Arc 浏览器缓存", explanation: "Arc 网页与渲染缓存（不影响空间/书签）", safety: .safe, bundleID: "company.thebrowser.Browser"),
        "company.thebrowser.Browser": DirectoryProfile(title: "Arc 浏览器缓存", explanation: "Arc 网页与渲染缓存（不影响空间/书签）", safety: .safe, bundleID: "company.thebrowser.Browser"),
        "BraveSoftware": DirectoryProfile(title: "Brave 浏览器缓存", explanation: "Brave 网页磁盘缓存（不影响书签/密码）", safety: .safe, bundleID: "com.brave.Browser"),

        // 常见社交与国产软件
        "com.tencent.xinWeChat": DirectoryProfile(title: "微信缓存", explanation: "微信程序临时与网页缓存（不影响聊天记录）", safety: .safe, bundleID: "com.tencent.xinWeChat"),
        "com.tencent.qq": DirectoryProfile(title: "QQ 缓存", explanation: "QQ 程序临时与图片预览缓存（不影响聊天记录）", safety: .safe, bundleID: "com.tencent.qq"),
        "com.tencent.WeWorkMac": DirectoryProfile(title: "企业微信缓存", explanation: "企业微信程序与网页缓存（不影响聊天记录）", safety: .safe, bundleID: "com.tencent.WeWorkMac"),
        "com.alibaba.DingTalkMac": DirectoryProfile(title: "钉钉缓存", explanation: "钉钉程序与内嵌网页缓存（不影响聊天记录）", safety: .safe, bundleID: "com.alibaba.DingTalkMac"),
        "com.electron.lark": DirectoryProfile(title: "飞书缓存", explanation: "飞书程序与文档渲染缓存（不影响云端数据）", safety: .safe, bundleID: "com.electron.lark"),
        "com.bytedance.feishu": DirectoryProfile(title: "飞书缓存", explanation: "飞书程序与文档渲染缓存（不影响云端数据）", safety: .safe, bundleID: "com.bytedance.feishu"),
        "ru.keepcoder.Telegram": DirectoryProfile(title: "Telegram 缓存", explanation: "Telegram 媒体与界面临时缓存（云端消息可重新同步）", safety: .safe, bundleID: "ru.keepcoder.Telegram"),
        "com.hnc.Discord": DirectoryProfile(title: "Discord 缓存", explanation: "Discord 图片与网页渲染缓存", safety: .safe, bundleID: "com.hnc.Discord"),
        "com.tinyspeck.slackmacgap": DirectoryProfile(title: "Slack 缓存", explanation: "Slack 工作区界面与媒体缓存", safety: .safe, bundleID: "com.tinyspeck.slackmacgap"),

        // 影音、办公与创作工具
        "com.netease.163music": DirectoryProfile(title: "网易云音乐缓存", explanation: "在线试听音频与封面缓存", safety: .safe, bundleID: "com.netease.163music"),
        "com.tencent.QQMusicMac": DirectoryProfile(title: "QQ 音乐缓存", explanation: "在线试听音频与封面缓存", safety: .safe, bundleID: "com.tencent.QQMusicMac"),
        "com.spotify.client": DirectoryProfile(title: "Spotify 缓存", explanation: "流媒体音乐播放缓冲与封面缓存", safety: .safe, bundleID: "com.spotify.client"),
        "tv.danmaku.bili": DirectoryProfile(title: "哔哩哔哩缓存", explanation: "B 站客户端图片与临时视频缓冲", safety: .safe, bundleID: "tv.danmaku.bili"),
        "com.baidu.BaiduNetdisk-mac": DirectoryProfile(title: "百度网盘缓存", explanation: "网盘预览缩略图与程序临时缓存", safety: .safe, bundleID: "com.baidu.BaiduNetdisk-mac"),
        "com.microsoft.VSCode": DirectoryProfile(title: "VS Code 缓存", explanation: "编辑器渲染与扩展界面缓存（不影响配置与插件）", safety: .safe, bundleID: "com.microsoft.VSCode"),
        "com.todesktop.230313mzl4w4u92": DirectoryProfile(title: "Cursor 缓存", explanation: "Cursor 编辑器渲染与临时缓存", safety: .safe, bundleID: "com.todesktop.230313mzl4w4u92"),
        "JetBrains": DirectoryProfile(title: "JetBrains IDE 缓存", explanation: "IDEA / PyCharm / WebStorm 索引与系统缓存（重启后自动重建）", safety: .rebuildable, bundleID: nil),
        "Adobe": DirectoryProfile(title: "Adobe 应用缓存", explanation: "Photoshop / Premiere 等临时媒体与预览缓存", safety: .safe, bundleID: nil),
        "com.lemon.lvpro": DirectoryProfile(title: "剪映专业版缓存", explanation: "剪辑预览渲染与素材缩略图缓存", safety: .safe, bundleID: "com.lemon.lvpro"),
        "notion.id": DirectoryProfile(title: "Notion 缓存", explanation: "Notion 客户端本地渲染缓存（数据在云端）", safety: .safe, bundleID: "notion.id"),
        "com.figma.Desktop": DirectoryProfile(title: "Figma 缓存", explanation: "Figma 画布字体与渲染缓存（文件在云端）", safety: .safe, bundleID: "com.figma.Desktop"),
        "com.valvesoftware.steam": DirectoryProfile(title: "Steam 客户端缓存", explanation: "商店网页与社区图片缓存（不影响已安装游戏）", safety: .safe, bundleID: "com.valvesoftware.steam"),
        "com.docker.docker": DirectoryProfile(title: "Docker Desktop 缓存", explanation: "Docker 客户端界面与日志缓存（不影响镜像容器）", safety: .safe, bundleID: "com.docker.docker"),
        "Squirrel": DirectoryProfile(title: "自动更新临时安装包", explanation: "Electron 应用自动更新遗留的临时解压包", safety: .safe, bundleID: nil),
        "org.sparkle-project.Sparkle": DirectoryProfile(title: "Sparkle 更新缓存", explanation: "macOS 软件自动更新下载的历史安装包", safety: .safe, bundleID: nil),

        // 常见开发包缓存目录名（如果出现在 ~/Library/Caches 里也识别）
        "Homebrew": DirectoryProfile(title: "Homebrew 下载缓存", explanation: "brew 安装软件时缓存的历史安装包，可安全清理", safety: .rebuildable, bundleID: nil),
        "pip": DirectoryProfile(title: "Python pip 缓存", explanation: "pip 下载的 .whl / .tar.gz 安装包缓存", safety: .rebuildable, bundleID: nil),
        "Yarn": DirectoryProfile(title: "Yarn 包缓存", explanation: "Node.js Yarn 全局下载包缓存", safety: .rebuildable, bundleID: nil),
        "pnpm": DirectoryProfile(title: "pnpm 存储缓存", explanation: "Node.js pnpm 全局包缓存", safety: .rebuildable, bundleID: nil),
        "CocoaPods": DirectoryProfile(title: "CocoaPods 缓存", explanation: "iOS/macOS 第三方库本地下载缓存", safety: .rebuildable, bundleID: nil),
        "org.swift.swiftpm": DirectoryProfile(title: "SwiftPM 包缓存", explanation: "Swift Package Manager 依赖仓库缓存", safety: .rebuildable, bundleID: nil),
        "go-build": DirectoryProfile(title: "Go 编译缓存", explanation: "Go 语言增量编译中间产物缓存", safety: .rebuildable, bundleID: nil),
        "pypoetry": DirectoryProfile(title: "Python Poetry 缓存", explanation: "Poetry 依赖包与元数据缓存", safety: .rebuildable, bundleID: nil),
        "typescript": DirectoryProfile(title: "TypeScript 缓存", explanation: "TypeScript 自动类型声明 (@types) 缓存", safety: .rebuildable, bundleID: nil),
        "ms-playwright": DirectoryProfile(title: "Playwright 浏览器缓存", explanation: "自动化测试下载的 Chromium/WebKit 内核", safety: .rebuildable, bundleID: nil),
        "Cypress": DirectoryProfile(title: "Cypress 测试缓存", explanation: "Cypress 端到端测试运行程序缓存", safety: .rebuildable, bundleID: nil),
        "electron": DirectoryProfile(title: "Electron 二进制缓存", explanation: "Electron 框架构建下载的预编译包", safety: .rebuildable, bundleID: nil),
        "node-gyp": DirectoryProfile(title: "node-gyp 头文件缓存", explanation: "Node 原生模块编译所需的头文件缓存", safety: .rebuildable, bundleID: nil)
    ]

    /// 常见大文件/安装包后缀说明（让用户在大文件雷达/重复文件里一眼看懂文件用途）
    private static let knownFileExtensions: [String: String] = [
        "dmg": "macOS 磁盘镜像（常见于软件安装包）",
        "pkg": "macOS 安装程序包",
        "mpkg": "macOS 复合安装包",
        "iso": "光盘 / 系统镜像文件",
        "ipsw": "iPhone / iPad 系统固件包",
        "ipa": "iOS 应用安装包",
        "apk": "Android 应用安装包",
        "xip": "Apple 签名压缩包（常见于 Xcode 下载包）",
        "zip": "ZIP 压缩归档",
        "rar": "RAR 压缩归档",
        "7z": "7-Zip 高压缩归档",
        "tar": "TAR 打包归档",
        "gz": "GZip 压缩包",
        "tgz": "TAR.GZ 压缩包",
        "xz": "XZ 压缩包",
        "mp4": "MP4 视频文件",
        "mov": "QuickTime / 录屏视频",
        "mkv": "MKV 高清视频",
        "avi": "AVI 视频文件",
        "flv": "FLV 视频文件",
        "webm": "WebM 视频文件",
        "wav": "无损 WAV 音频",
        "flac": "无损 FLAC 音频",
        "mp3": "MP3 音频文件",
        "psd": "Photoshop 设计源文件",
        "psb": "Photoshop 大型设计稿",
        "ai": "Illustrator 矢量源文件",
        "sketch": "Sketch 设计稿",
        "fig": "Figma 本地导出文件",
        "aep": "After Effects 工程文件",
        "prproj": "Premiere Pro 剪辑工程",
        "fcpxml": "Final Cut Pro 工程文件",
        "blend": "Blender 3D 模型工程",
        "vmdk": "虚拟机磁盘镜像 (VMware)",
        "vdi": "虚拟机磁盘镜像 (VirtualBox)",
        "qcow2": "虚拟机磁盘镜像 (QEMU/UTM)",
        "pvm": "Parallels 虚拟机文件",
        "gguf": "本地 AI 大模型权重文件",
        "safetensors": "AI 模型权重文件",
        "onnx": "ONNX 机器学习模型",
        "pt": "PyTorch 模型权重文件",
        "ckpt": "AI 模型检查点文件",
        "bin": "二进制数据 / 模型镜像",
        "log": "程序运行日志文件",
        "ips": "macOS 诊断崩溃日志",
        "crash": "macOS 崩溃日志",
        "sql": "SQL 数据库导出脚本",
        "sqlite": "SQLite 数据库文件",
        "db": "本地数据库文件",
        "pdf": "PDF 文档",
        "pptx": "PowerPoint 演示文稿",
        "key": "Keynote 演示文稿",
        "raw": "相机无损 RAW 照片",
        "dng": "相机 RAW 原始照片",
        "cr2": "佳能 RAW 原始照片",
        "nef": "尼康 RAW 原始照片",
        "arw": "索尼 RAW 原始照片"
    ]

    // MARK: - 识别接口

    /// 识别 `~/Library/Caches` 或 `~/Library/Logs` 下的条目（结合静态知识库 + 动态反查已安装 App + 孤立卸载检测）。
    func recognizeLibraryEntry(name: String, url: URL, isLog: Bool) -> CleanerRecognition {
        // 1. 优先命中精确知识库
        if let profile = Self.knownDirectories[name] {
            let appInfo = profile.bundleID.flatMap { lookupInstalledApp(bundleID: $0) }
            let suffix = isLog ? "日志".localized : ""
            let display = suffix.isEmpty ? profile.title.localized : "\(profile.title.localized) · \(suffix)"
            return CleanerRecognition(
                displayName: display,
                explanation: profile.explanation.localized,
                safetyLevel: profile.safety,
                appBundlePath: appInfo?.path,
                isOrphanedApp: false
            )
        }

        // 2. 尝试匹配反向域名 Bundle ID（如 com.company.AppName）
        if looksLikeBundleID(name) {
            if let app = lookupInstalledApp(bundleID: name) {
                let kind = isLog ? "运行日志".localized : "应用缓存".localized
                return CleanerRecognition(
                    displayName: "\(app.name) · \(kind)",
                    explanation: String(format: "%@ 产生的%@，清理后不影响软件正常使用".localized, app.name, kind),
                    safetyLevel: .safe,
                    appBundlePath: app.path,
                    isOrphanedApp: false
                )
            }
            // 未找到对应已安装 App：区分 Apple 系统服务 vs 已卸载的第三方应用
            if name.hasPrefix("com.apple.") {
                let shortService = name.replacingOccurrences(of: "com.apple.", with: "")
                return CleanerRecognition(
                    displayName: String(format: "Apple 系统服务 (%@)".localized, shortService),
                    explanation: isLog
                        ? "macOS 系统组件历史日志，可安全清理".localized
                        : "macOS 系统组件临时缓存，清理后按需自动重建".localized,
                    safetyLevel: .safe,
                    appBundlePath: nil,
                    isOrphanedApp: false
                )
            }
            // 第三方反向域名且本机未安装（排除常见 Helper / Updater 子后缀误判）
            let baseID = stripHelperSuffix(name)
            if baseID != name, let parentApp = lookupInstalledApp(bundleID: baseID) {
                let kind = isLog ? "辅助进程日志".localized : "辅助进程缓存".localized
                return CleanerRecognition(
                    displayName: "\(parentApp.name) · \(kind)",
                    explanation: String(format: "%@ 的后台辅助组件缓存，可安全清理".localized, parentApp.name),
                    safetyLevel: .safe,
                    appBundlePath: parentApp.path,
                    isOrphanedApp: false
                )
            }
            return CleanerRecognition(
                displayName: name,
                explanation: "本机未找到对应主程序，疑似已卸载应用的残留缓存".localized,
                safetyLevel: .safe,
                appBundlePath: nil,
                isOrphanedApp: true
            )
        }

        // 3. 普通目录名（例如 "Slack"、"Cursor"、"BaiduNetdisk"），尝试与常见已安装 App 匹配
        if let appPath = findInstalledAppByName(name) {
            let appName = FileManager.default.displayName(atPath: appPath)
            let kind = isLog ? "运行日志".localized : "应用缓存".localized
            return CleanerRecognition(
                displayName: "\(appName) · \(kind)",
                explanation: String(format: "%@ 产生的%@，清理后不影响软件正常使用".localized, appName, kind),
                safetyLevel: .safe,
                appBundlePath: appPath,
                isOrphanedApp: false
            )
        }

        // 4. 兜底说明
        return CleanerRecognition(
            displayName: name,
            explanation: isLog ? "应用历史运行日志，可安全清理".localized : "应用临时缓存数据，清理后按需重建".localized,
            safetyLevel: .safe,
            appBundlePath: nil,
            isOrphanedApp: false
        )
    }

    /// 识别常用项目内开发构建目录名
    func recognizeProjectDevDir(dirName: String, parentName: String) -> CleanerRecognition {
        let desc: String
        switch dirName {
        case "node_modules":  desc = "Node.js 项目依赖包（可通过 npm / yarn / pnpm install 恢复）"
        case ".build":        desc = "Swift Package Manager 编译产物（swift build 自动重建）"
        case "Pods":          desc = "CocoaPods 第三方依赖（pod install 自动恢复）"
        case "DerivedData":   desc = "Xcode 项目编译派生数据（重新构建自动生成）"
        case "target":        desc = "Rust Cargo 编译产物（cargo build 自动重建）"
        case "__pycache__":   desc = "Python 字节码缓存（运行 Python 时自动重建）"
        case ".pytest_cache": desc = "Pytest 测试缓存目录"
        case ".mypy_cache":   desc = "Mypy 静态类型检查缓存"
        case ".next":         desc = "Next.js 构建输出缓存"
        case ".nuxt":         desc = "Nuxt 构建输出缓存"
        case ".turbo":        desc = "Turborepo 增量构建缓存"
        case ".parcel-cache": desc = "Parcel 打包器缓存"
        case ".dart_tool":    desc = "Dart / Flutter 构建工具缓存"
        default:              desc = "可重建的项目构建缓存目录"
        }
        return CleanerRecognition(
            displayName: "\(parentName)/\(dirName)",
            explanation: desc.localized,
            safetyLevel: .rebuildable,
            appBundlePath: nil,
            isOrphanedApp: false
        )
    }

    /// 识别普通文件用途（用于大文件雷达、旧安装包、废纸篓等）
    func fileTypeExplanation(for url: URL, isDirectory: Bool) -> String {
        if isDirectory {
            let ext = url.pathExtension.lowercased()
            if ext == "app" { return "macOS 应用程序包".localized }
            if ext == "xcodeproj" || ext == "xcworkspace" { return "Xcode 工程项目".localized }
            if ext == "pvm" { return "Parallels 虚拟机文件".localized }
            return "文件夹".localized
        }
        let name = url.lastPathComponent
        if name == ".DS_Store" {
            return "访达窗口视图布局记录，删除后会自动重建".localized
        }
        if name.hasPrefix("._") {
            return "macOS 跨文件系统元数据副本，可安全清理".localized
        }
        let ext = url.pathExtension.lowercased()
        if let known = Self.knownFileExtensions[ext] {
            return known.localized
        }
        if let typeDesc = try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey]).localizedTypeDescription,
           !typeDesc.isEmpty {
            return typeDesc
        }
        return "文件".localized
    }

    /// 判断路径是否位于常见代码仓库目录内（向上回溯最多 16 层，按目录记忆化缓存避免重复 syscall）
    func isInsideCodeRepository(_ url: URL) -> Bool {
        let fm = FileManager.default
        let repoMarkers = [".git", "package.json", "Cargo.toml", "Package.swift", "go.mod", "pyproject.toml", "pom.xml", "build.gradle"]
        let homePath = fm.homeDirectoryForCurrentUser.standardizedFileURL.path
        var cursor = url.deletingLastPathComponent()
        var visitedDirs: [String] = []
        var found = false

        for _ in 0..<16 {
            let curPath = cursor.standardizedFileURL.path
            if curPath == "/" || curPath == homePath || curPath.isEmpty { break }

            lock.lock()
            let cached = repoDirCache[curPath]
            lock.unlock()
            if let cached {
                found = cached
                break
            }

            visitedDirs.append(curPath)
            if repoMarkers.contains(where: { fm.fileExists(atPath: cursor.appendingPathComponent($0).path) }) {
                found = true
                break
            }
            let parent = cursor.deletingLastPathComponent()
            if parent.path == curPath { break }
            cursor = parent
        }

        if !visitedDirs.isEmpty {
            lock.lock()
            for dir in visitedDirs {
                repoDirCache[dir] = found
            }
            lock.unlock()
        }
        return found
    }

    /// 校验是否为真正的 macOS AppleDouble 元数据文件（魔数 `0x00051607` 或存在去掉 `._` 的同名兄弟文件）
    func isValidAppleDoubleFile(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        guard name.hasPrefix("._"), name.count > 2 else { return false }
        let siblingName = String(name.dropFirst(2))
        let siblingURL = url.deletingLastPathComponent().appendingPathComponent(siblingName)
        if FileManager.default.fileExists(atPath: siblingURL.path) {
            return true
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 4), head.count == 4 else { return false }
        let bytes = [UInt8](head)
        return bytes == [0x00, 0x05, 0x16, 0x07]
    }

    /// 识别大文件雷达条目的安全等级与风险提示：
    /// 绝不以“无标签”暗示可删——对代码仓库内部文件、无后缀长哈希存储块、数据库/虚拟机文件主动标红警示。
    func assessLargeFile(url: URL, ageTag: String) -> (safety: CleanerSafetyLevel, explanation: String, badge: String) {
        let name = url.lastPathComponent
        let ext = url.pathExtension.lowercased()

        let cautionExtensions: Set<String> = [
            "sqlite", "sqlite3", "db", "ldb", "sst", "wal", "realm",
            "vmdk", "vdi", "qcow2", "pvm", "sparsebundle", "sparseimage", "vhd", "vhdx"
        ]
        let isLongHexBlob = ext.isEmpty && name.count >= 24 && name.allSatisfy { $0.isHexDigit }
        let inCodeRepo = isInsideCodeRepository(url)

        if isLongHexBlob {
            let reason = inCodeRepo
                ? "位于代码仓库内 · 无后缀哈希存储块（疑似程序本地数据，请勿随意删除）".localized
                : "无后缀哈希数据块（疑似软件内部存储或缓存数据库，请先确认所属程序）".localized
            return (.caution, reason, CleanerSafetyLevel.caution.badgeTitle)
        }

        if cautionExtensions.contains(ext) {
            let base = fileTypeExplanation(for: url, isDirectory: false)
            let reason = String(format: "%@（删除可能导致对应软件或虚拟机数据丢失）".localized, base)
            return (.caution, reason, CleanerSafetyLevel.caution.badgeTitle)
        }

        if inCodeRepo {
            let base = fileTypeExplanation(for: url, isDirectory: false)
            let reason = String(format: "位于代码项目内 · %@（请确认非项目依赖或数据文件）".localized, base)
            return (.caution, reason, CleanerSafetyLevel.caution.badgeTitle)
        }

        let base = fileTypeExplanation(for: url, isDirectory: false)
        return (.review, base, ageTag)
    }

    /// 判断 `~/Library/Caches` / `Logs` / `Saved Application State` / `HTTPStorages` 中的目录是否属于已卸载应用
    func isOrphanedBundleDirectory(name: String) -> Bool {
        var candidateID = name
        if candidateID.hasSuffix(".savedState") {
            candidateID = String(candidateID.dropLast(".savedState".count))
        }
        guard looksLikeBundleID(candidateID), !candidateID.hasPrefix("com.apple.") else { return false }
        if lookupInstalledApp(bundleID: candidateID) != nil { return false }
        let baseID = stripHelperSuffix(candidateID)
        if baseID != candidateID && lookupInstalledApp(bundleID: baseID) != nil { return false }
        return true
    }

    /// 查找本机已安装的指定 Bundle ID 应用路径
    func lookupInstalledApp(bundleID: String) -> (name: String, path: String)? {
        lock.lock()
        if let cached = bundleLookupCache[bundleID] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let resolved: (name: String, path: String)?
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let display = FileManager.default.displayName(atPath: appURL.path)
            let cleanName = display.hasSuffix(".app") ? String(display.dropLast(4)) : display
            resolved = (cleanName, appURL.path)
        } else {
            resolved = nil
        }

        lock.lock()
        bundleLookupCache[bundleID] = resolved
        lock.unlock()
        return resolved
    }

    // MARK: - 内部辅助

    private func looksLikeBundleID(_ name: String) -> Bool {
        let prefixes = ["com.", "org.", "io.", "net.", "cn.", "me.", "app.", "dev.", "tv.", "ru.", "jp.", "co.", "company."]
        guard prefixes.contains(where: { name.hasPrefix($0) }) else { return false }
        return name.split(separator: ".").count >= 3
    }

    private func stripHelperSuffix(_ id: String) -> String {
        let suffixes = [
            ".ShipIt", ".helper", ".Helper", ".renderer", ".Renderer",
            ".updater", ".Updater", ".Cache", ".cache", ".gpu", ".GPU",
            ".agent", ".Agent", ".daemon", ".Daemon", ".service", ".Service",
            ".xpc", ".XPC", ".extension", ".Extension", ".AppEx",
            ".ShareExtension", ".FinderSync", ".Widget", ".LoginItem",
            ".AutoUpdate", ".crashpad"
        ]
        for s in suffixes where id.hasSuffix(s) {
            return String(id.dropLast(s.count))
        }
        return id
    }

    private func findInstalledAppByName(_ name: String) -> String? {
        let fm = FileManager.default
        let candidates = [
            "/Applications/\(name).app",
            "\(fm.homeDirectoryForCurrentUser.path)/Applications/\(name).app"
        ]
        return candidates.first { fm.fileExists(atPath: $0) }
    }
}
