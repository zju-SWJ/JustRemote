import AppKit
import JustRemoteCore
import ServiceManagement
import SwiftUI

struct MenuBarView: View {
    @ObservedObject var engine: RemoteEngine
    @ObservedObject var updater: UpdaterController
    var languageOverride: AppLanguage? = nil

    @AppStorage(AppLanguage.storageKey) private var languageRawValue: String = AppLanguage.system.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pairingMode: PairingURLMode = .auto
    @State private var copiedFeedback: Bool = false
    @State private var confirmingRegenerate: Bool = false
    @State private var tokenRegeneratedFeedback: Bool = false
    @State private var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled)
    @State private var loginItemError: String? = nil
    @State private var showPairingWhenConnected: Bool = false

    private var lang: AppLanguage {
        languageOverride ?? (AppLanguage(rawValue: languageRawValue) ?? .system)
    }

    private var hasTailscalePresence: Bool {
        engine.network.tailscaleStatus.installed
            || engine.network.tailscaleIP != nil
            || engine.network.tailscaleStatus.selfIPv4 != nil
    }

    private var activePairingURL: URL? {
        engine.pairingURL(mode: hasTailscalePresence ? pairingMode : .lanOnly)
    }

    private var isStreamingActive: Bool {
        engine.isRunning && !engine.connectedClients.isEmpty
    }

    private var isMissingPermissions: Bool {
        !engine.isMockMode && !engine.permissions.allGranted
    }

    private var localizedStatusSummary: String {
        if isMissingPermissions && engine.isRunning && engine.connectedClients.isEmpty {
            return lang.t("需要系统权限", "Permissions Required")
        }
        return lang.statusSummary(
            isRunning: engine.isRunning,
            isPaused: engine.isPaused,
            clientCount: engine.connectedClients.count
        )
    }

    private var localizedActiveTargetLabel: String {
        lang.activeTargetLabel(
            target: engine.activeTarget,
            displays: engine.displays,
            windows: engine.windows
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerSection
            Divider()

            if isMissingPermissions {
                permissionsSection
                    .transition(.opacity)
                Divider()
            }

            if engine.connectedClients.isEmpty {
                pairingSection
                Divider()

                statusSection
            } else {
                statusSection
                Divider()

                connectedPairingDisclosureSection
            }
            Divider()

            switchesSection
            Divider()

            footerSection
        }
        .frame(width: JustDesignTokens.popoverWidth)
        .fixedSize(horizontal: false, vertical: true)
        .animation(JustDesignTokens.snappy(reduceMotion: reduceMotion), value: engine.permissions.allGranted)
        .animation(JustDesignTokens.snappy(reduceMotion: reduceMotion), value: engine.connectedClients.count)
        .animation(JustDesignTokens.snappy(reduceMotion: reduceMotion), value: showPairingWhenConnected)
        .animation(JustDesignTokens.snappy(reduceMotion: reduceMotion), value: engine.isPrivacyModeEnabled)
        .animation(JustDesignTokens.snappy(reduceMotion: reduceMotion), value: engine.isAudioEnabled)
        .animation(JustDesignTokens.snappy(reduceMotion: reduceMotion), value: confirmingRegenerate)
        .animation(JustDesignTokens.snappy(reduceMotion: reduceMotion), value: engine.lastError)
        .onChange(of: engine.connectedClients.isEmpty) { _, isEmpty in
            if isEmpty {
                showPairingWhenConnected = false
            }
        }
        .onAppear {
            refreshStateOnOpen()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshStateOnOpen()
        }
        .task(id: engine.permissions.allGranted) {
            guard !engine.isMockMode && !engine.permissions.allGranted else { return }
            while !Task.isCancelled && !engine.permissions.allGranted {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { break }
                engine.refreshPermissions()
            }
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                JustControlCenterSymbolBadge(
                    systemImage: headerSymbolName,
                    isActive: engine.isRunning,
                    isStreaming: isStreamingActive,
                    tint: statusDotColor
                )

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(verbatim: lang.brandName)
                        .font(.headline)
                        .foregroundStyle(.primary)

                    JustStatusBadge(color: statusDotColor, text: localizedStatusSummary)
                }

                Spacer(minLength: 8)

                Button {
                    Task {
                        await engine.toggleRunning()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: engine.isRunning ? "pause.fill" : "play.fill")
                            .symbolRenderingMode(.hierarchical)
                            .contentTransition(.symbolEffect(.replace))
                        Text(verbatim: engine.isRunning ? lang.t("暂停", "Pause") : lang.t("启动", "Start"))
                    }
                    .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel(engine.isRunning ? lang.t("暂停远控服务", "Pause Host Service") : lang.t("启动远控服务", "Start Host Service"))
            }

            if let error = engine.lastError, !error.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)

                    Text(verbatim: error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, JustDesignTokens.horizontalPadding)
        .padding(.vertical, 12)
    }

    private var headerSymbolName: String {
        if !engine.isRunning {
            return "pause.circle"
        }
        if isStreamingActive {
            return "dot.radiowaves.left.and.right"
        }
        return "macbook.and.iphone"
    }

    private var statusDotColor: Color {
        if !engine.isRunning {
            return .secondary
        }
        if isMissingPermissions {
            return .orange
        }
        if !engine.connectedClients.isEmpty {
            return .green
        }
        return .accentColor
    }

    // MARK: - Permissions (Conditional)

    private var permissionsSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(verbatim: lang.t("系统权限", "Permissions"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                JustHoverIconButton(
                    systemImage: "arrow.clockwise",
                    accessibilityLabel: lang.t("重新检查权限", "Recheck Permissions"),
                    helpText: lang.t("重新检查系统权限", "Recheck System Permissions")
                ) {
                    engine.refreshPermissions()
                }
            }

            permissionRow(
                title: lang.t("屏幕录制", "Screen Recording"),
                granted: engine.permissions.screenRecording,
                action: {
                    engine.requestScreenRecordingPermission()
                    engine.openScreenRecordingSettings()
                }
            )

            permissionRow(
                title: lang.t("辅助功能", "Accessibility"),
                granted: engine.permissions.accessibility,
                action: {
                    engine.openAccessibilitySettings()
                }
            )
        }
        .padding(.horizontal, JustDesignTokens.horizontalPadding)
        .padding(.vertical, JustDesignTokens.sectionVerticalPadding)
    }

    private func permissionRow(
        title: String,
        granted: Bool,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.subheadline)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(granted ? Color.green : Color.orange)
                .contentTransition(.symbolEffect(.replace))
                .accessibilityHidden(true)

            Text(verbatim: title)
                .font(.subheadline)
                .foregroundStyle(.primary)

            Spacer()

            if granted {
                Text(verbatim: lang.t("已授权", "Allowed"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Button(lang.t("前往设置", "Settings"), action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(granted ? lang.t("已授权", "Allowed") : lang.t("未授权", "Not Allowed"))
    }

    // MARK: - QR Pairing

    private var connectedPairingDisclosureSection: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(JustDesignTokens.snappy(reduceMotion: reduceMotion)) {
                    showPairingWhenConnected.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "qrcode")
                        .font(.caption.weight(.medium))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.secondary)

                    Text(verbatim: lang.t("配对其他设备…", "Pair Another Device…"))
                        .font(.caption)
                        .foregroundStyle(.primary)

                    Spacer()

                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(showPairingWhenConnected ? 90 : 0))
                }
                .padding(.horizontal, JustDesignTokens.horizontalPadding)
                .padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(JustTactilePlainButtonStyle(reduceMotion: reduceMotion))
            .accessibilityLabel(lang.t("配对其他设备", "Pair Another Device"))

            if showPairingWhenConnected {
                pairingSection
                    .padding(.top, -4)
                    .transition(.opacity)
            }
        }
    }

    private var pairingSection: some View {
        VStack(spacing: 10) {
            if hasTailscalePresence {
                Picker(lang.t("连接模式", "Connection Mode"), selection: $pairingMode) {
                    Text(verbatim: lang.t("自动优选", "Auto")).tag(PairingURLMode.auto)
                    Text(verbatim: lang.t("仅局域网", "LAN Only")).tag(PairingURLMode.lanOnly)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .accessibilityLabel(lang.t("二维码连接模式", "QR Connection Mode"))
            }

            qrCodeView

            if confirmingRegenerate {
                HStack(spacing: 6) {
                    Text(verbatim: lang.t("重置后旧设备需重新配对", "Existing pairings will expire"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Button(lang.t("取消", "Cancel")) {
                        confirmingRegenerate = false
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button(lang.t("确认", "Reset")) {
                        _ = engine.regenerateToken()
                        confirmingRegenerate = false
                        showTokenRegeneratedFeedback()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                }
                .transition(.opacity)
            } else {
                HStack(spacing: 8) {
                    Button {
                        copyPairingLink()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: copiedFeedback ? "checkmark" : "doc.on.doc")
                                .symbolRenderingMode(.hierarchical)
                                .contentTransition(.symbolEffect(.replace))
                            Text(verbatim: copiedFeedback ? lang.t("已复制", "Copied") : lang.t("复制配对链接", "Copy Pairing Link"))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .disabled(activePairingURL == nil)

                    Button {
                        confirmingRegenerate = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: tokenRegeneratedFeedback ? "checkmark" : "arrow.triangle.2.circlepath")
                                .symbolRenderingMode(.hierarchical)
                                .contentTransition(.symbolEffect(.replace))
                            Text(verbatim: tokenRegeneratedFeedback ? lang.t("已更新", "Updated") : lang.t("重置", "Reset"))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .help(lang.t("重新生成配对令牌", "Regenerate Pairing Token"))
                    .accessibilityLabel(lang.t("重新生成配对令牌", "Regenerate Pairing Token"))
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, JustDesignTokens.horizontalPadding)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var qrCodeView: some View {
        if let url = activePairingURL,
           let qrCGImage = QRCodeGenerator.makeCGImage(from: url.absoluteString)
        {
            VStack(spacing: 6) {
                Image(decorative: qrCGImage, scale: 1.0)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 144, height: 144)
                    .padding(10)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: JustDesignTokens.cornerRadiusMedium, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: JustDesignTokens.cornerRadiusMedium, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
                    .accessibilityLabel(lang.t("配对二维码", "Pairing QR Code"))

                Text(verbatim: pairingHintText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } else {
            VStack(spacing: 6) {
                Image(systemName: "wifi.slash")
                    .font(.title2)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary)
                Text(
                    verbatim: pairingMode == .lanOnly
                        ? lang.t("未检测到可用局域网地址", "No LAN address available")
                        : lang.t("暂无可用网络地址", "No network address available")
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .frame(width: 164, height: 164)
            .background(Color.primary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: JustDesignTokens.cornerRadiusMedium, style: .continuous))
        }
    }

    private var pairingHintText: String {
        switch pairingMode {
        case .auto:
            let hasActiveTailscale = engine.network.tailscaleStatus.running
                && (engine.network.tailscaleIP != nil || engine.network.tailscaleStatus.selfIPv4 != nil)
            if engine.network.lanIP != nil && hasActiveTailscale {
                return lang.t("iPhone 扫码直连，离网自动切 Tailscale", "Scan with iPhone · Auto Tailscale")
            }
            if engine.network.lanIP != nil {
                if engine.network.tailscaleStatus.installed && !engine.network.tailscaleStatus.running {
                    return lang.t("局域网直连（Tailscale 已停止）", "LAN Direct · Tailscale Off")
                }
                return lang.t("iPhone 相机扫码即可配对", "Scan with iPhone Camera")
            }
            return lang.t("通过 Tailscale 私有网络直连", "Connect via Tailscale")
        case .lanOnly:
            return lang.t("仅使用当前局域网地址直连", "Connect via local LAN only")
        }
    }

    // MARK: - Network & Display Status

    private var statusSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            JustKeyValueRow(label: lang.t("局域网", "LAN")) {
                VStack(alignment: .trailing, spacing: 1.5) {
                    if let lanIP = engine.network.lanIP {
                        Text(verbatim: "\(lanIP):\(String(engine.port))")
                            .font(.caption.monospaced())
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                    } else {
                        Text(verbatim: lang.t("未检测到", "Unavailable"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let bonjourHost = engine.network.bonjourHostName {
                        Text(verbatim: bonjourHost)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                }
            }

            if hasTailscalePresence {
                JustKeyValueRow(label: "Tailscale") {
                    tailscaleValueView
                }
            }

            JustKeyValueRow(label: lang.t("当前画面", "Display")) {
                targetPickerMenu
            }

            if !engine.connectedClients.isEmpty {
                connectedClientsSection
            }
        }
        .padding(.horizontal, JustDesignTokens.horizontalPadding)
        .padding(.vertical, JustDesignTokens.sectionVerticalPadding)
    }

    private var connectedClientsSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(verbatim: lang.t("活跃连接", "Connected"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                if let encodeMs = engine.lastEncodeMs {
                    let codecLabel = engine.activeStreamEngine.localizedCaseInsensitiveContains("HEVC") ? "HEVC" : "H.264"
                    JustTagPill(
                        text: String(format: "%@ · %.1fms", codecLabel, encodeMs),
                        tint: .accentColor
                    )
                }
            }

            ForEach(engine.connectedClients) { client in
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)

                    Text(verbatim: lang.transportLabel(client.transport))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)

                    if client.isEncrypted {
                        Image(systemName: "lock.shield.fill")
                            .font(.caption2)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.green)
                            .help(lang.t("已启用端到端加密（AES-256-GCM）", "End-to-end encrypted (AES-256-GCM)"))
                            .accessibilityLabel(lang.t("端到端加密", "Encrypted"))
                    }

                    Text(verbatim: "·")
                        .font(.caption)
                        .foregroundStyle(.tertiary)

                    Text(verbatim: rttText(for: client))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())

                    Spacer(minLength: 4)

                    JustHoverIconButton(
                        systemImage: "xmark.circle",
                        accessibilityLabel: lang.t("断开连接", "Disconnect"),
                        helpText: lang.t("断开此设备连接", "Disconnect this device"),
                        tint: .secondary,
                        hoverTint: .red
                    ) {
                        _ = engine.disconnectClient(id: client.id)
                    }
                }
            }

            if engine.isAudioEnabled || engine.isPrivacyModeEnabled {
                HStack(spacing: 6) {
                    if engine.isAudioEnabled {
                        JustTagPill(text: lang.t("音频", "Audio"), tint: .accentColor)
                    }
                    if engine.isPrivacyModeEnabled {
                        JustTagPill(text: lang.t("隐私保护中", "Privacy On"), tint: .orange)
                    }

                    Spacer(minLength: 4)

                    if engine.isPrivacyModeEnabled {
                        Button(lang.t("解除保护", "Unlock")) {
                            Task {
                                await engine.setPrivacyModeEnabled(false)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
                .padding(.top, 2)
                .transition(.opacity)
            }
        }
        .padding(.top, 3)
    }

    @ViewBuilder
    private var tailscaleValueView: some View {
        let isStopped = engine.network.tailscaleStatus.installed && !engine.network.tailscaleStatus.running
        let tsAddress = isStopped ? nil : (engine.network.tailscaleIP ?? engine.network.tailscaleStatus.selfIPv4)
        if let tsAddress {
            HStack(spacing: 5) {
                Text(verbatim: "\(tsAddress):\(String(engine.port))")
                    .font(.caption.monospaced())
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)

                if let relayHint = engine.network.tailscaleStatus.summaryLabel {
                    JustTagPill(
                        text: relayHint,
                        tint: relayHint == "Direct" ? .green : .secondary
                    )
                }
            }
        } else {
            Text(verbatim: isStopped ? lang.t("已停止", "Stopped") : lang.t("未连接", "Offline"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var targetPickerMenu: some View {
        if engine.displays.count + engine.windows.count > 1 {
            Menu {
                if !engine.displays.isEmpty {
                    Section(lang.t("显示器", "Displays")) {
                        ForEach(engine.displays, id: \.id) { display in
                            Button {
                                Task {
                                    await engine.selectTarget(ActiveTarget(type: .display, id: display.id))
                                }
                            } label: {
                                HStack {
                                    Text(verbatim: lang.displayName(display))
                                    if engine.activeTarget.type == .display && engine.activeTarget.id == display.id {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                }
                if !engine.windows.isEmpty {
                    Section(lang.t("窗口", "Windows")) {
                        ForEach(engine.windows.prefix(12), id: \.id) { window in
                            Button {
                                Task {
                                    await engine.selectTarget(ActiveTarget(type: .window, id: window.id))
                                }
                            } label: {
                                HStack {
                                    Text(verbatim: displayTitle(for: window))
                                    if engine.activeTarget.type == .window && engine.activeTarget.id == window.id {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                }
                Divider()
                Button(lang.t("刷新列表", "Refresh")) {
                    Task {
                        await engine.refreshTargets()
                    }
                }
            } label: {
                Text(verbatim: localizedActiveTargetLabel)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 176, alignment: .trailing)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .fixedSize(horizontal: true, vertical: true)
        } else {
            Text(verbatim: localizedActiveTargetLabel)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func displayTitle(for window: WindowInfo) -> String {
        if window.title.hasPrefix(window.appName) {
            return window.title
        }
        return "\(window.appName) · \(window.title)"
    }

    private func rttText(for client: ConnectedClientInfo) -> String {
        if let rtt = client.rttMs {
            return "\(Int(rtt.rounded())) ms"
        }
        return "—"
    }

    // MARK: - Switches & Language

    private var switchesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            JustSwitchRow(
                title: lang.t("连接时防休眠", "Keep Mac Awake"),
                badgeText: engine.isSleepPreventionActive ? lang.t("已生效", "Active") : nil,
                badgeTint: .green,
                isOn: Binding(
                    get: { engine.isKeepAwakeEnabled },
                    set: { engine.setKeepAwakeEnabled($0) }
                )
            )

            JustSwitchRow(
                title: lang.t("开机启动", "Launch at Login"),
                isOn: $launchAtLogin
            )
            .onChange(of: launchAtLogin) { _, newValue in
                updateLaunchAtLogin(enabled: newValue)
            }

            HStack(alignment: .center, spacing: 8) {
                Text(verbatim: lang.t("语言", "Language"))
                    .font(.caption)
                    .foregroundStyle(.primary)

                Spacer()

                Menu {
                    ForEach(AppLanguage.allCases) { option in
                        Button {
                            languageRawValue = option.rawValue
                        } label: {
                            HStack {
                                Text(verbatim: option.menuLabel(in: lang))
                                if lang == option {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    Text(verbatim: lang.menuLabel(in: lang))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.visible)
                .fixedSize(horizontal: true, vertical: true)
            }

            if let loginItemError {
                Text(verbatim: loginItemError)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, JustDesignTokens.horizontalPadding)
        .padding(.vertical, JustDesignTokens.sectionVerticalPadding)
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack(spacing: 4) {
            JustMenuFooterButton(title: lang.t("退出轻远控", "Quit JustRemote")) {
                Task { @MainActor in
                    await engine.stop()
                    NSApplication.shared.terminate(nil)
                }
            }

            Spacer(minLength: 4)

            JustMenuFooterButton(
                title: lang.t("检查更新", "Check for Updates"),
                font: .caption,
                isDisabled: !updater.canCheckForUpdates
            ) {
                updater.checkForUpdates()
            }
            .help(
                updater.isSparkleConfigured
                    ? lang.t("通过 Sparkle 检查新版本", "Check for updates via Sparkle")
                    : lang.t("在 GitHub Releases 查看最新版本", "Open GitHub Releases")
            )
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
    }

    // MARK: - Actions

    private func refreshStateOnOpen() {
        engine.refreshPermissions()
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
        Task {
            await engine.refreshNetwork()
            await engine.refreshTargets()
        }
    }

    private func copyPairingLink() {
        guard let url = activePairingURL else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(url.absoluteString, forType: .string)

        withAnimation(JustDesignTokens.quick(reduceMotion: reduceMotion)) {
            copiedFeedback = true
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            withAnimation(JustDesignTokens.quick(reduceMotion: reduceMotion)) {
                copiedFeedback = false
            }
        }
    }

    private func showTokenRegeneratedFeedback() {
        withAnimation(JustDesignTokens.quick(reduceMotion: reduceMotion)) {
            tokenRegeneratedFeedback = true
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation(JustDesignTokens.quick(reduceMotion: reduceMotion)) {
                tokenRegeneratedFeedback = false
            }
        }
    }

    private func updateLaunchAtLogin(enabled: Bool) {
        loginItemError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            loginItemError = lang.t(
                "请先将“轻远控”移入“应用程序”文件夹后启用",
                "Move JustRemote to Applications first"
            )
        }
    }
}
