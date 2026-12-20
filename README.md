# JustRemote（轻远控）

恰如所需，不添纷扰。

JustRemote 是一款 **100% 纯 Swift、核心引擎与移动端零第三方依赖、专为苹果生态打造的原生 Mac 远控（macOS · iPhone · iPad）**：包含 macOS 菜单栏原生主机（Swift 6 / ScreenCaptureKit / VideoToolbox / Network.framework，应用壳内置 Sparkle 2 自动更新）与 iOS / iPadOS 原生客户端（SwiftUI + UIKit / AVSampleBufferDisplayLayer / UIHingeInteraction / Liquid Glass）——零 JavaScript、零 Node/Vite、零云端账号、零第三方中转，开箱即享丝滑无缝的跨设备协作。

---

## 为什么值得打开源码看看

| 能力维度 | 原生 Apple 工程实现 | 实测表现（Apple Silicon `arm64`） |
| :--- | :--- | :--- |
| **零拷贝硬件视频流（HEVC / H.264）** | `ScreenCaptureKit` `CVPixelBuffer` → GPU `VTPixelTransferSession` → `VTCompressionSession` 硬件 **HEVC / H.264** → iOS 零分配单通道 `AVSampleBufferDisplayLayer` | 局域网 `2400×1500` Retina 硬件 HEVC 增量帧低至 **`~800 B`**（H.264 增量帧 **`4.9 ms`**），iOS 解码 **`0.3 ms`**；无需 HTTPS |
| **零证书端到端加密（E2EE）** | `CryptoKit` 临时 `Curve25519` ECDH + `HKDF<SHA256>` 双向认证 + 硬件 **`AES-256-GCM`**（严格防重放 + 单 IP 认证限流 + iOS Keychain 存储令牌） | 明文 Token 永不上网线，校园网 / 公共局域网全程硬件加密 |
| **微区无损补丁 + 视口 1:1 Retina 补清** | 动态画面采用硬件 HEVC / H.264 视频流；静止、打字、悬停与双指缩放时自动裁剪 Retina 原生像素发送无损 PNG 局部补丁或视口补清（超大极端帧自动回退高质量 JPEG 防拥塞） | 微区无损补丁 **`0.3–0.5 ms`**（~2.9 KB），`1200×900` 视口均值 **`13.6 ms`** |
| **零遮挡全屏 + Mac 多指触控板** | `prefersStatusBarHidden` + `preferredScreenEdgesDeferringSystemGestures = .all` + `editingInteractionConfiguration = .none` 禁用系统三指撤销浮条 | 完整复刻 **三指拖移、三指上滑调度中心、三指下滑应用窗口、三指左右切桌面、四指抓/放、Taptic Engine 触觉反馈** |
| **120Hz 解耦原生光标** | 端侧 120Hz 驱动 8 种像素级 macOS 矢量光标（`arrow / ibeam / pointer / resize...`），Mac 端隐藏录屏光标并按需同步形态 | 指针移动零往返延迟 |
| **原生惯性滚动** | 透传 Apple 独占 `CGScrollPhase` / `CGMomentumScrollPhase` 滚动相位 | 原生级橡皮筋回弹与惯性滚动 |
| **AirDrop 式无感发现 + 相机直连** | Mac 广播 Bonjour `_justremote._tcp`（带 RFC 6763 TXT）；二维码采用 `justremote://pair?...` Deep Link | 打开 App 直接点附近的 Mac，或 iPhone 相机扫码直连 |
| **自适应虚拟屏（零黑边）** | macOS 端通过轻量 Objective-C shim 调用 `CGVirtualDisplay` SPI 创建与设备比例严格匹配的 2× Retina HiDPI 虚拟显示器，展开/旋转/半折动态调整分辨率，断开即自动销毁 | 零黑边、零拉伸畸变，全屏即原比例 |
| **按需系统音频转发与三重保险隐私幕布** | **音频默认关闭**（零 Mac 音频捕获与 5G 带宽开销，悬浮条一键 `🔇`→`🔊` 开启 48kHz AAC-LC 加密转发并自动静音 Mac）；隐私模式以 `SCContentFilter` 排除黑幕覆盖物理屏并隔离本地误触 | `⌃⌥⌘Esc` / 5 次连按 `Esc` / 菜单栏一键 / 断线自动解除，并实时推送状态到 iPhone |
| **Face ID 锁屏直输 · 双向传图 · 文件投送** | iOS Face ID + Keychain 认证后以底层 `CGEvent` 逐字键入密码（**不经剪贴板、绝不落盘**，默认安全填入不自动回车）；`frameType=6` 双向加密图片剪贴板（`<= 6 MB`）；AirDrop 式文件直传 `~/Downloads`（`<= 50 MB`） | 远端解锁锁屏与 `sudo`、截图秒同步、文件一键落盘访达定位 |
| **零配置局域网唤醒 + 自动同步 Tailscale** | 连接时自动同步 Mac 主网卡 MAC 地址与 Tailscale IP；内置防误触 **锁定输入（Lock Input）** 与按主机记忆阅读缩放比例 | 一键发送 WoL 唤醒休眠 Mac；后期再装 Tailscale 也无需重新扫码 |
| **极简工程与清晰分发边界** | **iOS / iPadOS 客户端** 0 第三方包、**100% Apple 公共 API**（已通过 App Store / TestFlight 合规验证）；**macOS 主机**核心引擎 `JustRemoteCore` 0 第三方包（`ScreenCaptureKit` / `VideoToolbox` + 轻量 `CGVirtualDisplay` ObjC shim），应用外壳集成 Sparkle 2 并以 Developer ID + Apple 公证分发 | 克隆仓库即可直接编译运行，无任何前端或云端依赖 |

