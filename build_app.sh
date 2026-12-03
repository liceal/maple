#!/bin/zsh
# 构建 Maple.app 与 Intel / M 系列双版本独立安装程序 (.app)，不生成 DMG
set -e
cd "$(dirname "$0")"

export LANG=en_US.UTF-8
export LC_ALL=en_US.UTF-8

# 如果没有传入版本参数，优先自动读取 Git 最新 Tag，没有则回退至 1.0.0
GIT_LATEST_TAG=$(git describe --tags --abbrev=0 2>/dev/null || git tag -l "v*" --sort=-v:refname 2>/dev/null | head -n 1 || true)
DETECTED_VERSION=$(echo "$GIT_LATEST_TAG" | sed -E 's/^v//')

VERSION="${1:-${MAPLE_VERSION:-${DETECTED_VERSION:-1.1.7}}}"
echo "→ 准备构建 Maple v${VERSION} (来源: ${1:+入参}${MAPLE_VERSION:+环境变量}${DETECTED_VERSION:+Git Tag: $GIT_LATEST_TAG}) ..."

# 仅检测可用于对外分发的 Developer ID Application 证书（切勿使用本机调试专用的 Apple Development 证书签名分发包或 DMG，否则会导致 DMG 本身在其他电脑上被拦截）
if [ -z "$SIGN_IDENTITY" ]; then
    SIGN_IDENTITY=$(security find-identity -p codesigning -v 2>/dev/null | grep -E "Developer ID Application" | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/' || true)
fi

if [ -n "$SIGN_IDENTITY" ]; then
    echo "✓ 自动检测到 Apple Developer ID 分发证书: $SIGN_IDENTITY"
    if [ -z "$NOTARY_PROFILE" ] && [ -z "$APPLE_ID" ]; then
        if xcrun notarytool history --keychain-profile "maple-notary" >/dev/null 2>&1; then
            NOTARY_PROFILE="maple-notary"
            echo "✓ 自动检测到 Apple 公证凭据: $NOTARY_PROFILE（构建时将自动提交公证）"
        fi
    fi
else
    echo "ℹ️ 未检测到 Developer ID 分发证书，将使用标准 Ad-Hoc 签名 (-)，且不对 DMG 容器附加未公证签名"
    SIGN_IDENTITY="-"
fi

echo "→ 正在编译 Release (arm64 + x86_64)..."
# 清除上次通用架构构建残留的 PIF 与旧产物，防止新增源码子目录后 xcbuild 误复用旧二进制
rm -f .build/manifest.pif .build/apple/Products/Release/Maple .build/apple/Products/Release/MapleInstaller
swift build -c release --arch arm64 --arch x86_64 --disable-sandbox

BIN_MAPLE=".build/apple/Products/Release/Maple"
BIN_INSTALLER=".build/apple/Products/Release/MapleInstaller"
if [ ! -f "$BIN_MAPLE" ]; then
    BIN_MAPLE=".build/release/Maple"
fi
if [ ! -f "$BIN_INSTALLER" ]; then
    BIN_INSTALLER=".build/release/MapleInstaller"
fi

clean_xattrs_and_sign() {
    local target="$1"
    # 彻底清除所有文件与目录的扩展属性及 AppleDouble 资源分支（包括 com.apple.FinderInfo, com.apple.provenance, com.apple.quarantine 等）
    dot_clean -m "$target" 2>/dev/null || true
    find "$target" -name "._*" -delete 2>/dev/null || true
    xattr -cr "$target" 2>/dev/null || true

    if [ "$SIGN_IDENTITY" = "-" ]; then
        # Ad-Hoc 签名：不启用未公证的 Hardened Runtime，避免其他 Mac 因无公证票据而拦截更严
        if [ -d "$target/Contents/Resources/Maple.app" ]; then
            xattr -c -r "$target/Contents/Resources/Maple.app" 2>/dev/null || true
            codesign --force --deep --sign - "$target/Contents/Resources/Maple.app"
        fi
        codesign --force --deep --sign - "$target"
    else
        local entitlements_args=()
        if [ -f "Resources/Maple.entitlements" ]; then
            entitlements_args=(--entitlements "Resources/Maple.entitlements")
        fi
        if [ -d "$target/Contents/Resources/Maple.app" ]; then
            xattr -c -r "$target/Contents/Resources/Maple.app" 2>/dev/null || true
            if ! codesign --force --deep --options runtime --timestamp "${entitlements_args[@]}" --sign "$SIGN_IDENTITY" "$target/Contents/Resources/Maple.app" 2>/dev/null; then
                TIMESTAMP_FAILED=1
                codesign --force --deep --options runtime --timestamp=none "${entitlements_args[@]}" --sign "$SIGN_IDENTITY" "$target/Contents/Resources/Maple.app"
            fi
        fi
        if ! codesign --force --deep --options runtime --timestamp "${entitlements_args[@]}" --sign "$SIGN_IDENTITY" "$target" 2>/dev/null; then
            TIMESTAMP_FAILED=1
            codesign --force --deep --options runtime --timestamp=none "${entitlements_args[@]}" --sign "$SIGN_IDENTITY" "$target"
        fi
    fi

    # 严苛校验代码签名完整性
    codesign --verify --deep --strict "$target"
}

notarize_artifact() {
    local target="$1"
    [ "$SIGN_IDENTITY" = "-" ] && return 0
    [ "${SKIP_NOTARY:-0}" = "1" ] && return 0
    if [ "${TIMESTAMP_FAILED:-0}" = "1" ]; then
        echo "⚠️ 当前网络无法连接 Apple 时间戳服务（timestamp.apple.com），跳过公证: $target（恢复网络后重新执行 ./build_app.sh 即可公证）"
        return 0
    fi

    local notary_args=()
    if [ -n "$NOTARY_PROFILE" ]; then
        notary_args=(--keychain-profile "$NOTARY_PROFILE")
    elif [ -n "$APPLE_ID" ] && [ -n "$APPLE_TEAM_ID" ] && [ -n "$APPLE_APP_SPECIFIC_PASSWORD" ]; then
        notary_args=(--apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_SPECIFIC_PASSWORD")
    else
        return 0
    fi

    echo "→ 正在提交 Apple 公证 (Notarization): $target ..."
    if [[ "$target" == *.app ]]; then
        local zip_tmp="/tmp/maple_notary_$$.zip"
        rm -f "$zip_tmp"
        ditto -c -k --keepParent "$target" "$zip_tmp"
        xcrun notarytool submit "$zip_tmp" "${notary_args[@]}" --wait
        rm -f "$zip_tmp"
    else
        xcrun notarytool submit "$target" "${notary_args[@]}" --wait
    fi
    xcrun stapler staple "$target"
    echo "✓ 公证与票据装订完成: $target"
}

package_maple_app() {
    local target_app="$1"
    local arch_mode="$2" # universal | arm64 | x86_64

    rm -rf "$target_app"
    mkdir -p "$target_app/Contents/MacOS" "$target_app/Contents/Resources"

    local arch_plist_snippet=""
    if [ "$arch_mode" = "arm64" ]; then
        lipo "$BIN_MAPLE" -thin arm64 -output "$target_app/Contents/MacOS/Maple"
        arch_plist_snippet="<key>LSArchitecturePriority</key><array><string>arm64</string></array>"
    elif [ "$arch_mode" = "x86_64" ]; then
        lipo "$BIN_MAPLE" -thin x86_64 -output "$target_app/Contents/MacOS/Maple"
        arch_plist_snippet="<key>LSArchitecturePriority</key><array><string>x86_64</string></array>"
    else
        cp "$BIN_MAPLE" "$target_app/Contents/MacOS/Maple"
    fi
    chmod +x "$target_app/Contents/MacOS/Maple"

    if [ -f "Resources/AppIcon.icns" ]; then
        cp "Resources/AppIcon.icns" "$target_app/Contents/Resources/AppIcon.icns"
    fi
    for tiff in Resources/*.tiff; do
        if [ -f "$tiff" ]; then
            cp "$tiff" "$target_app/Contents/Resources/"
        fi
    done
    for aif in Resources/*.aif; do
        if [ -f "$aif" ]; then
            cp "$aif" "$target_app/Contents/Resources/"
        fi
    done

    cat > "$target_app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
    <key>CFBundleLocalizations</key><array><string>zh-Hans</string><string>en</string></array>
    <key>CFBundleName</key><string>Maple</string>
    <key>CFBundleDisplayName</key><string>Maple</string>
    <key>CFBundleIdentifier</key><string>com.workbuddy.maple</string>
    <key>CFBundleExecutable</key><string>Maple</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key><string>11.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSSupportsAutomaticTermination</key><false/>
    <key>NSQuitAlwaysKeepsWindows</key><false/>
    ${arch_plist_snippet}
    <key>NSDesktopFolderUsageDescription</key><string>Maple 需要访问“桌面”文件夹以浏览与搜索文件。</string>
    <key>NSDocumentsFolderUsageDescription</key><string>Maple 需要访问“文稿”文件夹以浏览与搜索文件。</string>
    <key>NSDownloadsFolderUsageDescription</key><string>Maple 需要访问“下载”文件夹以浏览与搜索文件。</string>
    <key>NSRemovableVolumesUsageDescription</key><string>Maple 需要访问外置磁盘以浏览与搜索文件。</string>
    <key>NSNetworkVolumesUsageDescription</key><string>Maple 需要访问网络卷以浏览文件。</string>
    <key>NSAppleEventsUsageDescription</key><string>Maple 需要控制“访达”以读取系统废纸篓内容和执行清倒废纸篓操作。</string>
    <key>NSSystemAdministrationUsageDescription</key><string>Maple 需要完全磁盘访问权限以浏览受保护的系统目录与废纸篓。</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Folder</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.folder</string>
                <string>public.directory</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

    clean_xattrs_and_sign "$target_app"
}

package_installer_app() {
    local target_app="$1"
    local source_maple_app="$2"
    local arch_mode="$3" # universal | arm64 | x86_64
    local display_name="${4:-安装 Maple}"

    rm -rf "$target_app"
    mkdir -p "$target_app/Contents/MacOS" "$target_app/Contents/Resources"

    local arch_plist_snippet=""
    if [ "$arch_mode" = "arm64" ]; then
        lipo "$BIN_INSTALLER" -thin arm64 -output "$target_app/Contents/MacOS/MapleInstaller"
        arch_plist_snippet="<key>LSArchitecturePriority</key><array><string>arm64</string></array>"
    elif [ "$arch_mode" = "x86_64" ]; then
        lipo "$BIN_INSTALLER" -thin x86_64 -output "$target_app/Contents/MacOS/MapleInstaller"
        arch_plist_snippet="<key>LSArchitecturePriority</key><array><string>x86_64</string></array>"
    else
        cp "$BIN_INSTALLER" "$target_app/Contents/MacOS/MapleInstaller"
    fi
    chmod +x "$target_app/Contents/MacOS/MapleInstaller"

    if [ -f "Resources/AppIcon.icns" ]; then
        cp "Resources/AppIcon.icns" "$target_app/Contents/Resources/AppIcon.icns"
    fi
    for png in Resources/installer_*.png; do
        if [ -f "$png" ]; then
            cp "$png" "$target_app/Contents/Resources/"
        fi
    done

    # 将对应架构优化后的 Maple.app 嵌入安装器
    cp -R "$source_maple_app" "$target_app/Contents/Resources/Maple.app"

    cat > "$target_app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
    <key>CFBundleLocalizations</key><array><string>zh-Hans</string><string>en</string></array>
    <key>CFBundleName</key><string>${display_name}</string>
    <key>CFBundleDisplayName</key><string>${display_name}</string>
    <key>CFBundleIdentifier</key><string>com.maple.installer.${arch_mode}</string>
    <key>CFBundleExecutable</key><string>MapleInstaller</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key><string>11.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSSupportsAutomaticTermination</key><false/>
    <key>NSQuitAlwaysKeepsWindows</key><false/>
    ${arch_plist_snippet}
</dict>
</plist>
PLIST

    clean_xattrs_and_sign "$target_app"
}

build_dmg() {
    local maple_app="$1"
    local output_dmg="$2"
    local vol_name="$3"

    echo "→ 正在构建枫叶拖拽安装 DMG: $output_dmg ..."
    local dmg_temp="/tmp/maple_dmg_build_$$"
    rm -rf "$dmg_temp"
    mkdir -p "$dmg_temp/stage"

    # 1. 确保最新 Retina 144 DPI 背景图已就绪
    python3 Resources/generate_dmg_background.py

    # 2. 放入纯净 Maple.app（已签名，不再需要未签名修复脚本或说明文档）
    cp -R "$maple_app" "$dmg_temp/stage/Maple.app"
    clean_xattrs_and_sign "$dmg_temp/stage/Maple.app"

    # 3. 先强行卸载所有旧的同名挂载卷，避免 Finder 卷名冲突（如 Maple 1, Maple 2）
    for m in "/Volumes/$vol_name" "/Volumes/${vol_name} 1" "/Volumes/${vol_name} 2" "/Volumes/${vol_name} 3"; do
        if [ -d "$m" ]; then
            hdiutil detach "$m" -force 2>/dev/null || true
        fi
    done

    rm -f "$output_dmg"

    # 4. 使用 create-dmg 建立纯净 Retina 拖拽安装 DMG
    if command -v create-dmg >/dev/null 2>&1; then
        create-dmg \
            --volname "$vol_name" \
            --volicon "Resources/AppIcon.icns" \
            --background "Resources/dmg_background.png" \
            --window-pos 400 180 \
            --window-size 560 340 \
            --icon-size 96 \
            --icon "Maple.app" 140 150 \
            --hide-extension "Maple.app" \
            --app-drop-link 420 150 \
            --format UDZO \
            --hdiutil-quiet \
            "$output_dmg" \
            "$dmg_temp/stage" 2>/dev/null || true
    fi

    # 4. 兜底：如果 create-dmg 未产出，使用标准 hdiutil 制作
    if [ ! -f "$output_dmg" ]; then
        ln -s /Applications "$dmg_temp/stage/Applications"
        hdiutil create -srcfolder "$dmg_temp/stage" -volname "$vol_name" -format UDZO -imagekey zlib-level=9 "$output_dmg" -quiet
    fi

    rm -rf "$dmg_temp"

    # 如果有有效证书，给 DMG 签名（优先带时间戳，若网络无法连接时间戳服务则自动降级）并按需公证
    if [ "$SIGN_IDENTITY" != "-" ]; then
        codesign --force --timestamp --sign "$SIGN_IDENTITY" "$output_dmg" 2>/dev/null || \
        codesign --force --timestamp=none --sign "$SIGN_IDENTITY" "$output_dmg"
        notarize_artifact "$output_dmg"
    fi

    echo "✓ 已生成原生枫叶拖入安装 DMG: $output_dmg ($(du -sh "$output_dmg" | awk '{print $1}'))"
}

STAGE_DIR=$(mktemp -d /tmp/maple_stage_XXXXXX)
trap 'rm -rf "$STAGE_DIR"' EXIT

# 清理旧的窗口保存状态，确保首次启动始终以干净前台主窗口呈现
rm -rf "$HOME/Library/Saved Application State/com.workbuddy.maple.savedState" "$HOME/Library/Saved Application State/com.workbuddy.qspacelite.savedState"

# 1. 构建通用版 Maple.app
APP="$STAGE_DIR/Maple.app"
package_maple_app "$APP" "universal"
rm -rf "../Maple.app"
if [ -d "/Applications" ] && [ -w "/Applications" ]; then
    rm -rf "/Applications/Maple.app" 2>/dev/null || true
    cp -R "$APP" "/Applications/Maple.app" 2>/dev/null || true
fi

# 2. 构建 Apple Silicon (arm64) 原生 DMG + 枫叶拖入动画安装程序 (.app)
echo "→ 正在构建 Apple Silicon (arm64) 安装包..."
APP_ARM="$STAGE_DIR/Maple-arm64/Maple.app"
package_maple_app "$APP_ARM" "arm64"

rm -f "../Maple-arm64.dmg"
build_dmg "$APP_ARM" "../Maple-arm64.dmg" "Maple"

INSTALLER_ARM_STAGE="$STAGE_DIR/安装 Maple (M系列).app"
package_installer_app "$INSTALLER_ARM_STAGE" "$APP_ARM" "arm64" "安装 Maple"
notarize_artifact "$INSTALLER_ARM_STAGE"
rm -rf "../安装 Maple (M系列).app"
ditto --norsrc "$INSTALLER_ARM_STAGE" "../安装 Maple (M系列).app"

# 3. 构建 Intel 芯片 (x86_64) 原生 DMG + 枫叶拖入动画安装程序 (.app)
echo "→ 正在构建 Intel (x86_64) 安装包..."
APP_X86="$STAGE_DIR/Maple-x86_64/Maple.app"
package_maple_app "$APP_X86" "x86_64"

rm -f "../Maple-x86_64.dmg"
build_dmg "$APP_X86" "../Maple-x86_64.dmg" "Maple"

INSTALLER_X86_STAGE="$STAGE_DIR/安装 Maple (Intel).app"
package_installer_app "$INSTALLER_X86_STAGE" "$APP_X86" "x86_64" "安装 Maple"
notarize_artifact "$INSTALLER_X86_STAGE"
rm -rf "../安装 Maple (Intel).app"
ditto --norsrc "$INSTALLER_X86_STAGE" "../安装 Maple (Intel).app"

# 同步到当前项目的 dist 目录，方便 CI/CD 收集
mkdir -p dist
cp "../Maple-arm64.dmg" "dist/"
cp "../Maple-x86_64.dmg" "dist/"

# 4. 清理旧的冗余构建项
rm -rf "../Maple (M系列).app" "../安装 Maple (M系列).dmg" "../安装 Maple (M系列).zip" \
       "../Maple (Intel).app" "../安装 Maple (Intel).dmg" "../安装 Maple (Intel).zip" \
       "../Maple.app" "build" "../Maple.dmg" "../Maple Installer.app"

echo ""
echo "=========================================================="
echo "✓ 全部构建完成并输出至 $(cd .. && pwd):"
echo "  1. Apple Silicon DMG:        Maple-arm64.dmg"
echo "  2. Intel DMG:                Maple-x86_64.dmg"
echo "  3. Apple Silicon 动画安装器: 安装 Maple (M系列).app"
echo "  4. Intel 动画安装器:         安装 Maple (Intel).app"
if [ "$SIGN_IDENTITY" != "-" ] && [ -z "$NOTARY_PROFILE" ] && [ -z "$APPLE_ID" ]; then
    echo "ℹ️ 已使用 Developer ID 签名；如需同时提交 Apple 公证，请配置后运行："
    echo "   NOTARY_PROFILE=maple-notary ./build_app.sh"
fi
echo "=========================================================="
