# 用量监控（Pulse）

macOS 菜单栏 AI 额度监控工具。应用显示名称为「用量监控」，内部文件名仍为 `Pulse.app`（bundle id 与配置目录保持不变，以兼容已有配置）。把 Codex、Antigravity、Gemini、WorkBuddy 的剩余额度收进一个小巧的菜单栏图标，悬停即可看明细，支持悬浮窗与多种进度样式。

## 功能

- **菜单栏双进度条**：默认显示 5 小时额度（`5h`）与周额度（`w`），去重不重复。
- **悬停明细**：弹出面板逐项展示各额度窗口的剩余量与重置时间。
- **悬浮窗模式**：独立的简洁悬浮窗，可自定义位置、尺寸、字体颜色与背景。
- **进度样式**：圆环 / 进度条自由切换，颜色、圆角、宽度可调，设置页实时预览。
- **多 AI 管理**：可启用/停用、切换当前显示的服务，设置页一键切换。
- **自动采集**：Codex / Antigravity 读本地 CLI，Gemini / WorkBuddy 读你自己的网页会话，无需手填额度。
- **统一刷新频率**：Gemini / WorkBuddy 的网页读取与界面刷新共用设置里的「自动刷新间隔」（2/3/5/10/30 秒），改完立即生效且重启后记住。读取串行化，不会因间隔过小而并发冲突。

## 支持的 AI

| 服务 | 数据来源 | 显示内容 |
| --- | --- | --- |
| Codex | 本地 `codex` CLI | 5 小时 / 周额度 |
| Antigravity | 本地 `agy` CLI | Gemini 模型 5 小时 / 周额度 |
| Gemini | Gemini 网页会话（需登录一次） | 5 小时 / 周额度 |
| WorkBuddy | WorkBuddy 网页会话（需登录一次） | 积分余额（如 `2,586.78`） |

## 安装

从 [Releases](../../releases) 下载安装包：

- **`Pulse-1.0.dmg`**：双击打开，把 Pulse 拖进 Applications 文件夹。
- **`Pulse-1.0.zip`**：解压后直接把 `Pulse.app` 拖进 Applications。

支持 **macOS 13.0+**，通用二进制（Apple Silicon + Intel）。

### 首次打开（重要）

应用未使用 Apple 开发者证书签名，macOS 会提示「无法打开，因为来自身份不明的开发者」。任选一种方式：

**方式 A — 右键打开（最简单）**
在 Applications 里右键点击「用量监控」（Pulse.app）→ 选「打开」→ 弹窗里再点「打开」。之后即可正常双击启动。

**方式 B — 终端移除隔离属性**

```bash
xattr -cr /Applications/Pulse.app
open /Applications/Pulse.app
```

**方式 C — 系统设置**
双击被拦截后，打开「系统设置 → 隐私与安全性」，在底部找到被阻止的「用量监控」，点「仍要打开」。

## 使用

启动后菜单栏出现「用量监控」图标（LSUIElement 应用，不占 Dock）。点击图标展开面板。

### Gemini / WorkBuddy 登录

这两个服务的额度属于登录后的私有数据，需要授权一次网页会话：

1. 点击菜单栏图标 → 设置（齿轮图标）。
2. 进入 **AI 配置**。
3. 对 Gemini / WorkBuddy 点「登录网页版」，在弹窗里登录。
4. 看到额度出现即完成。会话保存在本机，之后每 10 分钟自动读取，**无需重复登录**。

Gemini 也可保持 Gemini.app 的用量页打开，应用会被动读取界面文字。

### 配置存储

所有配置与会话都在 `~/.config/pulse/`：

- `providers.json` — AI 服务配置
- `progress.json` — 进度条样式
- `floating.json` — 悬浮窗配置
- `workbuddy-session.json` / `gemini-*` — 网页会话凭证（仅本机）

应用 **不读取浏览器 cookie**，不使用登录凭据提取工具。网页会话由应用自己的 WKWebView 托管，登录后才产生，只用于读取额度页面。

## 从源码构建

需要 macOS 13+ 与 Swift 5.9+（Xcode 命令行工具）：

```bash
git clone https://github.com/gameliujunyu/pulse.git
cd pulse
zsh build.sh
```

产物为 `Pulse.app`。脚本用 `--disable-sandbox` 以支持本地 SwiftPM 构建。

## 项目结构

```
Sources/Pulse/
├── main.swift                   # 入口、菜单栏状态项、定时刷新
├── AIQuotaStore.swift           # 额度采集、快照缓存与聚合
├── AIProviderConfig.swift       # AI 服务注册表与配置校验
├── GeminiWebSession.swift       # Gemini 网页会话
├── WorkBuddyWebSession.swift    # WorkBuddy 网页会话与积分解析
├── GeminiUsageReader.swift      # Gemini 用量页文本解析
├── MetricPanelView.swift        # 菜单栏弹出面板
├── QuotaDetailView.swift        # 悬停明细
├── FloatingWindowController.swift / FloatingCompactView.swift / FloatingConfig.swift
├── SettingsWindowController.swift  # 设置窗口
├── ProgressStyle.swift / ProgressStyleStore.swift / ProgressIndicator.swift
└── Metrics.swift / QuotaDisplayConfig.swift / BrandIcon.swift
```

## 隐私

- 所有额度数据、配置、登录会话**只存在本机**，不上传任何服务器。
- 网页会话使用独立的 WKWebView 数据存储，不访问你的浏览器 cookie。
- 仓库不包含任何登录凭证或快照文件。

## License

MIT