---

## 系统数据流

```mermaid
flowchart LR
    subgraph Mac["macOS 菜单栏主机（Swift 6 · 0 外部依赖）"]
        SCK["ScreenCaptureKit\nCVPixelBuffer 零拷贝"]
        VT["VideoToolbox HEVC / H.264\n硬编码 · 0.8KB Retina 增量帧"]
        PNG["ImageIO Retina PNG\n独立 crispQueue 无损补清"]
        CUR["SystemCursor / CGEvent\nCGScrollPhase + 中英混输剪贴板保护"]
        SRV["NWListener + CryptoKit E2EE\nCurve25519 / AES-256-GCM + Bonjour"]
        SCK --> VT --> SRV
        SCK --> PNG --> SRV
        SRV <--> CUR
    end

    subgraph Net["自适应私有链路"]
        LAN["局域网 / Bonjour\n优先低延迟直连"]
        TS["私有 Tailscale\n离网自动回退 · Direct / DERP"]
    end

    subgraph iOS["Native iOS / iPadOS App（SwiftUI + UIKit · 0 外部依赖）"]
        AV["AVSampleBufferDisplayLayer\n+ Retina PNG CALayer + 120Hz 光标"]
        GEST["MacGestureEngine\n1/2/3/4 指手势 + Taptic Engine"]
        DECK["UIHingeInteraction 物理半折底座\n5 行 MacBook 键盘 + Force Touch 触控板"]
        AV --- GEST
        DECK --> GEST
    end

    SRV <--> LAN <--> AV
    SRV <--> TS <--> AV
```

---

## iPhone / iPad / iPhone Duo 原生体验

