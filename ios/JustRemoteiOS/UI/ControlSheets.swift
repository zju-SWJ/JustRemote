import SwiftUI

/// Unified Apple-native Settings sheet used both during a live session (with `client` + `zoomController`)
/// and from the home screen (without a live session).
struct ControlCenterSheet: View {
    var client: RemoteClient? = nil
    @ObservedObject var hostStore: HostStore
    var zoomController: RemoteCanvasZoomController? = nil

    var body: some View {
        if let client, let zoomController {
            ConnectedSettingsBridge(
                client: client,
                hostStore: hostStore,
                zoomController: zoomController
            )
        } else {
            SettingsSheetContent(
                hostStore: hostStore,
                client: nil,
                zoomController: nil
            )
        }
    }
}

/// Thin observer bridge so live-session changes (`client` / `zoomController`) invalidate
/// the unified `SettingsSheetContent` without duplicating layout between connected & home modes.
private struct ConnectedSettingsBridge: View {
    @ObservedObject var client: RemoteClient
    @ObservedObject var hostStore: HostStore
    @ObservedObject var zoomController: RemoteCanvasZoomController

    var body: some View {
        SettingsSheetContent(
            hostStore: hostStore,
            client: client,
            zoomController: zoomController
        )
    }
}

private struct SettingsSheetContent: View {
    @ObservedObject var hostStore: HostStore
    let client: RemoteClient?
    let zoomController: RemoteCanvasZoomController?
    @Environment(\.dismiss) private var dismiss

    @State private var showingBiometricPasswordSheet = false

    private var lang: AppLanguage { hostStore.preferences.language }

    /// Physical displays only (omitting the always-on Adaptive Virtual Display).
    private var selectableDisplays: [DisplayInfo] {
        guard let client else { return [] }
        return client.displays.filter {
            !$0.name.localizedCaseInsensitiveContains("JustRemote") && !$0.name.contains("轻远控")
        }
    }

    private var biometricKind: BiometricKind {
        KeychainStore.currentBiometricKind()
    }

    private var viewModeBinding: Binding<ViewDisplayMode> {
        guard let client, let zoomController else {
            return $hostStore.preferences.viewDisplayMode
        }
        return Binding(
            get: { client.viewDisplayMode },
            set: { nextMode in
                guard nextMode != client.viewDisplayMode || hostStore.preferences.viewDisplayMode != nextMode else { return }
                HapticFeedback.selection()
                hostStore.preferences.viewDisplayMode = nextMode
                if nextMode != client.viewDisplayMode {
                    let size = zoomController.recommendedVirtualDisplayLogicalSize(
                        scaleFactor: hostStore.preferences.displayScaleFactor
                    )
                    client.setViewDisplayMode(nextMode, width: size.width, height: size.height)
                }
                dismiss()
            }
        )
    }

    private var navigationTitle: String {
        if let client {
            return client.hello?.hostName ?? client.activeHost?.hostName ?? L10n.tr("设置", "Settings", language: lang)
        }
        return L10n.tr("设置", "Settings", language: lang)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker(selection: viewModeBinding) {
                        ForEach(ViewDisplayMode.allCases) { mode in
                            Text(mode.displayName(in: lang)).tag(mode)
                        }
                    } label: {
                        Label(L10n.tr("视图模式", "View Mode", language: lang), systemImage: "macwindow")
                            .foregroundStyle(.primary)
                    }
                    .pickerStyle(.menu)
                    .disabled(client?.isObserveOnly ?? false)

                    Picker(selection: $hostStore.preferences.touchInputMode) {
                        ForEach(TouchInputMode.allCases) { option in
                            Text(option.displayName(in: lang)).tag(option)
                        }
                    } label: {
                        Label(L10n.tr("触控方式", "Touch Input", language: lang), systemImage: "hand.tap")
                            .foregroundStyle(.primary)
                    }
                    .pickerStyle(.menu)

                    NavigationLink {
                        DisplayScaleSettingsView(scaleFactor: $hostStore.preferences.displayScaleFactor, language: lang)
                    } label: {
                        LabeledContent {
                            Text(verbatim: "\(Int((hostStore.preferences.displayScaleFactor * 100).rounded()))%")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        } label: {
                            Label(L10n.tr("显示缩放", "Display Scale", language: lang), systemImage: "textformat.size")
                                .foregroundStyle(.primary)
                        }
                    }

                    NavigationLink {
                        TouchAndGesturesSettingsView(sensitivity: $hostStore.preferences.trackpadSensitivity, language: lang)
                    } label: {
                        LabeledContent {
                            Text(verbatim: String(format: "%.2f×", hostStore.preferences.trackpadSensitivity))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        } label: {
                            Label(L10n.tr("触控与手势", "Touch & Gestures", language: lang), systemImage: "hand.draw")
                                .foregroundStyle(.primary)
                        }
                    }
                }

