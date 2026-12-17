<div align="center">
  <img src="assets/icon.svg" width="88" height="88" alt="TokenBar" />
  <h1>TokenBar</h1>
  <p>macOS 原生 AI 额度监控，Liquid Glass 胶囊悬浮在屏幕一侧，本地优先，不抢焦点。</p>
  <p>
    <a href="#快速开始"><img src="https://img.shields.io/badge/macOS_15%2B-354052?style=flat" alt="macOS 15+" /></a>
    <a href="Package.swift"><img src="https://img.shields.io/badge/Swift_6-354052?style=flat" alt="Swift 6" /></a>
    <a href="#隐私与开源协议"><img src="https://img.shields.io/badge/Local--First-354052?style=flat" alt="Local-First" /></a>
    <a href="LICENSE"><img src="https://img.shields.io/badge/MIT-354052?style=flat" alt="MIT" /></a>
  </p>
  <p>
    <a href="#核心设计">核心设计</a> ·
    <a href="#界面细节">界面细节</a> ·
    <a href="#支持的订阅源">订阅源</a> ·
    <a href="#快速开始">快速开始</a>
  </p>
  <img src="assets/demo.gif" width="860" alt="悬停查看各订阅余量，点击圆环切换详情，再拖动胶囊停靠到屏幕另一侧" />
</div>

## 核心设计

<table>
  <tr>
    <td width="50%" valign="top">
      <h3>Apple Liquid Glass 悬浮胶囊</h3>
      自动吸附到屏幕两侧，悬停看余量。<code>.popover</code> 与 <code>.behindWindow</code> 实时模糊背后窗口，适配降低透明度、增强对比度和减弱动态效果。
    </td>
    <td width="50%" valign="top">
      <h3>Hero 详情卡与速率预估</h3>
      双层宽幅双维度进度条直观对照余量与时间。内置 24 小时消耗图，按当前速率（<code>%/h</code>）估算重置余量或提前耗尽时间。
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>智能推荐与定向重置提醒</h3>
      菜单栏「优先」按余量和重置时间推荐平台。额度恢复后，系统通知会标明平台和周期。低额度预警不会因临界值附近的波动反复触发。
    </td>
    <td width="50%" valign="top">
      <h3>原生 Swift 6 · 100% 本地优先</h3>
      零第三方依赖，不占 Dock。凭证与用量历史仅保存在本机。<a href=".github/workflows/ci.yml">macOS CI</a> 运行 <a href="Tests/TokenBarCoreTests">109 项核心单元测试</a>，并验证打包与签名。
    </td>
  </tr>
</table>

## 界面细节

<p align="center">
  <a href="assets/preview-hud.svg"><img src="assets/preview-hud.svg" width="960" alt="TokenBar v1.1 界面细节，ChatGPT 余量为 82%，详情卡分别展示 5 小时和 7 天额度、重置预估与 24 小时消耗柱状图" /></a>
</p>
<p align="center">
  <sub>TokenBar v1.1 · 色条表示剩余额度，白线标出各周期的剩余时间占比。</sub>
</p>

## 支持的订阅源

| 订阅源 | 接入方式与可查额度 |
| :--- | :--- |
| ChatGPT | 复用 Codex 登录凭证 `~/.codex/auth.json`，读取 5 小时、7 天、代码审查等额度。 |
| Antigravity | 通过本机 `agy -p /usage` 查询 Gemini 和 Claude / GPT 模型组的周期额度。 |
| Gemini 网页版 | 复用应用内共享的 WebKit 登录态，读取用量页的余量和重置时间。 |
| Gemini 本机 | 默认关闭。启用后用 Gemini CLI 凭证或钥匙串查询 Pro、Flash 等模型额度。 |

## 快速开始

需要 macOS 15+ 和 Swift 6（Xcode 16+）。签名校验通过后，脚本会原子替换 `build/TokenBar.app`。

