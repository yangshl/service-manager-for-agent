#!/bin/bash
# 构建 Service Manager for Agent.app 与 DMG（不依赖 SwiftPM / Xcode 工程）
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

VERSION="1.0.0"
APP_NAME="Service Manager for Agent"
MIN_MACOS="14.0"
BUILD="$ROOT/build"
DIST="$ROOT/dist"
ARCHS="${SM_ARCHS:-arm64 x86_64}"

echo "==> 项目目录：$ROOT"

# ---------- 选择可用的 SDK ----------
pick_sdk() {
    local arch="$1"
    local probe
    probe="$(mktemp -d)/probe.swift"
    printf 'import SwiftUI\n' > "$probe"

    local candidates=()
    if [ -n "${SM_SDK:-}" ]; then
        candidates+=("$SM_SDK")
    fi
    local active
    active="$(xcrun --show-sdk-path 2>/dev/null || true)"
    if [ -n "$active" ]; then
        candidates+=("$active")
    fi
    local developer_dir
    developer_dir="$(xcode-select -p 2>/dev/null || true)"
    if [ -d "$developer_dir/SDKs" ]; then
        while IFS= read -r sdk; do
            candidates+=("$sdk")
        done < <(ls -1d "$developer_dir"/SDKs/MacOSX*.sdk 2>/dev/null | sort -r)
    fi

    local sdk
    for sdk in "${candidates[@]}"; do
        [ -n "$sdk" ] || continue
        if swiftc -sdk "$sdk" -target "$arch-apple-macos$MIN_MACOS" -typecheck "$probe" >/dev/null 2>&1; then
            rm -rf "$(dirname "$probe")"
            echo "$sdk"
            return 0
        fi
    done
    rm -rf "$(dirname "$probe")"
    return 1
}

# ---------- 按架构编译 ----------
ARCH_LIST=($ARCHS)
for ARCH in "${ARCH_LIST[@]}"; do
    SDK="$(pick_sdk "$ARCH")" || {
        echo "错误：找不到与当前 Swift 编译器匹配的 macOS SDK，可通过 SM_SDK=/path/to/MacOSX.sdk 指定。" >&2
        exit 1
    }
    TARGET="$ARCH-apple-macos$MIN_MACOS"
    OUT="$BUILD/$ARCH"
    rm -rf "$OUT"
    mkdir -p "$OUT/core" "$OUT/bin"

    echo "==> [$ARCH] SDK：$SDK"

    (
        cd "$OUT/core"
        swiftc -sdk "$SDK" -target "$TARGET" -O -parse-as-library \
            -module-name ServiceManagerCore \
            -emit-module -emit-module-path "$OUT/ServiceManagerCore.swiftmodule" \
            -c "$ROOT"/Sources/ServiceManagerCore/*.swift
    )

    libtool -static -o "$OUT/libServiceManagerCore.a" "$OUT"/core/*.o

    swiftc -sdk "$SDK" -target "$TARGET" -O \
        -module-name ServiceManager \
        -I "$OUT" -L "$OUT" -lServiceManagerCore \
        "$ROOT"/Sources/ServiceManager/*.swift \
        -framework SwiftUI -framework AppKit -framework ServiceManagement \
        -framework Network -framework Security -framework UserNotifications -framework IOKit \
        -o "$OUT/bin/ServiceManager"

    swiftc -sdk "$SDK" -target "$TARGET" -O \
        -module-name smctl \
        -I "$OUT" -L "$OUT" -lServiceManagerCore \
        "$ROOT"/Sources/smctl/main.swift \
        -framework Network -framework Security -framework IOKit \
        -o "$OUT/bin/smctl"

    echo "==> [$ARCH] 编译完成"
done

# ---------- 合并为通用二进制 ----------
mkdir -p "$BUILD/universal"
APP_BINS=()
SMCTL_BINS=()
for ARCH in "${ARCH_LIST[@]}"; do
    APP_BINS+=("$BUILD/$ARCH/bin/ServiceManager")
    SMCTL_BINS+=("$BUILD/$ARCH/bin/smctl")
done
if [ "${#ARCH_LIST[@]}" -gt 1 ]; then
    lipo -create "${APP_BINS[@]}" -output "$BUILD/universal/ServiceManager"
    lipo -create "${SMCTL_BINS[@]}" -output "$BUILD/universal/smctl"
else
    cp "${APP_BINS[0]}" "$BUILD/universal/ServiceManager"
    cp "${SMCTL_BINS[0]}" "$BUILD/universal/smctl"
fi

# ---------- 图标 ----------
if [ ! -f "$ROOT/Resources/AppIcon.icns" ]; then
    echo "==> 生成应用图标"
    ICON_SDK="$(pick_sdk "arm64")"
    swiftc -sdk "$ICON_SDK" -target "arm64-apple-macos$MIN_MACOS" \
        "$ROOT/scripts/make_icon.swift" -o "$BUILD/make_icon"
    rm -rf "$BUILD/AppIcon.iconset"
    mkdir -p "$BUILD/AppIcon.iconset"
    "$BUILD/make_icon" "$BUILD/AppIcon.iconset"
    iconutil -c icns "$BUILD/AppIcon.iconset" -o "$ROOT/Resources/AppIcon.icns"
fi

# ---------- 组装 .app ----------
echo "==> 组装 $APP_NAME.app"
APP="$DIST/$APP_NAME.app"
rm -rf "$APP"
rm -rf "$DIST/ServiceManager.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BUILD/universal/ServiceManager" "$APP/Contents/MacOS/ServiceManager"
cp "$BUILD/universal/smctl" "$APP/Contents/MacOS/smctl"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

# 本地化资源（中英文）
for LPROJ in "$ROOT"/Resources/*.lproj; do
    [ -d "$LPROJ" ] || continue
    cp -R "$LPROJ" "$APP/Contents/Resources/"
done

chmod +x "$APP/Contents/MacOS/ServiceManager" "$APP/Contents/MacOS/smctl"

codesign --force --deep --sign - --timestamp=none "$APP" >/dev/null
echo "==> 签名完成（ad-hoc）"

# ---------- 生成 DMG ----------
echo "==> 生成 DMG"
STAGE="$BUILD/dmg"
rm -rf "$STAGE"
mkdir -p "$STAGE" "$DIST"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cp "$BUILD/universal/smctl" "$DIST/smctl"
rm -f "$DIST/ServiceManager-$VERSION.dmg"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -ov -format UDZO \
    "$DIST/$APP_NAME-$VERSION.dmg" >/dev/null

# 注销并删除 DMG 暂存副本，避免系统「菜单栏」列表出现同名重复应用
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister"
"$LSREGISTER" -u "$STAGE/$APP_NAME.app" >/dev/null 2>&1 || true
rm -rf "$STAGE"

echo ""
echo "构建完成："
echo "  应用：$APP"
echo "  DMG ：$DIST/$APP_NAME-$VERSION.dmg"
echo "  CLI ：$DIST/smctl"
lipo -info "$BUILD/universal/ServiceManager"
