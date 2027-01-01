#!/usr/bin/env bash
#
# LnxCreare（iOS / iPadOS 版・macOS MAS 版）を App Store / TestFlight 向けにアーカイブ・検証・アップロードする。
#
# 使い方:
#   scripts/build-appstore.sh ios             # iOS / iPadOS 用アーカイブ作成 & App Store 構造検証
#   scripts/build-appstore.sh mac             # macOS MAS 用アーカイブ作成 & Sparkle 除外・App Sandbox 検証
#   scripts/build-appstore.sh all             # ios + mac 両方をアーカイブ & 検証
#   scripts/build-appstore.sh ios --export    # さらに dist/appstore/export-ios へ書き出す
#   scripts/build-appstore.sh mac --upload    # さらに App Store Connect / TestFlight へアップロード
#
# オプション環境変数（App Store Connect API Key で非対話アップロードする場合）:
#   ASC_KEY_ID / ASC_ISSUER_ID / ASC_KEY_PATH
#
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IOS_DIR="$REPO_ROOT/apps/ios"
OUT_DIR="$REPO_ROOT/dist/appstore"
DERIVED="$IOS_DIR/build-appstore"
TEAM_ID="3EQKG4B352"
APP_GROUP="3EQKG4B352.tech.anycreative.lnx"

TARGET_PLATFORM=""
MODE="archive" # archive | export | upload

for arg in "$@"; do
    case "$arg" in
        ios|mac|all) TARGET_PLATFORM="$arg" ;;
        --export) MODE="export" ;;
        --upload) MODE="upload" ;;
        *) echo "不明な引数: $arg（使い方: $0 <ios|mac|all> [--export|--upload]）" >&2; exit 2 ;;
    esac
done

if [ -z "$TARGET_PLATFORM" ]; then
    echo "プラットフォームを指定してください: $0 <ios|mac|all> [--export|--upload]" >&2
    exit 2
fi

CARGO_VERSION="$(sed -n 's/^version = "\(.*\)"/\1/p' "$REPO_ROOT/Cargo.toml" | head -1)"
PROJECT_VERSION="$(sed -n 's/^[[:space:]]*MARKETING_VERSION:[[:space:]]*"\(.*\)"/\1/p' "$IOS_DIR/project.yml" | head -1)"
if [ -z "$CARGO_VERSION" ]; then
    echo "Cargo.toml から version を読み取れません" >&2
    exit 1
fi
if [ -n "$PROJECT_VERSION" ] && [ "$PROJECT_VERSION" != "$CARGO_VERSION" ]; then
    echo "バージョン不一致: Cargo.toml ($CARGO_VERSION) != apps/ios/project.yml ($PROJECT_VERSION)" >&2
    exit 1
fi

BUILD_VERSION="$(git -C "$REPO_ROOT" rev-list --count HEAD origin/master 2>/dev/null || git -C "$REPO_ROOT" rev-list --count HEAD)"
BUILD_COMMIT="$(git -C "$REPO_ROOT" rev-parse --short HEAD)"

AUTH_ARGS=()
if [ -n "${ASC_KEY_PATH:-}" ] && [ -n "${ASC_KEY_ID:-}" ] && [ -n "${ASC_ISSUER_ID:-}" ]; then
    AUTH_ARGS=(
        -authenticationKeyPath "$ASC_KEY_PATH"
        -authenticationKeyID "$ASC_KEY_ID"
        -authenticationKeyIssuerID "$ASC_ISSUER_ID"
    )
fi

mkdir -p "$OUT_DIR"
echo "==> Xcode プロジェクト生成（version ${CARGO_VERSION}, build ${BUILD_VERSION}.${BUILD_COMMIT}）"
(cd "$IOS_DIR" && xcodegen generate)

write_export_options() {
    local plist_path="$1"
    local destination="$2" # export | upload
    cat >"$plist_path" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key>
	<string>app-store-connect</string>
	<key>destination</key>
	<string>${destination}</string>
	<key>teamID</key>
	<string>${TEAM_ID}</string>
	<key>signingStyle</key>
	<string>automatic</string>
	<key>manageAppVersionAndBuildNumber</key>
	<true/>
	<key>uploadSymbols</key>
	<true/>
</dict>
</plist>
EOF
}