```bash
git clone https://github.com/LiuJH12138/TokenBar.git && cd TokenBar
swift test -Xswiftc -warnings-as-errors
./scripts/build_app.sh
ditto build/TokenBar.app /Applications/TokenBar.app && open /Applications/TokenBar.app
```

首次启动，**右键悬浮胶囊 → 偏好设置 → 通用**，可开启菜单栏图标或调整刷新频率。使用 Gemini 网页版时，在「订阅源」中登录 Google。

<details>
<summary>快捷操作一览</summary>

- **悬停胶囊** 展开余量。右键可选「常驻显示数字」或「立即刷新」。
- **点击圆环** 打开详情，切换百分比与速率。悬停柱状图可查单小时消耗。
- **拖动胶囊** 调整高度，拖过屏幕中线后松开即可换边。
- **再次点击同一圆环** 或点击外部关闭详情。胶囊或详情卡有焦点时也可按 <kbd>Esc</kbd>。
- **菜单栏弹窗内** 按 <kbd>⌘R</kbd> 刷新，按 <kbd>⌘,</kbd> 打开偏好设置。

</details>

<details>
<summary>构建参数与项目结构</summary>

```bash
VERSION=1.1.0 BUILD_NUMBER=2 ARCHS=universal ./scripts/build_app.sh
```

- `VERSION` 默认为 `1.1.0`，由三段数字组成。
- `BUILD_NUMBER` 默认为 `2`，须为无前导零的正整数。
- `ARCHS` 默认为 `native`（本机），可选 `universal`（双架构）、`arm64` 或 `x86_64`。

```text
TokenBar/
├── .github/workflows/ci.yml
├── .gitignore
├── LICENSE
├── Package.swift
├── README.md
├── Sources/
│   ├── TokenBarApp/
│   │   ├── Components/
│   │   │   ├── InspectorUsageChart.swift
│   │   │   ├── ProviderBrandIcon.swift
│   │   │   ├── ProviderCardView.swift
│   │   │   ├── QuotaPresentation.swift
│   │   │   ├── QuotaProgressBar.swift
│   │   │   ├── QuotaRingView.swift
│   │   │   └── SettingsPreviews.swift
│   │   ├── Views/
│   │   │   ├── FloatingHUDController.swift
│   │   │   ├── FloatingHUDView.swift
│   │   │   ├── GeminiWebLoginWindow.swift
│   │   │   ├── PopoverContentView.swift
│   │   │   ├── ProviderInspectorView.swift
│   │   │   └── SettingsView.swift
│   │   ├── MenuBarLabelView.swift
│   │   ├── Theme.swift
│   │   └── TokenBarApp.swift
│   └── TokenBarCore/
│       ├── Engine/
│       │   ├── AppSettings.swift
│       │   ├── NotificationManager.swift
│       │   ├── QuotaCoordinator.swift
│       │   ├── QuotaHistoryStore.swift
│       │   ├── ResetDetector.swift
│       │   └── SmartRecommendationEngine.swift
│       ├── Models/QuotaModels.swift
│       └── Providers/
│           ├── AntigravityProvider.swift
│           ├── ChatGPTProvider.swift
│           ├── GeminiLocalProvider.swift
│           ├── GeminiWebProvider.swift
│           ├── GeminiWebUsageParser.swift
│           ├── KeychainStore.swift
│           └── QuotaProvider.swift
├── Tests/TokenBarCoreTests/
│   ├── EngineTests.swift
│   ├── ProviderTests.swift
│   └── WebParserTests.swift
├── assets/
│   ├── demo.gif
│   ├── icon.svg
│   └── preview-hud.svg
└── scripts/
    ├── build_app.sh
    └── generate_icon.swift
```

</details>

## 隐私与开源协议

用量历史仅保存在这台 Mac 上，速率和重置预估均在本机计算。<br />
查询额度时直接访问对应服务或调用本机 CLI，TokenBar 不设中转服务器，不采集遥测数据。<br />
代码按 [MIT 许可协议](LICENSE) 开源。
