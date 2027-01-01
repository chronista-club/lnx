#!/bin/sh
# Mac 版 lnx creare に lnx-server を同梱する（project.yml の postBuildScripts から。iOS では何もしない）。
#
#   Contents/MacOS/lnx-server                                     … repo の cargo build の成果物を写して署名
#   Contents/Library/LaunchAgents/tech.anycreative.lnx-server.plist … SMAppService.agent(plistName:) が登録する
#
# Debug は dev profile、Release は --release。cargo は Xcode の env を剥がして呼ぶ
# （MACOSX_DEPLOYMENT_TARGET などが端末の cargo build と違うと、rustc が全 crate を作り直す）
# PATH は rustup の cargo と、club-unison の build が呼ぶ protoc（brew）が見つかるだけにする
set -eu

# GENERATE_INFOPLIST_FILE=YES は CFBundleName を $(PRODUCT_NAME) で上書きするため、
# .app 署名前のこの段階（iOS / macOS 共通）で表示名 "Lnx Create" に揃える
PLIST="${TARGET_BUILD_DIR}/${INFOPLIST_PATH}"
if [ -f "${PLIST}" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleName Lnx Create" "${PLIST}"
fi

[ "${PLATFORM_NAME:-}" = "macosx" ] || exit 0

ROOT="$(cd "${PROJECT_DIR}/../.." && pwd)"
case "${CONFIGURATION}" in
    Release) PROFILE=release; FLAG=--release ;;
    *) PROFILE=debug; FLAG= ;;
esac

echo "lnx-server & lnx-cli を build（${PROFILE}）"
# shellcheck disable=SC2086 # FLAG は空か 1 語
env -i HOME="${HOME}" USER="${USER:-}" TMPDIR="${TMPDIR:-/tmp}" PATH="${HOME}/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    cargo build -q -p lnx-server -p lnx-cli ${FLAG} --manifest-path "${ROOT}/Cargo.toml"
SOURCE="${ROOT}/target/${PROFILE}/lnx-server"
CLI_SOURCE="${ROOT}/target/${PROFILE}/lnx"
[ -x "${SOURCE}" ] || { echo "error: ${SOURCE} が無い（cargo build の成果物）" >&2; exit 1; }
[ -x "${CLI_SOURCE}" ] || { echo "error: ${CLI_SOURCE} が無い（cargo build の成果物）" >&2; exit 1; }

CONTENTS="${TARGET_BUILD_DIR}/${CONTENTS_FOLDER_PATH}"
DEST="${CONTENTS}/MacOS/lnx-server"
CLI_DEST="${CONTENTS}/MacOS/lnx"
AGENTS="${CONTENTS}/Library/LaunchAgents"
mkdir -p "${CONTENTS}/MacOS" "${AGENTS}"
# 走っている常駐の実行ファイルを壊さないよう、隣に写してから rename で差し替える
cp "${SOURCE}" "${DEST}.new"
mv -f "${DEST}.new" "${DEST}"
cp "${CLI_SOURCE}" "${CLI_DEST}.new"
mv -f "${CLI_DEST}.new" "${CLI_DEST}"
cp "${PROJECT_DIR}/LaunchAgents/tech.anycreative.lnx-server.plist" "${AGENTS}/"
plutil -lint -s "${AGENTS}/tech.anycreative.lnx-server.plist"

# 入れ子の実行ファイルは .app より先に署名する（.app の署名は中身が署名済みであることを求める）。
# MAS / TestFlight 構成（LNX_APP_STORE=1）では App Sandbox + App Group entitlements を付与する。
# identity が無い（署名しないビルド）なら ad-hoc
if [ "${LNX_APP_STORE:-0}" = "1" ]; then
    SERVER_ENTITLEMENTS="${PROJECT_DIR}/Entitlements/LnxServer-AppStore-macOS.entitlements"
    CLI_ENTITLEMENTS="${PROJECT_DIR}/Entitlements/LnxCli-AppStore-macOS.entitlements"
    codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" --options runtime \
        --entitlements "${SERVER_ENTITLEMENTS}" \
        --identifier tech.anycreative.lnx-server "${DEST}"
    codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" --options runtime \
        --entitlements "${CLI_ENTITLEMENTS}" \
        --identifier tech.anycreative.lnx-cli "${CLI_DEST}"
else
    codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" --options runtime \
        --identifier tech.anycreative.lnx-server "${DEST}"
    codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" --options runtime \
        --identifier tech.anycreative.lnx-cli "${CLI_DEST}"
fi
echo "同梱: ${DEST}, ${CLI_DEST}"
