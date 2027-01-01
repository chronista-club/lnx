#!/usr/bin/env bash
#
# LnxCreare.app（macOS 版、lnx-server + Sparkle 2 同梱）を配布用にビルド・署名・公証・公開する。
#
# 使い方:
#   scripts/build-mac-dist.sh             # ./dist/LnxCreare.app を組んで署名検証まで行う
#   scripts/build-mac-dist.sh --dist      # さらに公証 + staple + DMG を作る（Developer ID 必須）
#   scripts/build-mac-dist.sh --publish   # --dist + HEAD tag の GitHub Release へ DMG と EdDSA 署名付き appcast.xml を添付
#
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IOS_DIR="$REPO_ROOT/apps/ios"
DIST="$REPO_ROOT/dist"
APP="$DIST/LnxCreare.app"
CONTENTS="$APP/Contents"
DERIVED="$IOS_DIR/build-dist"

SPARKLE_ACCOUNT="lnx"
SPARKLE_PUBLIC_KEY="RmOl+k75Bkz+l7i2zaQxs7HLhhwYo7UBp7i7UpqV2z8="
FEED_URL="https://github.com/chronista-club/lnx/releases/latest/download/appcast.xml"

NOTARY_ARGS=()
resolve_notary_auth() {
    if [ -n "${LNX_NOTARY_PROFILE:-}" ]; then
        if xcrun notarytool history --keychain-profile "$LNX_NOTARY_PROFILE" >/dev/null 2>&1; then
            NOTARY_ARGS=(--keychain-profile "$LNX_NOTARY_PROFILE")
            echo "==> 公証プロファイル: $LNX_NOTARY_PROFILE"
            return 0
        fi
    fi
    for p in lnx midistage ladyland; do
        if xcrun notarytool history --keychain-profile "$p" >/dev/null 2>&1; then
            NOTARY_ARGS=(--keychain-profile "$p")
            echo "==> 公証プロファイル: $p"
            return 0
        fi
    done
    # 画面ロック等で Data Protection Keychain が閉じている場合の App Store Connect API Key / asc CLI フォールバック
    local key_path="${ASC_KEY_PATH:-}"
    local key_id="${ASC_KEY_ID:-}"
    local issuer_id="${ASC_ISSUER_ID:-}"
    if [ -z "$key_id" ] && command -v asc >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
        key_id="$(asc auth status --output json 2>/dev/null | jq -r '.credentials[]? | select(.isDefault == true) | .keyId // empty' | head -1)"
        issuer_id="${issuer_id:-$(asc auth issuer-id 2>/dev/null || true)}"
    fi
    if [ -z "$key_path" ] && [ -n "$key_id" ] && [ -f "$HOME/.appstoreconnect/private_keys/AuthKey_${key_id}.p8" ]; then
        key_path="$HOME/.appstoreconnect/private_keys/AuthKey_${key_id}.p8"
    fi
    if [ -n "$key_path" ] && [ -n "$key_id" ] && [ -n "$issuer_id" ]; then
        if xcrun notarytool history -k "$key_path" -d "$key_id" -i "$issuer_id" >/dev/null 2>&1; then
            NOTARY_ARGS=(-k "$key_path" -d "$key_id" -i "$issuer_id")
            echo "==> 公証認証: App Store Connect API Key ($key_id)"
            return 0
        fi
    fi
    return 1
}

MAKE_DIST=0
PUBLISH=0
for arg in "$@"; do
    case "$arg" in
        --dist) MAKE_DIST=1 ;;
        --publish) PUBLISH=1; MAKE_DIST=1 ;;
        *) echo "不明な引数: $arg" >&2; exit 2 ;;
    esac
done

if [ "$PUBLISH" = "1" ]; then
    RELEASE_TAG="$(git -C "$REPO_ROOT" describe --tags --exact-match 2>/dev/null || true)"
    if [ -z "$RELEASE_TAG" ]; then
        echo "--publish は tag の上でだけ使えます（HEAD に tag がありません）" >&2
        exit 1
    fi
    if [ -n "$(git -C "$REPO_ROOT" status --porcelain)" ]; then
        echo "--publish: 作業ツリーに未コミットの変更があります" >&2
        exit 1
    fi
    if ! gh auth status >/dev/null 2>&1; then
        echo "--publish: gh が未認証です（gh auth login）" >&2
        exit 1
    fi
fi

