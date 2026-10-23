#!/usr/bin/env bash
set -euo pipefail

REPO="${TAIERSPEED_REPO:-MiaM1ku/taierspeedtest}"
BIN="/usr/local/bin/taierspeedtest"

# 已经安装，直接运行并传递参数
if [ -x "$BIN" ]; then
    exec "$BIN" "$@"
fi

OS="$(uname -s | tr '[:upper:]' '[:lower:]')"
ARCH="$(uname -m)"

case "$ARCH" in
    x86_64|amd64) ARCH=amd64 ;;
    aarch64|arm64) ARCH=arm64 ;;
    *)
        echo "[X] 不支持的架构: $ARCH" >&2
        exit 1
        ;;
esac

if [ "$OS" != "linux" ]; then
    echo "[X] 当前仅提供 Linux 预编译包" >&2
    exit 1
fi

# 安装到 /usr/local/bin 通常需要 root 权限
SUDO=()
if [ "$EUID" -ne 0 ]; then
    if ! command -v sudo >/dev/null 2>&1; then
        echo "[X] 安装需要 root 权限，请使用 root 用户运行或安装 sudo。" >&2
        exit 1
    fi
    SUDO=(sudo)
fi

ASSET="taierspeedtest-${OS}-${ARCH}"
API="https://api.github.com/repos/${REPO}/releases/latest"

echo "[i] 获取 ${REPO} 最新版本..." >&2
JSON="$(curl -fsSL "$API")"
URL="$(printf '%s' "$JSON" |
    grep -oE "https://[^\"]+/${ASSET}" |
    head -n1)"

if [ -z "$URL" ]; then
    echo "[X] 未找到 ${ASSET}，请检查 Release：" >&2
    echo "https://github.com/${REPO}/releases" >&2
    exit 1
fi

# 先下载到临时文件，下载成功后再安装
TMP_FILE="$(mktemp)"
trap 'rm -f "$TMP_FILE"' EXIT

echo "[i] 下载 ${ASSET}..." >&2
curl -fL --retry 3 -o "$TMP_FILE" "$URL"

"${SUDO[@]}" install -d /usr/local/bin
"${SUDO[@]}" install -m 0755 "$TMP_FILE" "$BIN"

rm -f "$TMP_FILE"
trap - EXIT

echo "[i] 已安装到 ${BIN}" >&2
echo "[i] 后续直接运行：taierspeedtest" >&2

exec "$BIN" "$@"
