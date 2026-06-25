# TokenRank MenuBar Custom

macOS 菜单栏工具，用于查看：

- 生财有术 Token 榜今日排名
- 本机 OpenToken 今日用量和工具拆分
- Codex 5 小时 / 1 周额度窗口
- 60 秒自动刷新和手动刷新

## 一键安装

公开仓库不要写死你的生财上报链接。安装时传入：

```bash
curl -fsSL https://raw.githubusercontent.com/mollyliuxiaoli/tokenrank-menubar-custom/main/install.sh | bash -s -- \
  "<你的生财 OpenToken webhook>" \
  "<你的生财 userId>"
```

示例格式：

```bash
curl -fsSL https://raw.githubusercontent.com/mollyliuxiaoli/tokenrank-menubar-custom/main/install.sh | bash -s -- \
  "https://scys.com/tokenrank/api/subapp/u/xxxx" \
  "123456"
```

## 配置

安装脚本会写入：

- `~/.tokenrank-menubar/config.json`
- `~/.opentoken/config.json`
- `~/Library/LaunchAgents/com.local.token-usage-menubar.plist`

配置示例：

```json
{
  "refreshSeconds": 60,
  "userId": 123456
}
```

## 隐私

菜单栏应用只读取本机 OpenToken 汇总、Codex 额度接口和生财榜单接口。不要把你的真实 webhook 提交到公开仓库。