cd "$REPO_ROOT"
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
if [ "$PUBLISH" = "1" ]; then
    TAG_VERSION="${RELEASE_TAG#v}"
    if [ "$TAG_VERSION" != "$CARGO_VERSION" ]; then
        echo "--publish: HEAD tag ($RELEASE_TAG) と Cargo.toml ($CARGO_VERSION) のバージョンが一致しません" >&2
        exit 1
    fi
fi
SHORT_VERSION="$CARGO_VERSION"
BUILD_VERSION="$(git rev-list --count HEAD origin/master 2>/dev/null || git rev-list --count HEAD)"
BUILD_COMMIT="$(git rev-parse --short HEAD)"

echo "==> Xcode プロジェクト生成 & Release ビルド（version ${SHORT_VERSION}, build ${BUILD_VERSION}.${BUILD_COMMIT}）"
(cd "$IOS_DIR" && xcodegen generate)
xcodebuild -project "$IOS_DIR/LnxCreare.xcodeproj" \
    -scheme LnxCreare \
    -configuration Release \
    -destination "platform=macOS,arch=arm64" \
    -derivedDataPath "$DERIVED" \
    MARKETING_VERSION="$SHORT_VERSION" \
    CURRENT_PROJECT_VERSION="$BUILD_VERSION" \
    -quiet build

BUILT_APP="$DERIVED/Build/Products/Release/LnxCreare.app"
test -d "$BUILT_APP" || { echo "ビルド成果物が見つかりません: $BUILT_APP" >&2; exit 1; }

SPARKLE_BIN="$DERIVED/SourcePackages/artifacts/sparkle/Sparkle/bin"
if [ "$PUBLISH" = "1" ]; then
    test -x "$SPARKLE_BIN/generate_keys" || { echo "Sparkle generate_keys が見つかりません: $SPARKLE_BIN" >&2; exit 1; }
    SIGNING_PUBLIC_KEY="$("$SPARKLE_BIN/generate_keys" --account "$SPARKLE_ACCOUNT" -p)"
    if [ "$SIGNING_PUBLIC_KEY" != "$SPARKLE_PUBLIC_KEY" ]; then
        echo "Keychain（account: $SPARKLE_ACCOUNT）の Sparkle 公開鍵が Info.plist と一致しません" >&2
        exit 1
    fi
fi

rm -rf "$APP"
mkdir -p "$DIST"
ditto "$BUILT_APP" "$APP"
/usr/libexec/PlistBuddy -c "Delete :LnxCommit" "$CONTENTS/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :LnxCommit string $BUILD_COMMIT" "$CONTENTS/Info.plist"
/usr/libexec/PlistBuddy -c "Set :SUFeedURL $FEED_URL" "$CONTENTS/Info.plist"
/usr/libexec/PlistBuddy -c "Set :SUPublicEDKey $SPARKLE_PUBLIC_KEY" "$CONTENTS/Info.plist"

IDENTITY="${LNX_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null \
    | grep "Developer ID Application" | head -1 | sed -E 's/.*"(.*)"/\1/')}"

if [ -n "$IDENTITY" ] && [ "$IDENTITY" != "-" ]; then
    echo "==> Developer ID で内側署名 + Hardened Runtime: $IDENTITY"
    SPK="$CONTENTS/Frameworks/Sparkle.framework/Versions/B"
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$SPK/XPCServices/Installer.xpc"
    codesign --force --options runtime --timestamp --sign "$IDENTITY" --preserve-metadata=entitlements "$SPK/XPCServices/Downloader.xpc"
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$SPK/Autoupdate"
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$SPK/Updater.app"
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$CONTENTS/Frameworks/Sparkle.framework"
    ENTITLEMENTS="$IOS_DIR/Entitlements/LnxCreare-HardenedRuntime-macOS.entitlements"
    codesign --force --options runtime --timestamp --identifier tech.anycreative.lnx-server --sign "$IDENTITY" "$CONTENTS/MacOS/lnx-server"
    codesign --force --options runtime --timestamp --identifier tech.anycreative.lnx-cli --sign "$IDENTITY" "$CONTENTS/MacOS/lnx"
    codesign --force --options runtime --timestamp --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$CONTENTS/MacOS/LnxCreare"
    codesign --force --options runtime --timestamp --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$APP"
    codesign --verify --deep --strict --verbose=1 "$APP" 2>&1 | sed 's/^/    /'
else
    echo "==> ad-hoc 署名（Developer ID 未指定）"
    codesign --force --deep --sign - "$CONTENTS/Frameworks/Sparkle.framework"
    codesign --force --sign - --identifier tech.anycreative.lnx-server "$CONTENTS/MacOS/lnx-server"
    codesign --force --sign - --identifier tech.anycreative.lnx-cli "$CONTENTS/MacOS/lnx"
    codesign --force --sign - "$CONTENTS/MacOS/LnxCreare"
    codesign --force --sign - "$APP"
