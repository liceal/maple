#if DEBUG
import Foundation

/// 仅在 Debug 构建下通过 `Maple --run-cleaner-self-test` 触发的清理引擎与缓存自动化自检。
enum CleanerSelfTest {
    static func runAndExit() -> Never {
        var failures: [String] = []

        func expect(_ condition: Bool, _ label: String) {
            if condition {
                print("PASS: \(label)")
            } else {
                print("FAIL: \(label)")
                failures.append(label)
            }
        }

        let fm = FileManager.default
        let tmpRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("maple-cleaner-selftest-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmpRoot) }

        do {
            try fm.createDirectory(at: tmpRoot, withIntermediateDirectories: true)

            // 1. CleanerScanCache 持久化、命中、失效与清空测试
            let cacheURL = tmpRoot.appendingPathComponent("hash-cache.tsv")
            let cache1 = CleanerScanCache(cacheURL: cacheURL)
            let sampleDate = Date(timeIntervalSince1970: 1_700_000_000)
            let fakeHash = String(repeating: "a", count: 64)
            cache1.loadIfNeeded()
            cache1.storeHash(fakeHash, path: "/tmp/sample\tfile.bin", size: 12345, mtime: sampleDate)
            cache1.flushToDisk()
            expect(fm.fileExists(atPath: cacheURL.path), "Cache writes TSV file to disk")

            let cache2 = CleanerScanCache(cacheURL: cacheURL)
            cache2.loadIfNeeded()
            expect(cache2.cachedHash(path: "/tmp/sample\tfile.bin", size: 12345, mtime: sampleDate) == fakeHash, "Cache hits after reload with escaped tab path")
            expect(cache2.cachedHash(path: "/tmp/sample\tfile.bin", size: 99999, mtime: sampleDate) == nil, "Cache invalidates when size changes")
            expect(cache2.cachedHash(path: "/tmp/sample\tfile.bin", size: 12345, mtime: sampleDate.addingTimeInterval(2)) == nil, "Cache invalidates when mtime changes")
            cache2.clearAll()
            expect(cache2.entryCount == 0 && !fm.fileExists(atPath: cacheURL.path), "Cache clearAll removes entries and disk file")

            // 2. CleanerSafetyGuard 关键路径保护测试
            let home = fm.homeDirectoryForCurrentUser.path
            expect(!CleanerSafetyGuard.isSafeToDelete(URL(fileURLWithPath: "\(home)/.ssh/id_rsa")), "SafetyGuard blocks ~/.ssh/id_rsa")
            expect(!CleanerSafetyGuard.isSafeToDelete(URL(fileURLWithPath: "\(home)/Library/Keychains/login.keychain-db")), "SafetyGuard blocks Keychains")
            expect(!CleanerSafetyGuard.isSafeToDelete(URL(fileURLWithPath: "\(home)/Library/Mobile Documents/com~apple~CloudDocs/test.txt")), "SafetyGuard blocks iCloud Drive subtree")
            expect(!CleanerSafetyGuard.isSafeToDelete(URL(fileURLWithPath: "\(home)/Library/CloudStorage/Drive/test.txt")), "SafetyGuard blocks CloudStorage subtree")
            expect(!CleanerSafetyGuard.isSafeToDelete(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")), "SafetyGuard blocks /System")
            expect(CleanerSafetyGuard.isSafeToDelete(tmpRoot.appendingPathComponent("safe.tmp")), "SafetyGuard allows normal temp file")

            // 3. isDirectoryEmptyFast & 10 层深度代码仓库识别测试
            let scanDir = tmpRoot.appendingPathComponent("scan", isDirectory: true)
            let dirA = scanDir.appendingPathComponent("a", isDirectory: true)
            let dirB = scanDir.appendingPathComponent("b", isDirectory: true)
            let dirC = scanDir.appendingPathComponent("c", isDirectory: true)
            let newEmpty = scanDir.appendingPathComponent("new_empty", isDirectory: true)
            let oldEmpty = scanDir.appendingPathComponent("old_empty", isDirectory: true)
            let nodeModules = dirA.appendingPathComponent("node_modules", isDirectory: true)

            for d in [dirA, dirB, dirC, newEmpty, oldEmpty, nodeModules] {
                try fm.createDirectory(at: d, withIntermediateDirectories: true)
            }
            expect(CleanerEngine.isDirectoryEmptyFast(atPath: newEmpty.path), "isDirectoryEmptyFast returns true for empty dir")
            expect(!CleanerEngine.isDirectoryEmptyFast(atPath: scanDir.path), "isDirectoryEmptyFast returns false for non-empty dir")

            let repoRoot = tmpRoot.appendingPathComponent("deep_repo", isDirectory: true)
            try fm.createDirectory(at: repoRoot.appendingPathComponent(".git"), withIntermediateDirectories: true)
            var deepDir = repoRoot
            for i in 1...10 {
                deepDir = deepDir.appendingPathComponent("lvl\(i)", isDirectory: true)
            }
            try fm.createDirectory(at: deepDir, withIntermediateDirectories: true)
            let deepFile = deepDir.appendingPathComponent("data.bin")
            try Data([0x01]).write(to: deepFile)
            CleanerRecognizer.shared.resetDynamicCache()
            expect(CleanerRecognizer.shared.isInsideCodeRepository(deepFile), "isInsideCodeRepository detects 10-level deep file inside repo")
            expect(!CleanerRecognizer.shared.isInsideCodeRepository(scanDir.appendingPathComponent("outside.bin")), "isInsideCodeRepository returns false outside repo")

            let tenDaysAgo = Date().addingTimeInterval(-10 * 86400)
            try fm.setAttributes([.modificationDate: tenDaysAgo], ofItemAtPath: oldEmpty.path)

            // 相同 256 KB 文件（a/dup.bin, b/dup.bin）+ 硬链接（c/dup_hardlink.bin）
            let dupData = Data((0..<(256 * 1024)).map { UInt8($0 % 251) })
            let dupA = dirA.appendingPathComponent("dup.bin")
            let dupB = dirB.appendingPathComponent("dup.bin")
            let dupHard = dirC.appendingPathComponent("dup_hardlink.bin")
            try dupData.write(to: dupA)
            try dupData.write(to: dupB)
            try fm.linkItem(at: dupA, to: dupHard)

            // 首尾 8KB 相同但中间不同（三点抽样哈希必须直接区分，不得判为重复）
            var mid1 = Data(repeating: 0x41, count: 256 * 1024)
            var mid2 = Data(repeating: 0x41, count: 256 * 1024)
            mid1[128 * 1024] = 0x11
            mid2[128 * 1024] = 0x22
            try mid1.write(to: dirA.appendingPathComponent("diffmid1.bin"))
            try mid2.write(to: dirB.appendingPathComponent("diffmid2.bin"))

            // .DS_Store & > 1MB node_modules
            try Data(repeating: 0x00, count: 6148).write(to: scanDir.appendingPathComponent(".DS_Store"))
            try Data(repeating: 0x55, count: 1200 * 1024).write(to: nodeModules.appendingPathComponent("bundle.js"))

            let testCacheURL = tmpRoot.appendingPathComponent("dup-cache.tsv")
            let pass1Cache = CleanerScanCache(cacheURL: testCacheURL)

            // 4. 端到端 `.currentFolder` 扫描（验证严格限定范围后毫秒级完成 + 无无关全局项）
            func runEndToEndFolderScan(cache: CleanerScanCache) -> CleanerScanReport? {
                var report: CleanerScanReport?
                var done = false
                CleanerEngine.shared.scan(
                    scope: .currentFolder(scanDir),
                    token: CleanerCancellationToken(),
                    hashCache: cache,
                    onProgress: { _ in },
                    onComplete: {
                        report = $0
                        done = true
                    }
                )
                let deadline = Date().addingTimeInterval(10)
                while !done && Date() < deadline {
                    RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
                }
                return report
            }

            let t1Start = CFAbsoluteTimeGetCurrent()
            guard let r1 = runEndToEndFolderScan(cache: pass1Cache) else {
                expect(false, "Pass 1 end-to-end currentFolder scan completed within 10s")
                exit(1)
            }
            let t1 = CFAbsoluteTimeGetCurrent() - t1Start
            print(String(format: "INFO: Pass 1 end-to-end elapsed = %.3fs, cache entries = %d, misses = %d, hits = %d", t1, pass1Cache.entryCount, pass1Cache.sessionMisses, pass1Cache.sessionHits))

            let appItems1 = r1.results.first { $0.category == .appData }?.items ?? []
            let trashItems1 = r1.results.first { $0.category == .trash }?.items ?? []
            expect(appItems1.isEmpty && trashItems1.isEmpty, "currentFolder scope skips unrelated global AppData/Trash scans")

            let ldItems1 = r1.results.first { $0.category == .largeAndDuplicates }?.items ?? []
            let dupItems1 = ldItems1.filter { $0.treeGroupID == CleanerSubGroupID.ldDuplicates }
            let dupGroups1 = Dictionary(grouping: dupItems1, by: { $0.duplicateGroupID ?? 0 })
            expect(dupGroups1.count == 1, "Pass 1 detects exactly 1 duplicate group (middle-diff rejected)")
            expect(dupItems1.count == 2, "Pass 1 ignores hardlink (2 copies, not 3)")
            expect(dupItems1.allSatisfy { $0.safetyLevel == .review }, "Duplicate group items share .review safety level")
            let dupNames = Set(dupItems1.map(\.name))
            expect(dupNames.contains("dup.bin") && dupItems1.allSatisfy { $0.name == "dup.bin" || $0.name == "dup_hardlink.bin" }, "Duplicate group contains only dup.bin / its hardlink")

            func norm(_ p: String) -> String { URL(fileURLWithPath: p).resolvingSymlinksInPath().standardizedFileURL.path }
            let sysItems1 = r1.results.first { $0.category == .safeCoreJunk }?.items ?? []
            expect(sysItems1.contains { norm($0.url.path) == norm(scanDir.appendingPathComponent(".DS_Store").path) }, "Pass 1 detects .DS_Store")
            expect(sysItems1.contains { norm($0.url.path) == norm(oldEmpty.path) && !$0.isSelected }, "Pass 1 detects 10-day empty folder unchecked")
            expect(!sysItems1.contains { norm($0.url.path) == norm(newEmpty.path) }, "Pass 1 skips newly created empty folder")

            let devItems1 = r1.results.first { $0.category == .devJunk }?.items ?? []
            expect(devItems1.contains { norm($0.url.path) == norm(nodeModules.path) }, "Pass 1 detects node_modules > 1 MB")
            expect(pass1Cache.entryCount >= 2 && fm.fileExists(atPath: testCacheURL.path), "Pass 1 persisted hash cache to disk")

            // 模拟重启：用全新实例读取磁盘缓存跑 Pass 2
            let pass2Cache = CleanerScanCache(cacheURL: testCacheURL)
            let t2Start = CFAbsoluteTimeGetCurrent()
            guard let r2 = runEndToEndFolderScan(cache: pass2Cache) else {
                expect(false, "Pass 2 end-to-end currentFolder scan completed within 10s")
                exit(1)
            }
            let t2 = CFAbsoluteTimeGetCurrent() - t2Start
            print(String(format: "INFO: Pass 2 end-to-end elapsed = %.3fs, cache entries = %d, misses = %d, hits = %d", t2, pass2Cache.entryCount, pass2Cache.sessionMisses, pass2Cache.sessionHits))

            let dupItems2 = (r2.results.first { $0.category == .largeAndDuplicates }?.items ?? [])
                .filter { $0.treeGroupID == CleanerSubGroupID.ldDuplicates }
            expect(dupItems2.count == 2, "Pass 2 returns identical duplicate group count")
            expect(pass2Cache.sessionHits >= 2 && pass2Cache.sessionMisses == 0, "Pass 2 hits persistent cache with 0 misses")
        } catch {
            expect(false, "Unexpected test error: \(error)")
        }

        if failures.isEmpty {
            print("ALL CLEANER SELF-TESTS PASSED")
            exit(0)
        } else {
            print("SELF-TESTS FAILED: \(failures)")
            exit(1)
        }
    }
}
#endif
