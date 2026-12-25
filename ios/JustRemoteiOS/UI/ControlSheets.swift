import SwiftUI

struct ControlCenterSheet: View {
    var client: RemoteClient?
    @ObservedObject var hostStore: HostStore
    var zoomController: RemoteCanvasZoomController?

    var body: some View {
        if let client, let zoomController {
            ConnectedSettingsBridge(client: client, hostStore: hostStore, zoomController: zoomController)
        } else {
            SettingsSheetContent(hostStore: hostStore, client: nil, zoomController: nil)
        }
    }
}

private struct ConnectedSettingsBridge: View {
    @ObservedObject var client: RemoteClient
    @ObservedObject var hostStore: HostStore
    @ObservedObject var zoomController: RemoteCanvasZoomController
    var body: some View { SettingsSheetContent(hostStore: hostStore, client: client, zoomController: zoomController) }
}

private struct SettingsSheetContent: View {
    @ObservedObject var hostStore: HostStore
    let client: RemoteClient?
    let zoomController: RemoteCanvasZoomController?
    @Environment(\.dismiss) private var dismiss
    @State private var showingBiometricPasswordSheet = false

    private var lang: AppLanguage { hostStore.preferences.language }
    private var biometricKind: BiometricKind { KeychainStore.currentBiometricKind() }
    private var selectableDisplays: [DisplayInfo] {
        (client?.displays ?? []).filter { !$0.name.localizedCaseInsensitiveContains("JustRemote") && !$0.name.contains("轻远控") }
    }

    private var viewModeBinding: Binding<ViewDisplayMode> {
        guard let client, let zoomController else { return $hostStore.preferences.viewDisplayMode }
        return Binding(
            get: { client.viewDisplayMode },
            set: { next in
                guard next != client.viewDisplayMode || hostStore.preferences.viewDisplayMode != next else { return }
                HapticFeedback.selection(); hostStore.preferences.viewDisplayMode = next
                if next != client.viewDisplayMode {
                    let sz = zoomController.recommendedVirtualDisplayLogicalSize(scaleFactor: hostStore.preferences.displayScaleFactor)
                    client.setViewDisplayMode(next, width: sz.width, height: sz.height)
                }
                dismiss()
            }
        )
    }

    private var navigationTitle: String {
        client.flatMap { $0.hello?.hostName ?? $0.activeHost?.hostName } ?? L10n.tr("设置", "Settings", language: lang)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker(selection: viewModeBinding) {
                        ForEach(ViewDisplayMode.allCases) { Text($0.displayName(in: lang)).tag($0) }
                    } label: { Label(L10n.tr("视图模式", "View Mode", language: lang), systemImage: "macwindow").foregroundStyle(.primary) }
                    .pickerStyle(.menu).disabled(client?.isObserveOnly ?? false)

                    Picker(selection: $hostStore.preferences.touchInputMode) {
                        ForEach(TouchInputMode.allCases) { Text($0.displayName(in: lang)).tag($0) }
                    } label: { Label(L10n.tr("触控方式", "Touch Input", language: lang), systemImage: "hand.tap").foregroundStyle(.primary) }
                    .pickerStyle(.menu)

                    NavigationLink {
                        DisplayScaleSettingsView(scaleFactor: $hostStore.preferences.displayScaleFactor, language: lang)
                    } label: {
                        LabeledContent {
                            Text(verbatim: "\(Int((hostStore.preferences.displayScaleFactor * 100).rounded()))%").monospacedDigit().foregroundStyle(.secondary)
                        } label: { Label(L10n.tr("显示缩放", "Display Scale", language: lang), systemImage: "textformat.size").foregroundStyle(.primary) }
                    }

                    NavigationLink {
                        TouchAndGesturesSettingsView(sensitivity: $hostStore.preferences.trackpadSensitivity, language: lang)
                    } label: {
                        LabeledContent {
                            Text(verbatim: String(format: "%.2f×", hostStore.preferences.trackpadSensitivity)).monospacedDigit().foregroundStyle(.secondary)
                        } label: { Label(L10n.tr("触控与手势", "Touch & Gestures", language: lang), systemImage: "hand.draw").foregroundStyle(.primary) }
                    }
                }