verify_no_sparkle_or_su_keys() {
    local info_plist="$1"
    local binary_path="$2"
    if /usr/libexec/PlistBuddy -c "Print :SUFeedURL" "$info_plist" >/dev/null 2>&1; then
        echo "検証失敗: App Store 用 Info.plist に SUFeedURL が残っています: $info_plist" >&2
        exit 1
    fi
    if /usr/libexec/PlistBuddy -c "Print :SUPublicEDKey" "$info_plist" >/dev/null 2>&1; then
        echo "検証失敗: App Store 用 Info.plist に SUPublicEDKey が残っています: $info_plist" >&2
        exit 1
    fi
    local exempt
    exempt="$(/usr/libexec/PlistBuddy -c "Print :ITSAppUsesNonExemptEncryption" "$info_plist" 2>/dev/null || true)"
    if [ "$exempt" != "false" ]; then
        echo "検証失敗: ITSAppUsesNonExemptEncryption が false ではありません ($exempt)" >&2
        exit 1
    fi
    local display_name bundle_name bundle_id
    display_name="$(/usr/libexec/PlistBuddy -c "Print :CFBundleDisplayName" "$info_plist" 2>/dev/null || true)"
    bundle_name="$(/usr/libexec/PlistBuddy -c "Print :CFBundleName" "$info_plist" 2>/dev/null || true)"
    bundle_id="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$info_plist" 2>/dev/null || true)"
    if [ "$display_name" != "Lnx Create" ] || [ "$bundle_name" != "Lnx Create" ]; then
        echo "検証失敗: 表示名が 'Lnx Create' ではありません (CFBundleDisplayName='$display_name', CFBundleName='$bundle_name')" >&2
        exit 1
    fi
    if [ "$bundle_id" != "tech.anycreative.lnx" ]; then
        echo "検証失敗: CFBundleIdentifier が 'tech.anycreative.lnx' ではありません ('$bundle_id')" >&2
        exit 1
    fi
    if otool -L "$binary_path" | grep -qi "Sparkle"; then
        echo "検証失敗: App Store バイナリが Sparkle をリンクしています（Guideline 2.5.2 違反）: $binary_path" >&2
        exit 1
    fi
}

verify_entitlements() {
    local target_bin="$1"
    local tmp_ent
    tmp_ent="$(mktemp "${TMPDIR:-/tmp}/lnx-entitlements.XXXXXX")"
    if ! codesign -d --entitlements :- "$target_bin" >"$tmp_ent" 2>/dev/null; then
        rm -f "$tmp_ent"
        echo "検証失敗: ${target_bin} の entitlements を読み取れません" >&2
        exit 1
    fi
    local ent_xml
    ent_xml="$(cat "$tmp_ent")"
    for key in \
        "com.apple.security.app-sandbox" \
        "com.apple.security.network.client" \
        "com.apple.security.network.server" \
        "com.apple.security.device.usb" \
        "com.apple.security.device.serial"
    do
        local val
        val="$(/usr/libexec/PlistBuddy -c "Print :${key}" "$tmp_ent" 2>/dev/null || true)"
        if [ "$val" != "true" ]; then
            rm -f "$tmp_ent"
            echo "検証失敗: ${target_bin} の必須 entitlement ${key} が true ではありません (${val:-missing})" >&2
            exit 1
        fi
    done
    rm -f "$tmp_ent"
    if ! printf '%s' "$ent_xml" | grep -q "<string>${APP_GROUP}</string>"; then
        echo "検証失敗: ${target_bin} に App Group ${APP_GROUP} がありません" >&2
        exit 1
    fi
    if printf '%s' "$ent_xml" | grep -q "com.apple.security.inherit"; then
        echo "検証失敗: ${target_bin} に com.apple.security.inherit が付いています（launchd 起動と不整合）" >&2
        exit 1
    fi
    if printf '%s' "$ent_xml" | grep -q "disable-library-validation"; then
        echo "検証失敗: ${target_bin} に MAS 禁止の disable-library-validation が付いています" >&2
        exit 1
    fi
}