1. **打开即连与画中画监控**：通过 Apple `NWBrowser` 实时发现局域网内的 Mac，点击即连（同时支持 Siri / 快捷指令与 iPhone 相机扫描 `justremote://pair` 二维码直连）；切回微信或其它 App 时自动进入 **Picture-in-Picture 画中画悬浮窗**持续照看 Mac 任务进展。
2. **严格按物理形态自适应交互**：
   - **全屏态（直板 iPhone / iPad / iPhone Duo 外屏 / 180° 展开）**：100% 边到边无遮挡画布，仅保留**单条可自由贴边拖动、双层高度自定义的 Liquid Glass 边缘胶囊**（默认收起态提供 `[🎤] [⌨️] [‹]` 一键语音转文字、呼出 **iOS 原生系统键盘 + 42pt Mac 修饰键扩展栏**，展开态提供 `📋` 粘贴、`🔇/🔊` 声音、`⋯` 设置；收起与展开层支持全自由增删排序与自定义组合键）。
   - **物理半折悬停态（iPhone Duo 横折笔记本形态）**：基于 iOS 27.1+ 原生 `UIHingeInteraction` 自动感应横向物理折痕，展开即自动退出。上半屏 100% 纯净呈现 Mac 桌面（零悬浮按钮），下半屏呈现银铝机身 + **MacBook Pro 哑光黑 OLED Touch Bar**（独立 `esc` 键、系统输入法、一键语音、右侧 Control Strip 声音/收放键盘/设置，按 `fn` 翻出 `F1–F12`）+ **真实 5 行标准 MacBook ANSI 键盘**（完整 `` ` ~ `` 行、1.5pt 键帽按压行程与 F/J 盲打凸起）+ **居中 Force Touch 玻璃触控板**（与全屏完全统一手势，并支持一指按住另一指连续拖移）。
3. **默认无感隐私保护与按需音频转发**：连接即自动开启全屏 OLED 隐私黑幕（保护 Mac 物理屏不外泄，本机 `⌃⌥⌘Esc` / 5 次连按 `Esc` 或菜单栏随时解锁，并立即向 iPhone / iPad 发出提醒）；**系统音频默认关闭**（避免无谓的 5G 带宽与扬声器切换），悬浮条一键 `🔇` → `🔊` 即可随时开启 48kHz AAC-LC 音频转发并自动静默 Mac 扬声器（关闭或断开后全部自动复原），同时自动同步 Mac 系统自然滚动方向。
4. **Apple 级日常魔法能力**：
   - **Face ID 锁屏与密码直输**：通过 iOS 原生 Face ID / Keychain 认证后直接以底层 `CGEvent` 逐字键入（全程不经过 Mac 剪贴板、绝不记录日志，默认安全填入而不自动回车），可直接解锁 macOS 锁屏或响应 `sudo` 提示。
   - **双向图片剪贴板与远程文件投送**：Mac 截图（`⌘⌃⇧4`）自动加密同步到 iPhone / iPad 剪贴板，移动端图片亦可一键粘贴到 Mac；原生文件选择器可将文档/图片（`<= 50 MB`）直传至 Mac `~/Downloads` 并自动在访达中定位。
   - **零配置局域网唤醒（WoL）、记忆缩放与锁定输入**：连接后自动缓存 Mac 主网卡 MAC 地址，局域网内可一键发送 Magic Packet 唤醒休眠中的 Mac；自动按主机记住上次阅读缩放比例；边缘胶囊支持按需添加 **锁定输入（Lock Input）**，自由缩放平移画面同时屏蔽一切误触点击与键鼠注入。
5. **外接蓝牙键鼠直通**：连接蓝牙 / 妙控键盘与蓝牙鼠标时，自动支持完整 ANSI 键码（含 `Home/End/PageUp/Down/F1–F12`）、`GCMouse` 指针锁定与原生间接指针/滚轮操控。

---

## Mac 多指触控手势参考

| 手势 | 对应 Mac 动作 |
| :--- | :--- |
| 单指滑动 / 轻点 / 快速双击 | 速度自适应指针 / 左键点击 / macOS 原生双击 |
| 双击不松并拖动 / **三指拖移** | 拖拽窗口或框选文本（异常断线自动释放按键） |
| 双指轻点 / 双指滑动 / 双指捏合 | 右键菜单 / Apple 原生 `CGScrollPhase` 惯性滚动 / 画面缩放 |
| **三指上滑 / 三指下滑** | **调度中心（Mission Control）** / **应用窗口（App Exposé）** |
| **三指左滑 / 三指右滑** | **切换左右桌面空间（Spaces）** |
| **四指向内抓 / 四指向外张** | **应用启动台（Launchpad / Apps）** / **显示桌面（Show Desktop）** |

> 边缘胶囊内置功能与预设组合键（`Esc / ⌘C / ⌘V / ⌘Z / ⌘S / ⌘Space / 调度中心 / 显示桌面` 及任意自定义快捷键组合）均可在 `设置 → 边缘胶囊` 内按需增删排序；首页左上角支持中英双语（`跟随系统 / 中文 / English`）实时切换。

---

## 目录结构

```text
JustRemote/
├── docs/                   # 架构蓝图与 v1.5 通信协议（ARCHITECTURE.md / PROTOCOL.md）
├── macos/                  # Swift Package（JustRemoteCore 核心引擎 + JustRemoteApp 菜单栏应用）
├── ios/                    # 原生 Xcode 工程（JustRemoteiOS + JustRemoteiOSTests）
├── scripts/                # bundle-app.sh（签名组装 .app）与 release-dmg.sh（打包/公证 .dmg）
├── Makefile                # 构建、测试、启动与 Xcode 快捷入口
└── README.md
```

---

## 安装、构建与运行

> **普通用户**：macOS 端可直接前往 [GitHub Releases](https://github.com/zju-SWJ/JustRemote/releases/latest) 下载预编译安装包（`.dmg`，内置 Sparkle 2 自动更新），iPhone / iPad 端可通过 **TestFlight / App Store** 直接安装，无需安装 Xcode。以下源码编译步骤面向开发者与希望自定义签名的用户。

### 系统要求

- **macOS 主机**：macOS 14.0+（Sonoma 及以上，推荐 Apple Silicon）、源码编译需 Xcode 26/27（Swift 6+）
- **iPhone / iPad 客户端**：iOS 18.0+ / iPadOS 18.0+（自动渐进增强：**iOS 26+ Liquid Glass** 原生液态玻璃外观，**iOS 27.1+ iPhone Duo** 物理半折悬停笔记本形态）

### 1. 构建并运行 macOS 菜单栏应用

```bash
# 编译 Release 原生应用、生成统一图标、嵌入 Sparkle 2 并采用 Hardened Runtime 由内向外签名输出 dist/JustRemote.app
make bundle