fi

touch "$APP"
"$REPO_ROOT/scripts/verify-macos-rpaths.sh" "$APP"
echo "==> 完成: $APP (${SHORT_VERSION} / ${BUILD_VERSION}.${BUILD_COMMIT})"

if [ "$MAKE_DIST" = "1" ]; then
    if [ -z "$IDENTITY" ] || [ "$IDENTITY" = "-" ]; then
        echo "配布（--dist / --publish）には Developer ID Application 証明書が必要です" >&2
        exit 1
    fi
    if ! resolve_notary_auth; then
        echo "公証の資格情報が見つかりません（keychain profile または ASC_KEY_PATH/ASC_KEY_ID/ASC_ISSUER_ID）。一度だけ以下を実行してください:" >&2
        echo "  xcrun notarytool store-credentials \"lnx\" --apple-id <Apple ID> --team-id 3EQKG4B352 --password <アプリ用パスワード>" >&2
        exit 1
    fi

    ZIP="$DIST/LnxCreare-${SHORT_VERSION}.zip"
    echo "==> .app を公証へ提出"
    ditto -c -k --keepParent "$APP" "$ZIP"
    xcrun notarytool submit "$ZIP" "${NOTARY_ARGS[@]}" --wait 2>&1 | sed 's/^/    /'
    xcrun stapler staple "$APP" 2>&1 | sed 's/^/    /'
    rm -f "$ZIP"

    DMG="$DIST/LnxCreare-${SHORT_VERSION}.dmg"
    echo "==> DMG を作成・署名・公証"
    STAGE="$(mktemp -d)/LnxCreare"
    mkdir -p "$STAGE"
    cp -R "$APP" "$STAGE/"
    ln -s /Applications "$STAGE/Applications"
    rm -f "$DMG"
    hdiutil create -volname "LnxCreare" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
    rm -rf "$(dirname "$STAGE")"

    codesign --sign "$IDENTITY" --timestamp "$DMG" 2>&1 | sed 's/^/    /'
    xcrun notarytool submit "$DMG" "${NOTARY_ARGS[@]}" --wait 2>&1 | sed 's/^/    /'
    xcrun stapler staple "$DMG" 2>&1 | sed 's/^/    /'
    spctl -a -t install "$DMG" 2>&1 | sed 's/^/    /' || { echo "DMG の Gatekeeper 検証に失敗" >&2; exit 1; }

    MNT_CHECK="$(mktemp -d)"
    hdiutil attach -nobrowse -readonly -mountpoint "$MNT_CHECK" "$DMG" >/dev/null
    "$REPO_ROOT/scripts/verify-macos-rpaths.sh" "$MNT_CHECK/LnxCreare.app"
    hdiutil detach "$MNT_CHECK" >/dev/null
    rmdir "$MNT_CHECK"

    if [ "$PUBLISH" = "1" ]; then
        echo "==> appcast.xml を生成（EdDSA 署名）"
        FEED_DIR="$(mktemp -d)"
        trap 'rm -rf "$FEED_DIR"' EXIT
        cp "$DMG" "$FEED_DIR/"
        "$SPARKLE_BIN/generate_appcast" --account "$SPARKLE_ACCOUNT" \
            --download-url-prefix "https://github.com/chronista-club/lnx/releases/download/${RELEASE_TAG}/" \
            --link "https://github.com/chronista-club/lnx/releases/tag/${RELEASE_TAG}" \
            -o "$DIST/appcast.xml" "$FEED_DIR"
        grep -q 'sparkle:edSignature' "$DIST/appcast.xml" || { echo "appcast.xml に EdDSA 署名がありません" >&2; exit 1; }
        rm -rf "$FEED_DIR"
        trap - EXIT

        if ! gh release view "$RELEASE_TAG" >/dev/null 2>&1; then
            PRERELEASE=()
            case "$RELEASE_TAG" in *-*) PRERELEASE=(--prerelease) ;; esac
            gh release create "$RELEASE_TAG" --title "lnx $RELEASE_TAG" --generate-notes "${PRERELEASE[@]}" >/dev/null
        fi
        gh release upload "$RELEASE_TAG" "$DMG" "$DIST/appcast.xml" --clobber >/dev/null
        echo "==> 公開完了: $(gh release view "$RELEASE_TAG" --json url -q .url)"
    fi
fi
