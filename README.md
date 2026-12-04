<div align="center">
  <img src="assets/icon.svg" alt="TokenBar Icon" width="96" height="96" />

  <h1>TokenBar</h1>

  <p>
    <strong>为多模型订阅用户打造的 macOS 原生 AI 额度悬浮监控</strong><br />
    Apple Liquid Glass 侧边圆环 HUD · 菜单栏常驻 · 实时消耗速率与重置回满提醒
  </p>

  <p>
    <a href="#快速开始"><img src="https://img.shields.io/badge/macOS-15%2B-000000?style=flat-square&logo=apple&logoColor=white" alt="macOS 15+" /></a>
    <a href="Package.swift"><img src="https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6.0" /></a>
    <img src="https://img.shields.io/badge/UI-SwiftUI%20%2B%20AppKit-0A84FF?style=flat-square" alt="SwiftUI + AppKit" />
    <img src="https://img.shields.io/badge/Privacy-100%25%20Local--First-10B981?style=flat-square" alt="100% Local-First" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-6366F1?style=flat-square" alt="MIT License" /></a>
  </p>

  <p>
    <a href="#交互演示">交互演示</a> ·
    <a href="#核心特性">核心特性</a> ·
    <a href="#支持的订阅源">支持平台</a> ·
    <a href="#快速开始">快速开始</a> ·
    <a href="#隐私与安全">隐私安全</a> ·
    <a href="#项目架构">项目架构</a>
  </p>
</div>

<br />

<div align="center">
  <img src="assets/demo.gif" alt="TokenBar Apple Liquid Glass HUD Interactive Demo" width="100%" />
</div>

<br />

## 为什么做 TokenBar？

如果你同时订阅了 **ChatGPT**、**Antigravity（反重力）**、**Gemini** 等多个 AI 套餐，一定经常遇到这些烦恼：

- 不知道哪个订阅现在余量最充足、哪个快到 5 小时/7 天重置节点；
- 每次查看都要反复切换网页、IDE 或终端命令，打断编码心流；
- 额度刚刚重置回满却忘了用，白白浪费一个周期。

**TokenBar** 用一套极致克制的 macOS 原生交互把所有订阅收拢到屏幕一侧：静息时只留几枚通透的发光圆环，悬停看百分比，点击看消耗速率、预计余量与 24 小时消耗曲线——**抬眼即知，不抢焦点，不离桌面**。

---

## 交互演示

| 阶段 | 交互方式 | 视觉与信息层次 |
| :---: | :--- | :--- |
| **① 静息态** | 贴边常驻，不拦截周围点击 | Apple Liquid Glass 透明毛玻璃胶囊，每个订阅化作带品牌矢量图标的发光圆环 |
| **② 悬停态** | 鼠标轻扫平滑弹簧展开 | 圆环旁浮现等宽彩色剩余百分比（也可右键切换为常驻显示数字） |
| **③ 点击态** | 点击任意圆环弹出毛玻璃详情卡 | 四列对齐展示各周期窗口、双维度进度条、实时 `%/h` 消耗速率、重置预估与 **24h 分段柱状图** |
| **④ 自由停靠** | 直接拖拽胶囊或右键切换 | 支持上下任意高度定位，拖过屏幕中线自动磁吸至屏幕左/右边缘并镜像展开方向 |

---

## 核心特性

<table>
  <tr>
    <td width="50%">
      <h3>🧊 Apple Liquid Glass 透明悬浮 HUD</h3>
      采用 macOS 原生 <code>NSVisualEffectView (.hudWindow + .behindWindow)</code> 实时柔焦折射底层壁纸与窗口，无厚重黑底与黑阴影，自动适配系统深浅色模式。
    </td>
    <td width="50%">
      <h3>⚡ 实时消耗速率与重置预估</h3>
      本地持续采样计算 <code>%/h</code> 消耗速率，冷启动即结合周期均值给出 <code>→ XX%</code>（重置时预计余量）或 <code>~X.Xh</code>（耗尽预警）。
    </td>
  </tr>
  <tr>
    <td width="50%">
      <h3>📊 24h 分段消耗柱状图</h3>
      独立本地历史引擎持久化记录 48 小时配额变化，点击圆环即可悬停回溯过去 24 小时每小时的消耗波峰。
    </td>
    <td width="50%">
      <h3>🔔 重置回满定向提醒</h3>
      在每个重置时间点后自动补刷，一旦额度恢复至 100% 立即推送 macOS 系统通知；另支持低额度自定义阈值预警与开机自启动。
    </td>
  </tr>
  <tr>
    <td width="50%">
      <h3>🧭 双维度进度条 & 智能排序</h3>
      彩色条代表剩余额度、竖线标记距重置剩余时间，一眼判断消耗节奏；支持在菜单栏切换「全部 / 优先」排序。
    </td>
    <td width="50%">
      <h3>🪶 纯原生 Swift 6 · 极致轻量</h3>
      零第三方依赖，常驻顶部菜单栏（不占程序坞），支持「微缩细条 / 细条 + 百分比 / 极简图标」三种菜单栏样式与一键显隐 HUD。
    </td>
  </tr>