verify_cli_entitlements() {
    local target_bin="$1"
    local tmp_ent
    tmp_ent="$(mktemp "${TMPDIR:-/tmp}/lnx-cli-entitlements.XXXXXX")"
    if ! codesign -d --entitlements :- "$target_bin" >"$tmp_ent" 2>/dev/null; then
        rm -f "$tmp_ent"
        echo "検証失敗: ${target_bin} の entitlements を読み取れません" >&2
        exit 1
    fi
    local ent_xml
    ent_xml="$(cat "$tmp_ent")"
    for key in \
        "com.apple.security.app-sandbox" \
        "com.apple.security.network.client"
    do
        local val
        val="$(/usr/libexec/PlistBuddy -c "Print :${key}" "$tmp_ent" 2>/dev/null || true)"
        if [ "$val" != "true" ]; then
            rm -f "$tmp_ent"
            echo "検証失敗: ${target_bin} の必須 entitlement ${key} が true ではありません (${val:-missing})" >&2
            exit 1
        fi
    done
    rm -f "$tmp_ent"
    if ! printf '%s' "$ent_xml" | grep -q "<string>${APP_GROUP}</string>"; then
        echo "検証失敗: ${target_bin} に App Group ${APP_GROUP} がありません" >&2
        exit 1
    fi
    if printf '%s' "$ent_xml" | grep -q "com.apple.security.inherit"; then
        echo "検証失敗: ${target_bin} に com.apple.security.inherit が付いています" >&2
        exit 1
    fi
    if printf '%s' "$ent_xml" | grep -q "disable-library-validation"; then
        echo "検証失敗: ${target_bin} に MAS 禁止の disable-library-validation が付いています" >&2
        exit 1
    fi
}

build_ios() {
    local archive="$OUT_DIR/LnxCreare-iOS.xcarchive"
    rm -rf "$archive"
    echo "==> [iOS] LnxCreareAppStore アーカイブ作成..."
    if [ "$MODE" != "archive" ]; then
        xcodebuild -project "$IOS_DIR/LnxCreare.xcodeproj" \
            -scheme LnxCreareAppStore \
            -configuration Release \
            -destination "generic/platform=iOS" \
            -derivedDataPath "$DERIVED/ios" \
            -archivePath "$archive" \
            MARKETING_VERSION="$CARGO_VERSION" \
            CURRENT_PROJECT_VERSION="$BUILD_VERSION" \
            -allowProvisioningUpdates \
            ${AUTH_ARGS[@]+"${AUTH_ARGS[@]}"} \
            -quiet archive
    else
        # ローカル構造検証（Provisioning Profile が手元に無くても検証できるよう fallback 対応）
        if ! xcodebuild -project "$IOS_DIR/LnxCreare.xcodeproj" \
            -scheme LnxCreareAppStore \
            -configuration Release \
            -destination "generic/platform=iOS" \
            -derivedDataPath "$DERIVED/ios" \
            -archivePath "$archive" \
            MARKETING_VERSION="$CARGO_VERSION" \
            CURRENT_PROJECT_VERSION="$BUILD_VERSION" \
            -allowProvisioningUpdates \
            ${AUTH_ARGS[@]+"${AUTH_ARGS[@]}"} \
            -quiet archive 2>/dev/null
        then
            echo "    （iOS Provisioning Profile 未取得のため、ローカル構造検証用に署名なしアーカイブで検証します。実アップロードは --upload を指定）"
            xcodebuild -project "$IOS_DIR/LnxCreare.xcodeproj" \
                -scheme LnxCreareAppStore \
                -configuration Release \
                -destination "generic/platform=iOS" \
                -derivedDataPath "$DERIVED/ios" \
                -archivePath "$archive" \
                MARKETING_VERSION="$CARGO_VERSION" \
                CURRENT_PROJECT_VERSION="$BUILD_VERSION" \
                CODE_SIGNING_ALLOWED=NO \
                -quiet archive
        fi
    fi

    local app="$archive/Products/Applications/LnxCreate.app"
    test -d "$app" || { echo "iOS アーカイブ内に LnxCreate.app が見つかりません: $app" >&2; exit 1; }
    verify_no_sparkle_or_su_keys "$app/Info.plist" "$app/LnxCreate"
    test ! -d "$app/Frameworks/Sparkle.framework" || { echo "iOS に Sparkle.framework が混入しています" >&2; exit 1; }
    test -f "$app/Assets.car" || { echo "iOS Assets.car（AppIcon 含む）が見つかりません" >&2; exit 1; }
    test -f "$app/PrivacyInfo.xcprivacy" || { echo "iOS PrivacyInfo.xcprivacy が見つかりません（ITMS-91053）" >&2; exit 1; }
    echo "    ✓ [iOS] 検証 OK: $archive"

    if [ "$MODE" != "archive" ]; then
        local export_plist="$OUT_DIR/ExportOptions-iOS.plist"
        local export_dir="$OUT_DIR/export-ios"
        rm -rf "$export_dir"
        write_export_options "$export_plist" "$MODE"
        echo "==> [iOS] TestFlight / App Store Connect (${MODE})..."
        xcodebuild -exportArchive \
            -archivePath "$archive" \
            -exportOptionsPlist "$export_plist" \
            -exportPath "$export_dir" \
            -allowProvisioningUpdates \
            ${AUTH_ARGS[@]+"${AUTH_ARGS[@]}"}
        echo "    ✓ [iOS] ${MODE} 完了"
    fi
}