                Section {
                    Toggle(isOn: $hostStore.preferences.autoShowKeyboardOnTextFocus) {
                        Label(L10n.tr("点输入框自动弹键盘", "Auto-Show Keyboard", language: lang), systemImage: "keyboard")
                            .foregroundStyle(.primary)
                    }

                    if let client, client.hello?.capabilities?.features.contains("autoLockOnDisconnect") == true {
                        Toggle(
                            isOn: Binding(
                                get: { client.autoLockOnDisconnect },
                                set: { enabled in
                                    HapticFeedback.selection()
                                    client.setAutoLockOnDisconnect(enabled)
                                }
                            )
                        ) {
                            Label(L10n.tr("断线自动锁屏", "Auto-Lock on Disconnect", language: lang), systemImage: "lock.rotation")
                                .foregroundStyle(.primary)
                        }
                        .disabled(client.isObserveOnly)
                    }
                }

                Section(L10n.tr("更多", "More", language: lang)) {
                    NavigationLink {
                        CustomizeCapsuleView(hostStore: hostStore)
                    } label: {
                        Label(L10n.tr("边缘胶囊", "Edge Capsule", language: lang), systemImage: "slider.horizontal.3")
                            .foregroundStyle(.primary)
                    }

                    NavigationLink {
                        CustomizeCapsuleView(hostStore: hostStore, target: .touchBar)
                    } label: {
                        Label("Touch Bar", systemImage: "rectangle.topthird.inset.filled")
                            .foregroundStyle(.primary)
                    }

                    if let client {
                        if selectableDisplays.count > 1 {
                            NavigationLink {
                                DisplaySwitcherView(
                                    client: client,
                                    displays: selectableDisplays,
                                    language: lang,
                                    onSelectFinished: { dismiss() }
                                )
                            } label: {
                                LabeledContent {
                                    if let activeDisplay = selectableDisplays.first(where: {
                                        client.activeTarget == ActiveTarget(type: .display, id: $0.id)
                                    }) {
                                        Text(verbatim: HostNotice.displayName(activeDisplay.name, isChinese: lang.isChinese))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                } label: {
                                    Label(L10n.tr("显示器", "Displays", language: lang), systemImage: "display.2")
                                        .foregroundStyle(.primary)
                                }
                            }
                        }

                        if client.activeHost != nil {
                            Button {
                                HapticFeedback.light()
                                showingBiometricPasswordSheet = true
                            } label: {
                                LabeledContent {
                                    HStack(spacing: 6) {
                                        Text(
                                            client.hasBiometricPasswordForActiveHost
                                                ? L10n.tr("已设置", "Set", language: lang)
                                                : L10n.tr("未设置", "Not Set", language: lang)
                                        )
                                        .foregroundStyle(.secondary)
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                } label: {
                                    Label(biometricKind.unlockTitle(in: lang), systemImage: biometricKind.systemImage)
                                        .foregroundStyle(.primary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    } else {
                        Picker(selection: $hostStore.preferences.language) {
                            ForEach(AppLanguage.allCases) { option in
                                Text(option.displayName(in: lang)).tag(option)
                            }
                        } label: {
                            Label(L10n.tr("语言", "Language", language: lang), systemImage: "globe")
                                .foregroundStyle(.primary)
                        }
                        .pickerStyle(.menu)

                        NavigationLink {
                            DiagnosticHistoryView(store: DiagnosticRecordStore.defaultStore(), language: lang)
                        } label: {
                            Label(L10n.tr("诊断记录", "Diagnostic Logs", language: lang), systemImage: "doc.text.magnifyingglass")
                                .foregroundStyle(.primary)
                        }
                    }
                }

                if let client {
                    Section {
                        NavigationLink {
                            ConnectionStatusView(client: client, language: lang)
                        } label: {
                            LabeledContent {
                                Text(verbatim: connectionSummaryText(for: client))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            } label: {
                                Label(L10n.tr("连接状态", "Connection", language: lang), systemImage: "waveform.path.ecg")
                                    .foregroundStyle(.primary)
                            }
                        }
                    }

                    Section {
                        Button(role: .destructive) {
                            HapticFeedback.medium()
                            dismiss()
                            client.disconnect()
                        } label: {
                            HStack {
                                Spacer()
                                Text(L10n.tr("断开连接", "Disconnect", language: lang))
                                    .fontWeight(.semibold)
                                Spacer()
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .sheetCloseToolbar(language: lang) { dismiss() }
            .biometricPasswordSheet(
                isPresented: $showingBiometricPasswordSheet,
                hostID: client?.activeHost?.id,
                hostStore: hostStore,
                language: lang
            )
        }
    }

    private func connectionSummaryText(for client: RemoteClient) -> String {
        let path = ConnectionStatusView.formattedTransport(
            stats: client.stats,
            fallbackTransport: client.activeTransport,
            wireProtocol: nil,
            language: lang,
            compact: true
        )
        let resolvedPath = path == "—" ? L10n.tr("已连接", "Connected", language: lang) : path
        if let rtt = client.rttMs {
            return "\(resolvedPath) · \(rtt) ms"
        }
        return resolvedPath
    }
}

extension View {
    func biometricPasswordSheet(
        isPresented: Binding<Bool>,
        hostID: UUID?,
        hostStore: HostStore,
        language: AppLanguage
    ) -> some View {
        sheet(isPresented: isPresented) {
            if let hostID {
                BiometricPasswordSetupSheet(
                    language: language,
                    biometricKind: KeychainStore.currentBiometricKind(),
                    hasExistingPassword: hostStore.hasBiometricPassword(for: hostID),
                    onSave: { password in
                        try hostStore.saveBiometricPassword(password, for: hostID)
                    },
                    onRemove: {
                        hostStore.deleteBiometricPassword(for: hostID)
                    }
                )
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
            }
        }
    }
}

// MARK: - Apple-Native Connection Status Detail View (`连接状态`)

struct ConnectionStatusView: View {
    private struct ExportedDiagnosticsItem: Identifiable {
        let id = UUID()
        let report: String
        let fileURL: URL?
    }

    @ObservedObject var client: RemoteClient
    let language: AppLanguage
    var showCloseButton: Bool = false

    @Environment(\.dismiss) private var dismiss
    @State private var isExportingDiagnostics = false
    @State private var exportedDiagnostics: ExportedDiagnosticsItem?

    nonisolated static func formattedTransport(
        stats: StatsMessage?,
        fallbackTransport: TransportRoute?,
        wireProtocol: String?,
        language: AppLanguage,
        compact: Bool = false
    ) -> String {
        let base: String = {
            if let st = stats {
                if st.transport == "tailscale" {
                    return st.tailscaleRelay == "derp"
                        ? L10n.tr("Tailscale 中继", "Tailscale Relay", language: language)
                        : (compact ? "Tailscale" : L10n.tr("Tailscale 直连", "Tailscale Direct", language: language))
                }
                return compact
                    ? L10n.tr("局域网", "LAN", language: language)
                    : L10n.tr("局域网直连", "LAN Direct", language: language)
            }
            return fallbackTransport?.displayName ?? "—"
        }()
        guard !compact, base != "—" else { return base }
        if (stats?.wireProtocol ?? wireProtocol) == "quic" {
            return "\(base) · QUIC"
        }
        return base
    }

    private var effectiveWireProtocol: String? {
        client.stats?.wireProtocol ?? client.activeWireProtocol ?? client.hello?.wireProtocol
    }

    private var transportText: String {
        Self.formattedTransport(
            stats: client.stats,
            fallbackTransport: client.activeTransport,
            wireProtocol: effectiveWireProtocol,
            language: language
        )
    }

    private var encryptionText: String {
        guard client.isEncrypted else { return "—" }
        return effectiveWireProtocol == "quic" ? "TLS 1.3" : "AES-256-GCM"
    }

    nonisolated static func formattedCodecName(_ codec: String?) -> String {
        guard let codec else { return "—" }
        switch codec {
        case "videotoolbox-hevc-444": return "HEVC 4:4:4"
        case "videotoolbox-hevc-422": return "HEVC 4:2:2"
        case "videotoolbox-hevc": return "HEVC"
        case "videotoolbox-h264": return "H.264"
        case "dirty-rect-jpeg": return "JPEG"
        default: return codec
        }
    }

    private var codecText: String {
        Self.formattedCodecName(client.stats?.codec)
    }

    nonisolated static func formattedResolution(_ dimensions: CGSize) -> String {
        let w = Int(dimensions.width)
        let h = Int(dimensions.height)
        guard w > 0, h > 0 else { return "—" }
        return "\(w) × \(h)"
    }

    private var resolutionText: String {
        Self.formattedResolution(client.videoDimensions)
    }

    private var fpsText: String {
        guard let fps = client.stats?.fps ?? client.clientFps else { return "—" }
        return String(format: "%.1f fps", fps)
    }

    private var rttText: String {
        guard let rtt = client.rttMs else { return "—" }
        return "\(rtt) ms"
    }

    private var bitrateText: String {
        guard let kbps = client.stats?.bitrateKbps else { return "—" }
        if kbps >= 1000 {
            return String(format: "%.1f Mbps", Double(kbps) / 1000.0)
        }
        return "\(kbps) kbps"
    }

    private func msText(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.1f ms", value)
    }

    var body: some View {
        List {
            Section {
                LabeledContent(L10n.tr("连接方式", "Transport", language: language), value: transportText)
                LabeledContent(
                    L10n.tr("加密", "Encryption", language: language),
                    value: encryptionText
                )
                LabeledContent(L10n.tr("编码", "Codec", language: language), value: codecText)
            }

            Section {
                LabeledContent(L10n.tr("分辨率", "Resolution", language: language), value: resolutionText)
                LabeledContent(L10n.tr("帧率", "Frame Rate", language: language), value: fpsText)
                LabeledContent(L10n.tr("延迟", "Latency", language: language), value: rttText)
                LabeledContent(L10n.tr("码率", "Bitrate", language: language), value: bitrateText)
                LabeledContent(L10n.tr("Mac 编码", "Mac Encode", language: language), value: msText(client.stats?.encodeMs))
                LabeledContent(L10n.tr("iOS 解码", "iOS Decode", language: language), value: msText(client.clientDecodeMs))
                LabeledContent(L10n.tr("补清耗时", "Crisp Patch", language: language), value: msText(client.stats?.crispMs))
            }
            .monospacedDigit()

            if let store = client.diagnosticStore {
                Section {
                    NavigationLink {
                        DiagnosticHistoryView(store: store, language: language)
                    } label: {
                        Label(L10n.tr("诊断记录", "Diagnostic Logs", language: language), systemImage: "doc.text.magnifyingglass")
                            .foregroundStyle(.primary)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(L10n.tr("连接状态", "Connection", language: language))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: showCloseButton ? .topBarLeading : .topBarTrailing) {
                Button {
                    exportDiagnostics()
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .disabled(isExportingDiagnostics)
                .accessibilityLabel(L10n.tr("导出诊断日志", "Export Diagnostics", language: language))
            }
        }
        .sheetCloseToolbar(isPresented: showCloseButton, language: language) { dismiss() }
        .sheet(item: $exportedDiagnostics) { item in
            let shareItems: [Any] = item.fileURL.map { [PlainTextFileActivityItemSource(fileURL: $0, text: item.report)] }
                ?? [item.report]
            ActivityShareSheet(items: shareItems)
                .ignoresSafeArea()
        }
    }

    private func exportDiagnostics() {
        guard !isExportingDiagnostics else { return }
        isExportingDiagnostics = true
        HapticFeedback.light()
        Task { @MainActor in
            defer { isExportingDiagnostics = false }
            let result = await client.exportDiagnosticReportFile()
            exportedDiagnostics = ExportedDiagnosticsItem(report: result.report, fileURL: result.fileURL)
        }
    }
}

// MARK: - Persisted Diagnostic Records List (`诊断记录`)

struct DiagnosticHistoryView: View {
    private struct ShareItem: Identifiable {
        let id: String
        let fileURL: URL
        let text: String
    }

    let store: DiagnosticRecordStore
    let language: AppLanguage

    @State private var records: [DiagnosticRecord] = []
    @State private var shareItem: ShareItem?

    private static let dateFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateStyle = .medium
        fmt.timeStyle = .medium
        return fmt
    }()

    var body: some View {
        Group {
            if records.isEmpty {
                ContentUnavailableView(
                    L10n.tr("暂无诊断记录", "No Diagnostic Logs", language: language),
                    systemImage: "doc.text.magnifyingglass",
                    description: Text(L10n.tr("连接会话或导出诊断日志后会自动保留最近记录。", "Recent session diagnostic logs are saved here automatically.", language: language))
                )
            } else {
                List {
                    ForEach(records) { record in
                        Button {
                            HapticFeedback.light()
                            guard let text = store.readContent(for: record) else {
                                records = store.listRecords()
                                return
                            }
                            shareItem = ShareItem(id: record.id, fileURL: record.fileURL, text: text)
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(record.createdAt.map { Self.dateFormatter.string(from: $0) } ?? record.id)
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                    if !record.subtitle.isEmpty {
                                        Text(verbatim: record.subtitle)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                Image(systemName: "square.and.arrow.up")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete { offsets in
                        for idx in offsets {
                            store.delete(id: records[idx].id)
                        }
                        records = store.listRecords()
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle(L10n.tr("诊断记录", "Diagnostic Logs", language: language))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !records.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.tr("清空", "Clear", language: language), role: .destructive) {
                        HapticFeedback.light()
                        store.deleteAll()
                        records = []
                    }
                }
            }
        }
        .onAppear {
            records = store.listRecords()
        }
        .sheet(item: $shareItem) { item in
            ActivityShareSheet(items: [PlainTextFileActivityItemSource(fileURL: item.fileURL, text: item.text)])
                .ignoresSafeArea()
        }
    }
}

// MARK: - Minimal Biometric Keychain Mac Unlock Password Sheet

struct BiometricPasswordSetupSheet: View {
    let language: AppLanguage
    let biometricKind: BiometricKind
    let hasExistingPassword: Bool
    let onSave: (String) throws -> Void
    let onRemove: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var password: String = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField(L10n.tr("Mac 登录密码", "Mac Login Password", language: language), text: $password)
                        .textContentType(.password)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } footer: {
                    Text(biometricKind.keychainNotice(in: language))
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                if hasExistingPassword {
                    Section {
                        Button(role: .destructive) {
                            HapticFeedback.selection()
                            onRemove()
                            dismiss()
                        } label: {
                            Text(L10n.tr("移除已存密码", "Remove Saved Password", language: language))
                        }
                    }
                }
            }
            .navigationTitle(biometricKind.unlockTitle(in: language))
            .navigationBarTitleDisplayMode(.inline)
            .sheetCancelConfirmToolbar(
                language: language,
                confirmLabel: L10n.tr("保存", "Save", language: language),
                confirmDisabled: password.isEmpty,
                onCancel: { dismiss() },
                onConfirm: {
                    do {
                        try onSave(password)
                        HapticFeedback.trigger(.success)
                        dismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            )
        }
    }
}

private struct DisplaySwitcherView: View {
    @ObservedObject var client: RemoteClient
    let displays: [DisplayInfo]
    let language: AppLanguage
    let onSelectFinished: () -> Void

    var body: some View {
        List {
            Section {
                ForEach(displays) { display in
                    let isSelected = client.activeTarget == ActiveTarget(type: .display, id: display.id)
                    Button {
                        HapticFeedback.selection()
                        client.selectTarget(ActiveTarget(type: .display, id: display.id))
                        onSelectFinished()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: display.isMain ? "laptopcomputer" : "display")
                                .font(.body)
                                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                                .frame(width: 24)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: HostNotice.displayName(display.name, isChinese: language.isChinese))
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(verbatim: "\(String(display.width)) × \(String(display.height))")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(L10n.tr("显示器", "Displays", language: language))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct DisplayScaleSettingsView: View {
    @Binding var scaleFactor: Double
    let language: AppLanguage

    private var percentText: String {
        "\(Int((scaleFactor * 100).rounded()))%"
    }

    var body: some View {
        List {
            Section {
                SettingsSliderRow(
                    title: L10n.tr("文字与界面大小", "Text & UI Scale", language: language),
                    valueText: percentText,
                    value: $scaleFactor,
                    range: UserPreferences.minDisplayScaleFactor...UserPreferences.maxDisplayScaleFactor,
                    step: 0.05,
                    leadingCaption: L10n.tr("更多空间", "More Space", language: language),
                    trailingCaption: L10n.tr("更大文字", "Larger Text", language: language)
                )
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(L10n.tr("显示缩放", "Display Scale", language: language))
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct SettingsSliderRow: View {
    let title: String
    let valueText: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    var leadingCaption: String? = nil
    var trailingCaption: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                Spacer()
                Text(verbatim: valueText)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Slider(value: $value, in: range, step: step)
                .accessibilityLabel(title)

            if let leadingCaption, let trailingCaption {
                HStack {
                    Text(leadingCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(trailingCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Secondary Level-2 Page: Tracking Speed + Native SF Symbol Gestures Guide

private struct TouchAndGesturesSettingsView: View {
    @Binding var sensitivity: Double
    let language: AppLanguage

    private struct GestureRowItem: Identifiable {
        let id: String
        let symbol: String
        let gesture: String
        let action: String
    }

    private var pointerGestures: [GestureRowItem] {
        [
            GestureRowItem(
                id: "move",
                symbol: "hand.point.up.left",
                gesture: L10n.tr("单指滑动", "1-Finger Drag", language: language),
                action: L10n.tr("移动光标", "Move Cursor", language: language)
            ),
            GestureRowItem(
                id: "click",
                symbol: "hand.tap",
                gesture: L10n.tr("单指轻点", "1-Finger Tap", language: language),
                action: L10n.tr("左键点击", "Left Click", language: language)
            ),
            GestureRowItem(
                id: "rightClick",
                symbol: "hand.tap.fill",
                gesture: L10n.tr("双指轻点", "2-Finger Tap", language: language),
                action: L10n.tr("右键点击", "Right Click", language: language)
            ),
            GestureRowItem(
                id: "scroll",
                symbol: "arrow.up.and.down",
                gesture: L10n.tr("双指滑动", "2-Finger Scroll", language: language),
                action: L10n.tr("惯性滚动", "Smooth Scroll", language: language)
            ),
            GestureRowItem(
                id: "pinch",
                symbol: "magnifyingglass",
                gesture: L10n.tr("双指捏合", "2-Finger Pinch", language: language),
                action: L10n.tr("缩放画面", "Zoom Canvas", language: language)
            ),
        ]
    }

    private var macGestures: [GestureRowItem] {
        [
            GestureRowItem(
                id: "threeTap",
                symbol: "keyboard",
                gesture: L10n.tr("三指轻点", "3-Finger Tap", language: language),
                action: L10n.tr("打开 / 收起键盘", "Toggle Keyboard", language: language)
            ),
            GestureRowItem(
                id: "holdDrag",
                symbol: "hand.point.up.left.and.text",
                gesture: L10n.tr("一指按住，另一指滑动", "Hold & Slide 2nd Finger", language: language),
                action: L10n.tr("持续拖移", "Click and Drag", language: language)
            ),
            GestureRowItem(
                id: "threeDrag",
                symbol: "hand.draw",
                gesture: L10n.tr("三指拖移", "3-Finger Drag", language: language),
                action: L10n.tr("拖拽窗口或选中文字", "Drag Window or Select Text", language: language)
            ),
            GestureRowItem(
                id: "threeUp",
                symbol: "rectangle.3.group",
                gesture: L10n.tr("三指上滑", "3-Finger Swipe Up", language: language),
                action: L10n.tr("调度中心", "Mission Control", language: language)
            ),
            GestureRowItem(
                id: "threeDown",
                symbol: "square.stack.3d.down.right",
                gesture: L10n.tr("三指下滑", "3-Finger Swipe Down", language: language),
                action: L10n.tr("应用窗口", "App Exposé", language: language)
            ),
            GestureRowItem(
                id: "threeLR",
                symbol: "arrow.left.and.right",
                gesture: L10n.tr("三指左右滑", "3-Finger Swipe Left / Right", language: language),
                action: L10n.tr("切换桌面空间", "Switch Spaces", language: language)
            ),
            GestureRowItem(
                id: "fourSpread",
                symbol: "menubar.dock.rectangle",
                gesture: L10n.tr("四指张开 / 捏合", "4-Finger Spread / Pinch", language: language),
                action: L10n.tr("显示桌面 / 启动台", "Show Desktop / Launchpad", language: language)
            ),
        ]
    }

    var body: some View {
        List {
            Section {
                SettingsSliderRow(
                    title: L10n.tr("指针速度", "Cursor Speed", language: language),
                    valueText: String(format: "%.2f×", sensitivity),
                    value: $sensitivity,
                    range: 0.4...2.5,
                    step: 0.05,
                    leadingCaption: L10n.tr("较慢", "Slower", language: language),
                    trailingCaption: L10n.tr("较快", "Faster", language: language)
                )
            }
            Section(L10n.tr("指针与缩放", "Pointer & Zoom", language: language)) {
                ForEach(pointerGestures) { item in
                    gestureRow(item)
                }
            }
            Section(L10n.tr("Mac 触控板手势", "Mac Trackpad Gestures", language: language)) {
                ForEach(macGestures) { item in
                    gestureRow(item)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(L10n.tr("触控与手势", "Touch & Gestures", language: language))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func gestureRow(_ item: GestureRowItem) -> some View {
        HStack(spacing: 12) {
            Image(systemName: item.symbol)
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(width: 24)
            Text(item.gesture)
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            Text(item.action)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }
}