# 一键制作可分发 macOS 安装镜像 dist/JustRemote-v<VERSION>-arm64.dmg（可选 NOTARY_PROFILE=... 自动公证并装订）
make dmg

# 启动菜单栏应用（也可直接拖入 /Applications）
make run

# 运行 macOS 核心引擎单元测试（JustRemoteCore 零第三方依赖，含 VideoToolbox 与 Retina PNG 基准）
make test
```

### 2. 在 Xcode 中运行到 iPhone / iPad 真机或 TestFlight（10 秒自定义）

iOS / iPadOS 工程 100% 仅使用 Apple 公共 API（已通过 App Store / TestFlight 验证），已预配置 `ITSAppUsesNonExemptEncryption = false`（上传 TestFlight 无需重复填写出口合规问卷）以及完整的本地网络、Bonjour、Face ID、语音识别与相机权限说明：

```bash
# 复制本地签名配置（已被 .gitignore 忽略，无需改动 project.pbxproj）
cp ios/Local.xcconfig.example ios/Local.xcconfig

# 在 Xcode 中打开原生 iOS / iPadOS 工程
make ios-open
```

1. 编辑 `ios/Local.xcconfig`，填入你的 `DEVELOPMENT_TEAM`（个人免费 Apple ID 可直装真机；付费开发者账号可直接 Archive 分发至 **TestFlight / App Store**）以及你的唯一包名前缀 `JR_BUNDLE_ID_PREFIX`（例如 `com.yourname.JustRemote`）。
2. 在 Xcode 中选定你的 iPhone / iPad / iPhone Duo，按 **`⌘R`** 即可安装运行！

命令行构建与模拟器单元测试：

```bash
# 命令行编译 iOS / iPadOS App（使用通用 iOS Simulator 目标，适配标准 Xcode）
make ios-build