build_mac() {
    local archive="$OUT_DIR/LnxCreare-macOS.xcarchive"
    rm -rf "$archive"
    echo "==> [macOS MAS] LnxCreareAppStore アーカイブ作成..."
    xcodebuild -project "$IOS_DIR/LnxCreare.xcodeproj" \
        -scheme LnxCreareAppStore \
        -configuration Release \
        -destination "generic/platform=macOS" \
        -derivedDataPath "$DERIVED/mac" \
        -archivePath "$archive" \
        MARKETING_VERSION="$CARGO_VERSION" \
        CURRENT_PROJECT_VERSION="$BUILD_VERSION" \
        -allowProvisioningUpdates \
        ${AUTH_ARGS[@]+"${AUTH_ARGS[@]}"} \
        -quiet archive

    local app="$archive/Products/Applications/LnxCreate.app"
    local contents="$app/Contents"
    test -d "$contents" || { echo "macOS アーカイブ内に LnxCreate.app が見つかりません: $app" >&2; exit 1; }
    verify_no_sparkle_or_su_keys "$contents/Info.plist" "$contents/MacOS/LnxCreate"
    test ! -d "$contents/Frameworks/Sparkle.framework" || { echo "macOS MAS 版に Sparkle.framework が混入しています（Guideline 2.5.2）" >&2; exit 1; }
    test -f "$contents/Resources/AppIcon.icns" || { echo "macOS AppIcon.icns が見つかりません" >&2; exit 1; }
    test -f "$contents/Resources/PrivacyInfo.xcprivacy" || { echo "macOS PrivacyInfo.xcprivacy が見つかりません（ITMS-91053）" >&2; exit 1; }
    test -x "$contents/MacOS/lnx-server" || { echo "同梱 lnx-server が見つかりません" >&2; exit 1; }
    test -x "$contents/MacOS/lnx" || { echo "同梱 lnx CLI が見つかりません" >&2; exit 1; }
    test -f "$contents/Library/LaunchAgents/tech.anycreative.lnx-server.plist" || { echo "同梱 LaunchAgent plist が見つかりません" >&2; exit 1; }

    local cat_type
    cat_type="$(/usr/libexec/PlistBuddy -c "Print :LSApplicationCategoryType" "$contents/Info.plist")"
    if [ "$cat_type" != "public.app-category.music" ]; then
        echo "検証失敗: LSApplicationCategoryType が想定と異なります ($cat_type)" >&2
        exit 1
    fi

    verify_entitlements "$app"
    verify_entitlements "$contents/MacOS/lnx-server"
    verify_cli_entitlements "$contents/MacOS/lnx"
    "$REPO_ROOT/scripts/verify-macos-rpaths.sh" "$app"
    echo "    ✓ [macOS MAS] 検証 OK（Sparkle 除外・App Sandbox・ROTO serial/USB・同梱 lnx CLI・App Group ${APP_GROUP}・LC_RPATH 確認済み）: $archive"

    if [ "$MODE" != "archive" ]; then
        local export_plist="$OUT_DIR/ExportOptions-macOS.plist"
        local export_dir="$OUT_DIR/export-mac"
        rm -rf "$export_dir"
        write_export_options "$export_plist" "$MODE"
        echo "==> [macOS MAS] TestFlight / App Store Connect (${MODE})..."
        xcodebuild -exportArchive \
            -archivePath "$archive" \
            -exportOptionsPlist "$export_plist" \
            -exportPath "$export_dir" \
            -allowProvisioningUpdates \
            ${AUTH_ARGS[@]+"${AUTH_ARGS[@]}"}
        echo "    ✓ [macOS MAS] ${MODE} 完了"
    fi
}

case "$TARGET_PLATFORM" in
    ios) build_ios ;;
    mac) build_mac ;;
    all) build_ios; build_mac ;;
esac
