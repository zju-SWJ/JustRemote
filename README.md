# JustRemote（轻远控）

简体中文 · [English](README.en.md)

恰如所需，不添纷扰。

JustRemote（轻远控）让你用 iPhone 或 iPad 操作 Mac。Mac 端常驻菜单栏，可以共享整个显示器或单个窗口。移动端支持多指手势、键盘输入和双向文件传输。iPhone Duo 半折时，上半屏显示 Mac，下半屏用作键盘和触控板。

[安装与配对](#安装与配对) · [基本操作](#基本操作) · [常见问题](#常见问题) · [从源码构建](#从源码构建)

## 安装与配对

系统要求为 macOS 14 及以上，移动端为 iOS 18 或 iPadOS 18 及以上。

两端默认跟随系统语言。可在 Mac 菜单栏面板或移动端设置的「语言」中选择中文或 English。

| 设备 | 安装方式 |
| --- | --- |
| Mac | 安装包发布后，从 [GitHub Releases](https://github.com/zju-SWJ/JustRemote/releases) 下载 `.dmg`，打开后把轻远控拖进「应用程序」 |
| iPhone 或 iPad | 首轮测试计划通过 [TestFlight](https://testflight.apple.com/) 分发。收到轻远控的测试邀请后，用邀请链接安装测试版 |

如果发布页还没有安装包，或你还没有测试邀请，可以等测试开放，也可以[自行编译](#从源码构建)。

### 第一次连接

1. 让两台设备连接同一个 Wi-Fi。打开 Mac 上的轻远控，点屏幕顶部菜单栏里的轻远控图标。
2. 按提示允许「屏幕录制」和「辅助功能」。前者让移动端看到画面，后者让你操作鼠标和键盘。
3. 在 Mac 菜单栏面板找到配对二维码。已经配对过其他设备时，点「配对其他设备…」。
4. 在 iPhone 或 iPad 上打开轻远控，点「扫码配对」，允许访问相机和本地网络，扫描 Mac 上的二维码。下次打开轻远控，点已保存的 Mac 即可连接。

连接后，轻远控默认开启隐私保护，Mac 本机屏幕会变黑。要恢复本机画面和操作，可在 Mac 上按 `⌃⌥⌘Esc`。

**配对二维码和链接包含访问凭据。** 请只在自己的设备上使用。万一误发，在 Mac 菜单栏面板点「重置」，再为自己的设备重新配对。

## 基本操作

把移动设备的屏幕当作触控板。先单指滑动，把光标移到目标上，再轻点选中。

| 手势 | 操作 |
| --- | --- |
| 单指滑动 / 轻点 | 移动光标 / 左键点击 |
| 双指轻点 / 滑动 / 捏合 | 打开右键菜单 / 滚动 / 缩放画面 |
| 三指轻点 | 打开或收起键盘 |
| 三指拖移 | 移动窗口或选中文字 |
| 三指上滑 / 下滑 / 左右滑 | 调度中心 / 应用窗口 / 切换桌面 |

**全屏模式**下，拖动边缘胶囊后松手，它会吸附到左右两侧的上、中、下位置或顶部中央。轻触远程画面即可收起展开的胶囊。在「设置 → 边缘胶囊」中可以调整按钮和快捷键。

**iPhone Duo 半折模式**需要 iOS 27.1 或更新系统。横向半折后，上半屏显示 Mac，下半屏提供 Touch Bar、五行键盘和多指触控板。按 `fn` 切换到 `F1–F12`，收起键盘可扩大触控区域。

## 在 Mac 和移动设备之间传文件

连接后，每次可以传一个非空文件，最大 50 MiB（52,428,800 字节）。传文件夹前请先压缩。

| 方向 | 操作 | 文件去向 |
| --- | --- | --- |
| iPhone 或 iPad → Mac | 在边缘胶囊点「发送文件」并选择文件。如果看不到按钮，可在「设置 → 边缘胶囊」添加。Duo 半折时可以点 Touch Bar 上的「文件」 | Mac 的「下载」文件夹（`~/Downloads`）。重名时自动改名 |
| Mac → iPhone 或 iPad | 在 Mac 的访达中选中一个本地文件，按 `⌘C`。在移动端的提示条上点「获取」 | 在系统分享面板中选择「存储到『文件』」或其他应用。关闭面板后，临时副本会被清理 |

**复制前请留意已连接的设备。** Mac 会向已连接的客户端发送文件名和大小。客户端请求获取后，Mac 才发送文件内容。如果提示消失或文件已移动，请在访达中重新复制。

---

## 常见问题

**找不到 Mac？** 检查 Mac 菜单栏里的轻远控是否在运行，确认两端允许访问本地网络。部分访客 Wi-Fi 会隔离设备，可以换到允许设备互访的网络，再试一次扫码配对。

**能看到画面，却点不动？** 先检查移动端是否显示「已锁定输入」，轻点提示即可恢复。再检查 Mac「系统设置 → 隐私与安全性 → 辅助功能」里是否允许轻远控控制电脑。

**怎么恢复 Mac 本机操作？** 除了快捷键，也可以在 Mac 键盘上两秒内连按五次 `Esc`，或在菜单栏面板点「解除保护」。

**传输超时怎么办？** 发往 Mac 时，如果提示保存确认超时，先检查「下载」文件夹，以免重复发送。从 Mac 获取文件时，请在网络恢复后重新复制文件，再点「获取」。

**出门后怎么连？** 两端都安装 [Tailscale](https://tailscale.com/) 并加入同一私有网络。在同一个局域网内再连接一次，让轻远控同步 Mac 的 Tailscale 地址。只在局域网使用时可以跳过这一步。

**如何反馈测试问题？** 可通过 TestFlight 反馈，附上两端版本、设备型号、使用的网络和复现步骤。发送前请裁掉私人画面、二维码和配对链接。

## 从源码构建

构建移动端请使用包含 iOS 27.1 或更新版本 SDK 的 Xcode，以便编译折叠屏接口。Mac 菜单栏应用通过 Swift Package Manager 获取 Sparkle 2。

在仓库根目录运行以下命令。只需构建其中一端时，执行对应的部分即可。

```bash
# macOS
make macos
make test
make run     # 组装并启动 dist/JustRemote.app

# iOS / iPadOS 模拟器
make ios-build
xcrun simctl list devices available
make ios-test IOS_DEST="platform=iOS Simulator,name=iPhone Air"
```

模拟器名称请按本机列表替换。真机安装时，运行 `cp -n ios/Local.xcconfig.example ios/Local.xcconfig`，填写自己的 `DEVELOPMENT_TEAM` 和 `JR_BUNDLE_ID_PREFIX`，再运行 `make ios-open`，选中设备并按 `⌘R`。

需要合成画面进行联调时，运行 `make run-mock PORT=8765 TOKEN=devtoken`。模拟主机不广播 Bonjour，也不监听 Mac 剪贴板。请手动输入主机地址、端口和测试令牌，仅在隔离的测试环境使用示例令牌。

| 想了解的部分 | 入口 |
| --- | --- |
| Mac 端采集、编码、输入和连接 | [JustRemoteCore](macos/Sources/JustRemoteCore) · [菜单栏应用](macos/Sources/JustRemoteApp) |
| 移动端会话、解码和交互 | [Core](ios/JustRemoteiOS/Core) · [UI](ios/JustRemoteiOS/UI) |
| 两端如何配合 | [架构说明](docs/ARCHITECTURE.md) · [通信协议](docs/PROTOCOL.md) |
| macOS 打包 | `make bundle` 生成应用，`make dmg` 生成安装镜像。详见[打包脚本](scripts/release-dmg.sh) |

本地签名配置、`AppStore/` 和 `dist/` 已加入忽略规则。提交前用 `git status --short` 和 `git diff --cached` 检查文件及内容。请勿提交个人签名配置、密钥、真实配对信息或私人截图。

## 开源许可

JustRemote 源码采用 [GNU GPL v3.0](LICENSE)。欢迎自行构建和修改，分发时请遵守许可证中的源码和版权声明要求。版权持有人保留以其他许可协议发布或通过 TestFlight 和 App Store 分发官方构建的权利。

Mac 菜单栏应用使用的 Sparkle 及其组件另附[第三方许可声明](docs/licenses/Sparkle.txt)。分发 Mac 安装包时请随包附上声明。

Copyright © 2026 Wujie Sun.
