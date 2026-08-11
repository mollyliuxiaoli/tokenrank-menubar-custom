# TokenRank 独立项目说明

TokenRank 是一个独立的 macOS 菜单栏小应用，用来把本机 AI 编程工具的 token 使用情况、Codex 套餐额度和生财有术 Token 排行榜聚合到一个状态栏入口里。

## 项目定位

这个项目只负责 TokenRank 菜单栏能力，不依赖 Hermes 项目目录。后续维护、打包、安装、发给别人使用，都以本目录为准：

```text
/Users/molly/Documents/TokenRank
```

## 核心能力

- 菜单栏实时展示：生财今日排名、今日 token 总用量、Codex 套餐剩余额度。
- 弹窗看板：展示 Codex 额度圆环、生财排名、本机今日用量、按工具和按模型拆分。
- 本机统计：读取 OpenToken 本地汇总，口径包含 `input + output + cache_read + cache_write`，和生财排行总 token 更一致。
- 远端排行：通过生财 TokenRank 接口读取当前用户的今日排名和总量。
- Codex 额度：通过 Codex / ChatGPT 官方额度接口读取套餐窗口，避免用不可信日志推算。
- 自动刷新：LaunchAgent 开机启动，菜单栏应用默认 60 秒刷新一次。
- 手动刷新：弹窗底部提供刷新按钮，并展示刷新中、已刷新、刷新失败状态。

## 数据来源

- `~/.opentoken/config.json`：OpenToken 上报 webhook 配置。
- `~/.opentoken/*`：OpenToken 本地扫描缓存、状态和同步日志。
- `~/.tokenrank-menubar/config.json`：菜单栏应用配置，包含 `userId` 和刷新间隔。
- `~/.codex/auth.json`：用于读取 Codex 套餐额度的本机登录凭据。
- 生财接口：读取排行榜和个人排名。

## 关键文件

- `Sources/TokenRankMenuBar/main.swift`：菜单栏应用主程序。
- `install.sh`：一键安装脚本，会构建 app、写配置、安装 LaunchAgent。
- `README.md`：公开仓库说明和一键安装示例。
- `PRODUCT.md`：产品能力说明。
- `INSTALL.md`：安装、启动、卸载说明。

## 本机维护命令

构建：

```bash
cd /Users/molly/Documents/TokenRank
swift build -c release
```

安装到本机：

```bash
cd /Users/molly/Documents/TokenRank
bash ./install.sh "<你的生财 OpenToken webhook>" "<你的生财 userId>"
```

查看 OpenToken 今日本地数据：

```bash
~/.local/bin/opentoken preview --json --since "$(date +%F)"
```

检查 OpenToken 同步进程：

```bash
launchctl list | grep opentoken
tail -80 ~/.opentoken/daemon.log
```

检查菜单栏应用：

```bash
pgrep -fl TokenRankMenuBar
open ~/Applications/TokenRank.app
```

## 发布方式

这个目录已经绑定 GitHub 仓库：

```text
https://github.com/mollyliuxiaoli/tokenrank-menubar-custom
```

提交和推送：

```bash
cd /Users/molly/Documents/TokenRank
git status
git add .
git commit -m "你的提交说明"
git push origin main
```

## 隐私边界

公开仓库不要写死个人 webhook、生财 userId、Codex token 或任何本机日志内容。个人参数只在安装时通过命令参数写入本机配置文件。
