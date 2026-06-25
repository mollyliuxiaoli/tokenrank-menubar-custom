#!/usr/bin/env bash
set -euo pipefail

REPO_URL="${TOKENRANK_REPO_URL:-https://github.com/mollyliuxiaoli/tokenrank-menubar-custom.git}"
WEBHOOK_URL="${1:-${OPENTOKEN_WEBHOOK_URL:-}}"
USER_ID="${2:-${TOKENRANK_USER_ID:-}}"

if [[ ! -f "Package.swift" || ! -d "Sources/TokenRankMenuBar" ]]; then
  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "$TMP_DIR"' EXIT
  echo "▸ 下载 TokenRank 菜单栏应用..."
  git clone --depth 1 "$REPO_URL" "$TMP_DIR/tokenrank-menubar" >/dev/null
  cd "$TMP_DIR/tokenrank-menubar"
  exec bash "./install.sh" "$WEBHOOK_URL" "$USER_ID"
fi

APP_NAME="TokenRank.app"
INSTALL_DIR="${TOKENRANK_INSTALL_DIR:-$HOME/Applications}"
APP_DIR="$INSTALL_DIR/$APP_NAME"
LAUNCH_AGENT_DIR="$HOME/Library/LaunchAgents"
PLIST="$LAUNCH_AGENT_DIR/com.local.token-usage-menubar.plist"
CONFIG_DIR="$HOME/.tokenrank-menubar"
CONFIG_FILE="$CONFIG_DIR/config.json"
OPENTOKEN_CONFIG_DIR="$HOME/.opentoken"
OPENTOKEN_CONFIG_FILE="$OPENTOKEN_CONFIG_DIR/config.json"

if ! command -v opentoken >/dev/null 2>&1 && [[ ! -x "$HOME/.local/bin/opentoken" ]]; then
  if [[ -n "$WEBHOOK_URL" ]]; then
    echo "▸ 安装并接入 OpenToken..."
    curl -fsSL https://scys.com/tokenrank/install.sh | sh -s -- "$WEBHOOK_URL"
  else
    echo "⚠ 未检测到 opentoken。菜单栏应用会安装，但需要先安装 OpenToken 才能显示本机用量。"
  fi
fi

if ! command -v swift >/dev/null 2>&1; then
  echo "✗ 未检测到 swift。请先安装 Xcode Command Line Tools：xcode-select --install"
  exit 1
fi

echo "▸ 构建 TokenRank 菜单栏应用..."
swift build -c release

pkill -x TokenRankMenuBar >/dev/null 2>&1 || true

mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources" "$LAUNCH_AGENT_DIR"
cp ".build/release/TokenRankMenuBar" "$APP_DIR/Contents/MacOS/TokenRankMenuBar"
cp "Info.plist" "$APP_DIR/Contents/Info.plist"
chmod +x "$APP_DIR/Contents/MacOS/TokenRankMenuBar"

codesign --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 || true

mkdir -p "$CONFIG_DIR"
python3 - "$CONFIG_FILE" "$USER_ID" <<'PY'
import json
import os
import sys

path, user_id = sys.argv[1:3]
config = {}
if os.path.exists(path):
    try:
        with open(path, "r", encoding="utf-8") as f:
            config = json.load(f)
    except Exception:
        config = {}
config["refreshSeconds"] = int(config.get("refreshSeconds") or 60)
if user_id:
    config["userId"] = int(user_id)
with open(path, "w", encoding="utf-8") as f:
    json.dump(config, f, ensure_ascii=False, indent=2)
    f.write("\n")
PY

if [[ -n "$WEBHOOK_URL" ]]; then
  mkdir -p "$OPENTOKEN_CONFIG_DIR"
  python3 - "$OPENTOKEN_CONFIG_FILE" "$WEBHOOK_URL" <<'PY'
import json
import os
import sys

path, webhook = sys.argv[1:3]
config = {}
if os.path.exists(path):
    try:
        with open(path, "r", encoding="utf-8") as f:
            config = json.load(f)
    except Exception:
        config = {}
config["webhook_url"] = webhook
with open(path, "w", encoding="utf-8") as f:
    json.dump(config, f, ensure_ascii=False, indent=2)
    f.write("\n")
PY
  if command -v opentoken >/dev/null 2>&1 || [[ -x "$HOME/.local/bin/opentoken" ]]; then
    OPENTOKEN_BIN="$(command -v opentoken || true)"
    [[ -n "$OPENTOKEN_BIN" ]] || OPENTOKEN_BIN="$HOME/.local/bin/opentoken"
    "$OPENTOKEN_BIN" upload >/dev/null 2>&1 || true
    "$OPENTOKEN_BIN" service install >/dev/null 2>&1 || true
  fi
fi

cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.local.token-usage-menubar</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/open</string>
    <string>$APP_DIR</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
</dict>
</plist>
PLIST

launchctl bootout "gui/$(id -u)" "$PLIST" >/dev/null 2>&1 || true
launchctl bootstrap "gui/$(id -u)" "$PLIST" >/dev/null 2>&1 || true
open "$APP_DIR"

echo "✓ 已安装: $APP_DIR"
echo "✓ 已设置开机启动: $PLIST"
echo "✓ 菜单栏会显示生财排名、本机 Token 用量、工具拆分和 Codex 套餐额度。"