# 运行 iOS 单元测试（默认使用标准 iPhone 16 模拟器；可用 IOS_DEST 指定其他模拟器）
make ios-test
# 示例：make ios-test IOS_DEST="platform=iOS Simulator,name=iPhone Duo"
```

### 3. 无界面模拟模式（自动化测试与联调）

```bash
# 无需录屏权限，完整运行真实 VideoToolbox HEVC/H.264 + Retina PNG + E2EE 管线
make run-mock PORT=8765 TOKEN=devtoken
```

二进制支持 CLI 参数：`--headless`、`--mock`、`--port <port>`、`--token <token>`、`--print-token`（默认在 `--headless` 输出中隐藏明文令牌）、`--snapshot-menubar <out.png> [--dark]`。

---

## 跨网远控：2 步配置 Tailscale（可选）

> **仅在同一局域网（家里 / 办公室 / 校园同一 Wi-Fi）使用时，完全不需要安装 Tailscale**，开箱即享局域网 Bonjour 直连。
> 即使现在先用局域网配对、以后出门前再装 Tailscale，下次局域网连接会自动同步 Mac 的 Tailscale IP，**无需重新扫码**。

若需在地铁、咖啡馆或 5G 蜂窝网络下随时远控家里的 Mac，只需两步：

1. **两端安装并登录**：在 Mac 与 iPhone 上分别安装官方 [Tailscale](https://tailscale.com/)，使用**同一个账号**（Apple ID / GitHub / Google 均可）登录并开启连接。
2. **两项省心设置**：
   - **防止密钥过期**：打开 [Tailscale 控制台](https://login.tailscale.com/admin/machines)，在常用 Mac 右侧菜单点击 **Disable Key Expiry**（避免 180 天后自动下线）。
   - **与代理软件和平共处**：若 Mac 或 iPhone 同时运行 **Clash / Surge / Shadowrocket / TAGv2** 等代理工具，请在 Tailscale 设置中关闭 **Use Tailscale DNS**，并在代理规则中为 `100.64.0.0/10` 添加 **`DIRECT` 直连规则**，避免回环或绕路延迟。

完成后无需任何额外配置——JustRemote 会在局域网优先直连，离网时自动无感切换至私有 Tailscale 链路，全程保持端到端加密。

---

## macOS 权限与隐私安全

首次真机使用时，若系统权限尚未就绪，菜单栏面板会自动显示直达设置入口并在授权后自动消除：

1. **屏幕录制（Screen Recording）**：通过 ScreenCaptureKit 捕获本机显示器或单窗口。
2. **辅助功能（Accessibility）**：通过 CGEvent 注入指针、原生相位滚动、多指手势与中文 Prompt。
3. **本地网络（Local Network）**：允许局域网与 Bonjour `_justremote._tcp` 低延迟直连。

> **本地重编译签名提示**：`scripts/bundle-app.sh` 会按顺序自动检测本机钥匙串中的 `Developer ID Application` → `Apple Development` 证书签名（也可通过 `CODESIGN_IDENTITY=... make bundle` 手动指定），重编译后系统权限稳定持久、无需反复授权；若本机无签名证书将自动回退为 ad-hoc 签名（`-`），此时重编译后如遇权限失效，在「系统设置 → 隐私与安全性」中取消勾选再重新勾选 JustRemote 即可。

所有画面、输入与剪贴板数据仅在你的局域网或私有 Tailscale 网络中点对点传输，无遥测、无云端中转；基于 Apple `CryptoKit` 的 **v1.3 零证书端到端加密**（`Curve25519` 前向保密 + `HMAC-SHA256` 双向认证 + 硬件 `AES-256-GCM` 帧加密 + 防重放 + 单 IP 限流）保证配对令牌永不以明文出现在网络上，iOS 端令牌持久化于系统 **Keychain**；支持随时在菜单栏暂停服务、断开单个设备或一键重置配对令牌。

---

## 开源许可

本项目以 **[GNU General Public License v3.0 (GPLv3)](LICENSE)** 开源发布（`Copyright (C) 2026 Wujie Sun`）：

- 你可以自由使用、学习、自编译与修改本仓库源码；若分发修改后的版本或衍生作品，须同样在 **GPLv3** 协议下公开相应完整源码并保留原版权声明。
- 版权持有人保留以其它许可协议发布或向 Apple App Store / TestFlight 分发官方构建版本的权利。
