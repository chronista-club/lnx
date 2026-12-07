#!/usr/bin/env bash
#
# macOS .app バンドルの LC_RPATH と全 @rpath 動的リンク依存が、
# DYLD_* 環境変数や DerivedData 絶対パスなしで .app 内部だけで解決できることを機械検査する。
#
# 背景: XcodeGen の supportedDestinations: [iOS, macOS] は既定で iOS 用の
# @executable_path/Frameworks のみを出すため、@executable_path/../Frameworks が欠落すると
# Contents/Frameworks/Sparkle.framework を dyld が解決できず起動直後に SIGABRT する（mem_1ChmsUSCNXk67MwMGnsKkF）。
#
set -euo pipefail

APP_ARG="${1:?使い方: $0 <path/to/App.app>}"
test -d "$APP_ARG" || { echo "rpath 検証失敗: ディレクトリが見つかりません: $APP_ARG" >&2; exit 1; }
APP_REAL="$(/bin/realpath "$APP_ARG")"
CONTENTS="$APP_REAL/Contents"
INFO_PLIST="$CONTENTS/Info.plist"
MACOS_DIR="$CONTENTS/MacOS"

test -f "$INFO_PLIST" || { echo "rpath 検証失敗: Info.plist が見つかりません: $INFO_PLIST" >&2; exit 1; }
MAIN_NAME="$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$INFO_PLIST")"
MAIN_BIN="$MACOS_DIR/$MAIN_NAME"
test -x "$MAIN_BIN" || { echo "rpath 検証失敗: メイン実行ファイルが見つかりません: $MAIN_BIN" >&2; exit 1; }
MAIN_DIR="$(/bin/realpath "$(dirname "$MAIN_BIN")")"

extract_rpaths() {
    local bin="$1"
    /usr/bin/otool -l "$bin" | awk '
        /cmd LC_RPATH/ { in_rpath = 1; next }
        in_rpath && $1 == "path" {
            sub(/^[[:space:]]*path /, "")
            sub(/ \(offset [0-9]+\)$/, "")
            print
            in_rpath = 0
        }
    '
}

MAIN_RPATHS="$(extract_rpaths "$MAIN_BIN")"
if ! printf '%s\n' "$MAIN_RPATHS" | grep -Fxq "@executable_path/../Frameworks"; then
    echo "rpath 検証失敗: $MAIN_BIN の LC_RPATH に @executable_path/../Frameworks がありません:" >&2
    if [ -n "$MAIN_RPATHS" ]; then
        while IFS= read -r line; do
            [ -n "$line" ] && printf '  %s\n' "$line" >&2
        done <<< "$MAIN_RPATHS"
    else
        echo "  (空)" >&2
    fi
    exit 1
fi

for bin in "$MACOS_DIR"/*; do
    [ -f "$bin" ] || continue
    file_info="$(/usr/bin/file -b "$bin")"
    printf '%s\n' "$file_info" | grep -q "Mach-O" || continue

    bin_dir="$(/bin/realpath "$(dirname "$bin")")"
    own_rpaths="$(extract_rpaths "$bin")"

    # MH_DYLIB (<Exec>.debug.dylib や __preview.dylib) は dyld 実行時にメイン実行ファイルの LC_RPATH を継承する。
    # 独立した MH_EXECUTE (lnx-server 等の helper 実行ファイル) は自身の LC_RPATH のみで解決する。
    if printf '%s\n' "$file_info" | grep -q "dynamically linked shared library"; then
        candidate_rpaths="$(printf '%s\n%s\n' "$MAIN_RPATHS" "$own_rpaths")"
        self_id="$(/usr/bin/otool -D "$bin" | sed -n '2p' | awk '{$1=$1; print}')"
    else
        candidate_rpaths="$own_rpaths"
        self_id=""
    fi

    deps="$(/usr/bin/otool -L "$bin" | tail -n +2 | awk '{print $1}' | grep '^@rpath/' || true)"
    [ -n "$deps" ] || continue

    while IFS= read -r dep; do
        [ -n "$dep" ] || continue
        [ "$dep" = "$self_id" ] && continue
        rel="${dep#@rpath/}"
        resolved=0
        while IFS= read -r rp; do
            [ -n "$rp" ] || continue
            # DerivedData 等の絶対パス LC_RPATH は無視し、バンドル相対 (@executable_path / @loader_path) のみ許可
            case "$rp" in
                @executable_path*)
                    base="$MAIN_DIR${rp#@executable_path}"
                    ;;
                @loader_path*)
                    base="$bin_dir${rp#@loader_path}"
                    ;;
                *)
                    continue
                    ;;
            esac
            cand="$base/$rel"
            [ -f "$cand" ] || continue
            cand_real="$(/bin/realpath -q "$cand" || true)"
            if [ -n "$cand_real" ] && [[ "$cand_real" == "$APP_REAL/"* ]]; then
                resolved=1
                break
            fi
        done <<< "$candidate_rpaths"

        if [ "$resolved" != "1" ]; then
            echo "rpath 検証失敗: $bin の依存 $dep が .app 内のバンドル相対 LC_RPATH だけで解決できません（起動時 dyld クラッシュの原因）" >&2
            echo "  候補 LC_RPATH:" >&2
            while IFS= read -r line; do
                [ -n "$line" ] && printf '    %s\n' "$line" >&2
            done <<< "$candidate_rpaths"
            exit 1
        fi
    done <<< "$deps"
done

echo "    ✓ [rpath] Mach-O LC_RPATH & @rpath 依存解決 OK: $APP_ARG"