                Section {
                    Toggle(isOn: $hostStore.preferences.autoShowKeyboardOnTextFocus) {
                        Label(L10n.tr("点输入框自动弹键盘", "Auto-Show Keyboard", language: lang), systemImage: "keyboard").foregroundStyle(.primary)
                    }
                    if let client, client.hello?.capabilities?.features.contains("autoLockOnDisconnect") == true {
                        Toggle(isOn: Binding(get: { client.autoLockOnDisconnect }, set: { HapticFeedback.selection(); client.setAutoLockOnDisconnect($0) })) {
                            Label(L10n.tr("断线自动锁屏", "Auto-Lock on Disconnect", language: lang), systemImage: "lock.rotation").foregroundStyle(.primary)
                        }
                        .disabled(client.isObserveOnly)
                    }
                }

                Section(L10n.tr("更多", "More", language: lang)) {
                    NavigationLink { CustomizeCapsuleView(hostStore: hostStore) } label: {
                        Label(L10n.tr("边缘胶囊", "Edge Capsule", language: lang), systemImage: "slider.horizontal.3").foregroundStyle(.primary)
                    }
                    NavigationLink { CustomizeCapsuleView(hostStore: hostStore, target: .touchBar) } label: {
                        Label("Touch Bar", systemImage: "rectangle.topthird.inset.filled").foregroundStyle(.primary)
                    }

                    if let client {
                        if selectableDisplays.count > 1 {
                            NavigationLink {
                                DisplaySwitcherView(client: client, displays: selectableDisplays, language: lang) { dismiss() }
                            } label: {
                                LabeledContent {
                                    if let d = selectableDisplays.first(where: { client.activeTarget == ActiveTarget(type: .display, id: $0.id) }) {
                                        Text(verbatim: HostNotice.displayName(d.name, isChinese: lang.isChinese)).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                } label: { Label(L10n.tr("显示器", "Displays", language: lang), systemImage: "display.2").foregroundStyle(.primary) }
                            }
                        }
                        if client.activeHost != nil {
                            Button { HapticFeedback.light(); showingBiometricPasswordSheet = true } label: {
                                LabeledContent {
                                    HStack(spacing: 6) {
                                        Text(client.hasBiometricPasswordForActiveHost ? L10n.tr("已设置", "Set", language: lang) : L10n.tr("未设置", "Not Set", language: lang)).foregroundStyle(.secondary)
                                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                                    }
                                } label: { Label(biometricKind.unlockTitle(in: lang), systemImage: biometricKind.systemImage).foregroundStyle(.primary) }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    } else {
                        Picker(selection: $hostStore.preferences.language) {
                            ForEach(AppLanguage.allCases) { Text($0.displayName(in: lang)).tag($0) }
                        } label: { Label(L10n.tr("语言", "Language", language: lang), systemImage: "globe").foregroundStyle(.primary) }
                        .pickerStyle(.menu)
                        NavigationLink { DiagnosticHistoryView(store: DiagnosticRecordStore.defaultStore(), language: lang) } label: {
                            Label(L10n.tr("诊断记录", "Diagnostic Logs", language: lang), systemImage: "doc.text.magnifyingglass").foregroundStyle(.primary)
                        }
                    }
                }

                if let client {
                    Section {
                        NavigationLink { ConnectionStatusView(client: client, language: lang) } label: {
                            LabeledContent {
                                Text(verbatim: connectionSummaryText(for: client)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                            } label: { Label(L10n.tr("连接状态", "Connection", language: lang), systemImage: "waveform.path.ecg").foregroundStyle(.primary) }
                        }
                    }
                    Section {
                        Button(role: .destructive) { HapticFeedback.medium(); dismiss(); client.disconnect() } label: {
                            HStack { Spacer(); Text(L10n.tr("断开连接", "Disconnect", language: lang)).fontWeight(.semibold); Spacer() }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped).navigationTitle(navigationTitle).navigationBarTitleDisplayMode(.inline)
            .sheetCloseToolbar(language: lang) { dismiss() }
            .biometricPasswordSheet(isPresented: $showingBiometricPasswordSheet, hostID: client?.activeHost?.id, hostStore: hostStore, language: lang)
        }
    }

    private func connectionSummaryText(for client: RemoteClient) -> String {
        let path = ConnectionStatusView.formattedTransport(stats: client.stats, fallbackTransport: client.activeTransport, wireProtocol: nil, language: lang, compact: true)
        let label = path == "—" ? L10n.tr("已连接", "Connected", language: lang) : path
        return client.rttMs.map { "\(label) · \($0) ms" } ?? label
    }
}

extension View {
    func biometricPasswordSheet(isPresented: Binding<Bool>, hostID: UUID?, hostStore: HostStore, language: AppLanguage) -> some View {
        sheet(isPresented: isPresented) {
            if let hostID {
                BiometricPasswordSetupSheet(
                    language: language, biometricKind: KeychainStore.currentBiometricKind(),
                    hasExistingPassword: hostStore.hasBiometricPassword(for: hostID),
                    onSave: { try hostStore.saveBiometricPassword($0, for: hostID) },
                    onRemove: { hostStore.deleteBiometricPassword(for: hostID) }
                )
                .presentationDetents([.medium]).presentationDragIndicator(.visible)
            }
        }
    }
}

// MARK: - Connection Status Detail View

struct ConnectionStatusView: View {
    private struct ExportedDiagnosticsItem: Identifiable { let id = UUID(); let report: String; let fileURL: URL? }

    @ObservedObject var client: RemoteClient
    let language: AppLanguage
    var showCloseButton = false

    @Environment(\.dismiss) private var dismiss
    @State private var isExportingDiagnostics = false
    @State private var exportedDiagnostics: ExportedDiagnosticsItem?

    nonisolated static func formattedTransport(stats: StatsMessage?, fallbackTransport: TransportRoute?, wireProtocol: String?,
                                               language: AppLanguage, compact: Bool = false) -> String {
        let base: String = if let st = stats {
            if st.transport == "tailscale" {
                st.tailscaleRelay == "derp" ? L10n.tr("Tailscale 中继", "Tailscale Relay", language: language)
                    : (compact ? "Tailscale" : L10n.tr("Tailscale 直连", "Tailscale Direct", language: language))
            } else {
                compact ? L10n.tr("局域网", "LAN", language: language) : L10n.tr("局域网直连", "LAN Direct", language: language)
            }
        } else { fallbackTransport?.displayName ?? "—" }
        guard !compact, base != "—", (stats?.wireProtocol ?? wireProtocol) == "quic" else { return base }
        return "\(base) · QUIC"
    }

    nonisolated static func formattedCodecName(_ codec: String?) -> String {
        switch codec {
        case "videotoolbox-hevc-444": return "HEVC 4:4:4"
        case "videotoolbox-hevc-422": return "HEVC 4:2:2"
        case "videotoolbox-hevc": return "HEVC"
        case "videotoolbox-h264": return "H.264"
        case let other?: return other
        case nil: return "—"
        }
    }

    nonisolated static func formattedResolution(_ dims: CGSize) -> String {
        let w = Int(dims.width), h = Int(dims.height)
        return (w > 0 && h > 0) ? "\(w) × \(h)" : "—"
    }

    private var effectiveWire: String? { client.stats?.wireProtocol ?? client.activeWireProtocol ?? client.hello?.wireProtocol }
    private func msText(_ v: Double?) -> String { v.map { String(format: "%.1f ms", $0) } ?? "—" }

    var body: some View {
        List {
            Section {
                LabeledContent(L10n.tr("连接方式", "Transport", language: language),
                               value: Self.formattedTransport(stats: client.stats, fallbackTransport: client.activeTransport, wireProtocol: effectiveWire, language: language))
                LabeledContent(L10n.tr("加密", "Encryption", language: language),
                               value: client.isEncrypted ? (effectiveWire == "quic" ? "TLS 1.3" : "AES-256-GCM") : "—")
                LabeledContent(L10n.tr("编码", "Codec", language: language), value: Self.formattedCodecName(client.stats?.codec))
            }
            Section {
                LabeledContent(L10n.tr("分辨率", "Resolution", language: language), value: Self.formattedResolution(client.videoDimensions))
                LabeledContent(L10n.tr("帧率", "Frame Rate", language: language), value: (client.stats?.fps ?? client.clientFps).map { String(format: "%.1f fps", $0) } ?? "—")
                LabeledContent(L10n.tr("延迟", "Latency", language: language), value: client.rttMs.map { "\($0) ms" } ?? "—")
                LabeledContent(L10n.tr("码率", "Bitrate", language: language),
                               value: client.stats?.bitrateKbps.map { $0 >= 1000 ? String(format: "%.1f Mbps", Double($0) / 1000.0) : "\($0) kbps" } ?? "—")
                LabeledContent(L10n.tr("Mac 编码", "Mac Encode", language: language), value: msText(client.stats?.encodeMs))
                LabeledContent(L10n.tr("iOS 解码", "iOS Decode", language: language), value: msText(client.clientDecodeMs))
                LabeledContent(L10n.tr("补清耗时", "Crisp Patch", language: language), value: msText(client.stats?.crispMs))
            }
            .monospacedDigit()

            if let store = client.diagnosticStore {
                Section {
                    NavigationLink { DiagnosticHistoryView(store: store, language: language) } label: {
                        Label(L10n.tr("诊断记录", "Diagnostic Logs", language: language), systemImage: "doc.text.magnifyingglass").foregroundStyle(.primary)
                    }
                }
            }
        }
        .listStyle(.insetGrouped).navigationTitle(L10n.tr("连接状态", "Connection", language: language)).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: showCloseButton ? .topBarLeading : .topBarTrailing) {
                Button { exportDiagnostics() } label: { Image(systemName: "square.and.arrow.up") }
                    .disabled(isExportingDiagnostics)
                    .accessibilityLabel(L10n.tr("导出诊断日志", "Export Diagnostics", language: language))
            }
        }
        .sheetCloseToolbar(isPresented: showCloseButton, language: language) { dismiss() }
        .sheet(item: $exportedDiagnostics) { item in
            ActivityShareSheet(items: item.fileURL.map { [PlainTextFileActivityItemSource(fileURL: $0, text: item.report)] } ?? [item.report]).ignoresSafeArea()
        }
    }

    private func exportDiagnostics() {
        guard !isExportingDiagnostics else { return }
        isExportingDiagnostics = true; HapticFeedback.light()
        Task { @MainActor in
            defer { isExportingDiagnostics = false }
            let r = await client.exportDiagnosticReportFile()
            exportedDiagnostics = ExportedDiagnosticsItem(report: r.report, fileURL: r.fileURL)
        }
    }
}

// MARK: - Diagnostic History, Biometric Setup, Display Switcher, Scale & Gestures

struct DiagnosticHistoryView: View {
    private struct ShareItem: Identifiable { let id: String; let fileURL: URL; let text: String }
    let store: DiagnosticRecordStore
    let language: AppLanguage
    @State private var records: [DiagnosticRecord] = []
    @State private var shareItem: ShareItem?

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .medium; return f
    }()

    var body: some View {
        Group {
            if records.isEmpty {
                ContentUnavailableView(
                    L10n.tr("暂无诊断记录", "No Diagnostic Logs", language: language), systemImage: "doc.text.magnifyingglass",
                    description: Text(L10n.tr("连接会话或导出诊断日志后会自动保留最近记录。", "Recent session diagnostic logs are saved here automatically.", language: language))
                )
            } else {
                List {
                    ForEach(records) { r in
                        Button {
                            HapticFeedback.light()
                            guard let text = store.readContent(for: r) else { records = store.listRecords(); return }
                            shareItem = ShareItem(id: r.id, fileURL: r.fileURL, text: text)
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(r.createdAt.map { Self.dateFormatter.string(from: $0) } ?? r.id).font(.body).foregroundStyle(.primary)
                                    if !r.subtitle.isEmpty { Text(verbatim: r.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                                }
                                Spacer()
                                Image(systemName: "square.and.arrow.up").font(.subheadline).foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete { offsets in offsets.forEach { store.delete(id: records[$0].id) }; records = store.listRecords() }
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle(L10n.tr("诊断记录", "Diagnostic Logs", language: language)).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !records.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.tr("清空", "Clear", language: language), role: .destructive) { HapticFeedback.light(); store.deleteAll(); records = [] }
                }
            }
        }
        .onAppear { records = store.listRecords() }
        .sheet(item: $shareItem) { ActivityShareSheet(items: [PlainTextFileActivityItemSource(fileURL: $0.fileURL, text: $0.text)]).ignoresSafeArea() }
    }
}

struct BiometricPasswordSetupSheet: View {
    let language: AppLanguage, biometricKind: BiometricKind, hasExistingPassword: Bool
    let onSave: (String) throws -> Void, onRemove: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField(L10n.tr("Mac 登录密码", "Mac Login Password", language: language), text: $password)
                        .textContentType(.password).autocorrectionDisabled().textInputAutocapitalization(.never)
                } footer: { Text(biometricKind.keychainNotice(in: language)) }
                if let errorMessage { Section { Text(errorMessage).font(.footnote).foregroundStyle(.red) } }
                if hasExistingPassword {
                    Section {
                        Button(role: .destructive) { HapticFeedback.selection(); onRemove(); dismiss() } label: {
                            Text(L10n.tr("移除已存密码", "Remove Saved Password", language: language))
                        }
                    }
                }
            }
            .navigationTitle(biometricKind.unlockTitle(in: language)).navigationBarTitleDisplayMode(.inline)
            .sheetCancelConfirmToolbar(language: language, confirmLabel: L10n.tr("保存", "Save", language: language), confirmDisabled: password.isEmpty,
                                       onCancel: { dismiss() }, onConfirm: {
                do { try onSave(password); HapticFeedback.trigger(.success); dismiss() }
                catch { errorMessage = error.localizedDescription }
            })
        }
    }
}

