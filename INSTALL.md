# 安装说明

## 前置条件

- macOS
- Xcode Command Line Tools：`xcode-select --install`
- OpenToken 已安装或可通过你的生财接入命令安装

## 安装

```bash
curl -fsSL https://raw.githubusercontent.com/mollyliuxiaoli/tokenrank-menubar-custom/main/install.sh | bash -s -- \
  "<你的生财 OpenToken webhook>" \
  "<你的生财 userId>"
```

安装完成后，菜单栏会出现 TokenRank 图标。

## 手动启动

```bash
open ~/Applications/TokenRank.app
```

## 卸载

```bash
launchctl bootout "gui/$(id -u)" "$HOME/Library/LaunchAgents/com.local.token-usage-menubar.plist" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/com.local.token-usage-menubar.plist"
rm -rf "$HOME/Applications/TokenRank.app"
```

如需删除配置：

```bash
rm -rf "$HOME/.tokenrank-menubar"
```