</table>

---

## 支持的订阅源

| 订阅源 | 读取方式 | 支持维度 | 备注 |
| :--- | :--- | :--- | :--- |
| **ChatGPT** | 自动复用 `~/.codex/auth.json` | 5 小时窗口、7 天配额、代码审查、附加额度与精确重置时间 | 零额外配置，自动关联 |
| **Antigravity（反重力）** | 官方无交互 `agy -p /usage --output-format json` | **Gemini 模型组**与 **Claude / GPT 模型组**的 5 小时 & 7 天配额 | 零 Token 消耗，自动禁用后台自更新 |
| **Gemini 网页版** | 内置共享登录态 Safari WebKit（`gemini.google.com/usage`） | 网页端各配额窗口百分比与重置时间 | 内置原生登录窗口，后台常驻热视图稳定同步 |
| **Gemini 本机（旧版）** | `~/.gemini/oauth_creds.json` / macOS 钥匙串 | Gemini Pro / Flash 模型级配额 | 默认折叠，企业/Workspace 用户可在设置开启 |

---

## 快速开始

### 环境要求
- **macOS 15 (Sequoia)** 或更高版本
- **Xcode 16+ / Swift 6** 工具链

### 本地构建与安装

```bash
# 1. 克隆仓库
git clone https://github.com/LiuJH12138/TokenBar.git
cd TokenBar

# 2. 运行全量核心单元测试（严格零警告）
swift test -Xswiftc -warnings-as-errors

# 3. 打包原生 macOS 应用（输出至 build/TokenBar.app）
./scripts/build_app.sh

# 4. 安装到「应用程序」并启动
cp -R build/TokenBar.app /Applications/
open -a /Applications/TokenBar.app
```

> **提示**：首次打开后，可在菜单栏 **TokenBar → 齿轮 → 通用** 中开启「开机自动启动」，并在 **通知** 中点击「发送测试通知」授予系统通知权限。

### 快捷操作

| 操作 | 效果 |
| :--- | :--- |
| **悬停悬浮胶囊** | 展开各订阅实时剩余百分比 |
| **点击任意圆环** | 在侧边弹出毛玻璃详情卡（支持切换 `%` / `🔥` 速率视图） |
| **按住胶囊拖拽** | 上下自由调整停靠高度，拖过中线自动磁吸左/右边缘 |
| **右键悬浮胶囊** | 快速刷新、切换常驻数字、切换左右停靠或隐藏悬浮条 |
| **`Esc` / 点击外部** | 丝滑关闭详情卡 |
| **`⌘R` / `⌘,`** | 在菜单栏弹窗内立即刷新 / 打开偏好设置 |

---

## 隐私与安全

- **100% 本地运行**：无任何云端中转服务器、无埋点统计、无遥测上报。
- **凭证绝不外泄**：所有 OAuth Token、本地登录态与 WebKit Cookie 均只保存在你的 Mac 本地或 macOS 钥匙串中，仅直连对应模型厂商官方接口或调用官方本机 CLI。
- **开放可审计**：全部核心引擎与界面代码均以纯 Swift 实现，无任何闭源二进制依赖。

---

## 项目架构

```text
TokenBar/
├── Package.swift
├── assets/
│   ├── icon.svg                         # 矢量应用图标
│   └── preview-hud.svg                  # README 交互演示图
├── scripts/
│   ├── generate_icon.swift              # 自动生成 macOS .icns 图标
│   └── build_app.sh                     # Release 编译、打包与签名脚本
├── Sources/
│   ├── TokenBarCore/                    # 纯本地核心引擎（无 UI 依赖）
│   │   ├── Models/QuotaModels.swift     # 统一配额、窗口、速率与重置模型
│   │   ├── Providers/                   # ChatGPT / Antigravity / Gemini Web / Gemini Local
│   │   └── Engine/                      # 调度协调、历史速率存储、重置检测、推荐与通知
│   └── TokenBarApp/                     # macOS 原生 SwiftUI + AppKit 应用层
│       ├── Theme.swift                  # Apple Liquid Glass 材质与自适应色板
│       ├── MenuBarLabelView.swift       # 顶部菜单栏多色微缩进度条
│       ├── Components/                  # 矢量品牌图标、圆环组件、双维度进度条
│       └── Views/                       # 悬浮胶囊 HUD、详情卡、菜单栏弹窗、设置与登录窗
└── Tests/
    └── TokenBarCoreTests/               # 24 项核心单元测试（解析、速率、重置与协调器）
```

---

## 开源协议

本项目基于 [MIT License](LICENSE) 开源，欢迎 Star、Issue 与 PR。