private struct DisplaySwitcherView: View {
    @ObservedObject var client: RemoteClient
    let displays: [DisplayInfo], language: AppLanguage
    let onSelectFinished: () -> Void

    var body: some View {
        List {
            Section {
                ForEach(displays) { d in
                    let selected = client.activeTarget == ActiveTarget(type: .display, id: d.id)
                    Button {
                        HapticFeedback.selection(); client.selectTarget(ActiveTarget(type: .display, id: d.id)); onSelectFinished()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: d.isMain ? "laptopcomputer" : "display").font(.body)
                                .foregroundStyle(selected ? Color.accentColor : Color.secondary).frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: HostNotice.displayName(d.name, isChinese: language.isChinese)).font(.body).foregroundStyle(.primary).lineLimit(1)
                                Text(verbatim: "\(d.width) × \(d.height)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if selected { Image(systemName: "checkmark").font(.subheadline.weight(.semibold)).foregroundStyle(Color.accentColor) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .listStyle(.insetGrouped).navigationTitle(L10n.tr("显示器", "Displays", language: language)).navigationBarTitleDisplayMode(.inline)
    }
}

private struct DisplayScaleSettingsView: View {
    @Binding var scaleFactor: Double
    let language: AppLanguage
    var body: some View {
        List {
            Section {
                SettingsSliderRow(
                    title: L10n.tr("文字与界面大小", "Text & UI Scale", language: language),
                    valueText: "\(Int((scaleFactor * 100).rounded()))%", value: $scaleFactor,
                    range: UserPreferences.minDisplayScaleFactor...UserPreferences.maxDisplayScaleFactor, step: 0.05,
                    leadingCaption: L10n.tr("更多空间", "More Space", language: language),
                    trailingCaption: L10n.tr("更大文字", "Larger Text", language: language)
                )
            }
        }
        .listStyle(.insetGrouped).navigationTitle(L10n.tr("显示缩放", "Display Scale", language: language)).navigationBarTitleDisplayMode(.inline)
    }
}

struct SettingsSliderRow: View {
    let title, valueText: String
    @Binding var value: Double
    let range: ClosedRange<Double>, step: Double
    var leadingCaption, trailingCaption: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Text(title); Spacer(); Text(verbatim: valueText).monospacedDigit().foregroundStyle(.secondary) }
            Slider(value: $value, in: range, step: step).accessibilityLabel(title)
            if let l = leadingCaption, let r = trailingCaption {
                HStack { Text(l); Spacer(); Text(r) }.font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct TouchAndGesturesSettingsView: View {
    @Binding var sensitivity: Double
    let language: AppLanguage

    private func rows(_ pairs: [(String, String, String, String, String)]) -> [(id: String, symbol: String, gesture: String, action: String)] {
        pairs.map { (id: $0.0, symbol: $0.0, gesture: L10n.tr($0.1, $0.2, language: language), action: L10n.tr($0.3, $0.4, language: language)) }
    }

    private var pointerRows: [(id: String, symbol: String, gesture: String, action: String)] {
        rows([("hand.point.up.left", "单指滑动", "1-Finger Drag", "移动光标", "Move Cursor"),
              ("hand.tap", "单指轻点", "1-Finger Tap", "左键点击", "Left Click"),
              ("hand.tap.fill", "双指轻点", "2-Finger Tap", "右键点击", "Right Click"),
              ("arrow.up.and.down", "双指滑动", "2-Finger Scroll", "惯性滚动", "Smooth Scroll"),
              ("magnifyingglass", "双指捏合", "2-Finger Pinch", "缩放画面", "Zoom Canvas")])
    }

    private var macRows: [(id: String, symbol: String, gesture: String, action: String)] {
        rows([("keyboard", "三指轻点", "3-Finger Tap", "打开 / 收起键盘", "Toggle Keyboard"),
              ("hand.point.up.left.and.text", "一指按住，另一指滑动", "Hold & Slide 2nd Finger", "持续拖移", "Click and Drag"),
              ("hand.draw", "三指拖移", "3-Finger Drag", "拖拽窗口或选中文字", "Drag Window or Select Text"),
              ("rectangle.3.group", "三指上滑", "3-Finger Swipe Up", "调度中心", "Mission Control"),
              ("square.stack.3d.down.right", "三指下滑", "3-Finger Swipe Down", "应用窗口", "App Exposé"),
              ("arrow.left.and.right", "三指左右滑", "3-Finger Swipe Left / Right", "切换桌面空间", "Switch Spaces"),
              ("menubar.dock.rectangle", "四指张开 / 捏合", "4-Finger Spread / Pinch", "显示桌面 / 启动台", "Show Desktop / Launchpad")])
    }

    var body: some View {
        List {
            Section {
                SettingsSliderRow(
                    title: L10n.tr("指针速度", "Cursor Speed", language: language),
                    valueText: String(format: "%.2f×", sensitivity), value: $sensitivity, range: 0.4...2.5, step: 0.05,
                    leadingCaption: L10n.tr("较慢", "Slower", language: language), trailingCaption: L10n.tr("较快", "Faster", language: language)
                )
            }
            section(L10n.tr("指针与缩放", "Pointer & Zoom", language: language), items: pointerRows)
            section(L10n.tr("Mac 触控板手势", "Mac Trackpad Gestures", language: language), items: macRows)
        }
        .listStyle(.insetGrouped).navigationTitle(L10n.tr("触控与手势", "Touch & Gestures", language: language)).navigationBarTitleDisplayMode(.inline)
    }

    private func section(_ title: String, items: [(id: String, symbol: String, gesture: String, action: String)]) -> some View {
        Section(title) {
            ForEach(items, id: \.id) { item in
                HStack(spacing: 12) {
                    Image(systemName: item.symbol).font(.body).foregroundStyle(.secondary).frame(width: 24)
                    Text(item.gesture).foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    Text(item.action).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                }
            }
        }
    }
}
