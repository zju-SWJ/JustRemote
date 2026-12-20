import SwiftUI
import UniformTypeIdentifiers

/// Ultra-clean Apple native control sheet (Always-On Adaptive Virtual Display — zero redundant display toggles).
struct ControlCenterSheet: View {
    @ObservedObject var client: RemoteClient
    @ObservedObject var hostStore: HostStore
    @Environment(\.dismiss) private var dismiss

    @State private var showingFileImporter = false
    @State private var showingBiometricPasswordSheet = false

    private var lang: AppLanguage { hostStore.preferences.language }

    /// Physical displays only (omitting the always-on Adaptive Virtual Display).
    private var selectableDisplays: [DisplayInfo] {
        client.displays.filter {
            !$0.name.localizedCaseInsensitiveContains("JustRemote") && !$0.name.contains("轻远控")
        }
    }

    private var hasSavedBiometricPassword: Bool {
        _ = hostStore.biometricPasswordRevision
        return client.hasBiometricPasswordForActiveHost
    }

    private var biometricKind: BiometricKind {
        KeychainStore.currentBiometricKind()
    }

    var body: some View {
        NavigationStack {
            List {
                if selectableDisplays.count > 1 {
                    displaysSection
                }
                clipboardAndFilesSection
                sessionToolsSection
                preferencesSection
                disconnectSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle(client.hello?.hostName ?? client.activeHost?.hostName ?? L10n.tr("控制", "Controls", language: lang))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("完成", "Done", language: lang)) { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .fileImporter(
                isPresented: $showingFileImporter,
                allowedContentTypes: [.item]
            ) { result in
                if case .success(let url) = result {
                    dismiss()
                    Task { @MainActor in
                        await client.sendFileToMac(url: url)
                    }
                }
            }
            .sheet(isPresented: $showingBiometricPasswordSheet) {
                if let hostID = client.activeHost?.id {
                    BiometricPasswordSetupSheet(
                        language: lang,
                        biometricKind: biometricKind,
                        hasExistingPassword: hasSavedBiometricPassword,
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

    // MARK: - Optional Multi-Display Switcher (Only when Mac has >1 physical display)

    private var displaysSection: some View {
        Section(L10n.tr("屏幕", "Displays", language: lang)) {
            ForEach(selectableDisplays) { display in
                let isSelected = client.activeTarget == ActiveTarget(type: .display, id: display.id)
                Button {
                    HapticFeedback.selection()
                    client.selectTarget(ActiveTarget(type: .display, id: display.id))
                    dismiss()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: display.isMain ? "laptopcomputer" : "display")
                            .font(.body)
                            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                            .frame(width: 24)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: display.name)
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

    // MARK: - Universal Image + Text Clipboard & Remote AirDrop File Drop

    private var clipboardAndFilesSection: some View {
        Section {
            HStack(spacing: 12) {
                Label(L10n.tr("粘贴到 Mac", "Paste to Mac", language: lang), systemImage: "doc.on.clipboard")
                    .foregroundStyle(.primary)

                Spacer(minLength: 12)

                PasteButton(supportedContentTypes: [.image, .utf8PlainText]) { providers in
                    handlePastedProviders(providers)
                }
                .buttonBorderShape(.capsule)
            }

            Button {
                HapticFeedback.light()
                showingFileImporter = true
            } label: {
                HStack(spacing: 12) {
                    Label(L10n.tr("发送文件到 Mac", "Send File to Mac", language: lang), systemImage: "arrow.up.doc")
                        .foregroundStyle(.primary)
                    Spacer()
                    if let progress = client.fileTransferProgress {
                        ProgressView(value: progress)
                            .progressViewStyle(.circular)
                            .controlSize(.small)
                    }
                }
            }
            .disabled(client.fileTransferProgress != nil)
        } header: {
            Text(L10n.tr("剪贴板与文件", "Clipboard & Files", language: lang))
        }
    }

    // MARK: - Dynamic Touch ID / Face ID Mac Unlock & Observe-Only Mode

    private var sessionToolsSection: some View {
        Section {
            if client.activeHost != nil {
                HStack(spacing: 10) {
                    Button {
                        HapticFeedback.light()
                        if hasSavedBiometricPassword {
                            dismiss()
                            Task { @MainActor in
                                await client.sendBiometricPassword(submit: false)
                            }
                        } else {
                            showingBiometricPasswordSheet = true
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Label(biometricKind.unlockTitle(in: lang), systemImage: biometricKind.systemImage)
                                .foregroundStyle(.primary)
                            Spacer()
                            if !hasSavedBiometricPassword {
                                Text(L10n.tr("设置", "Set Up", language: lang))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if hasSavedBiometricPassword {
                        Menu {
                            Button {
                                showingBiometricPasswordSheet = true
                            } label: {
                                Label(L10n.tr("更改密码", "Change Password", language: lang), systemImage: "key")
                            }
                            if let hostID = client.activeHost?.id {
                                Button(role: .destructive) {
                                    HapticFeedback.selection()
                                    hostStore.deleteBiometricPassword(for: hostID)
                                } label: {
                                    Label(L10n.tr("移除密码", "Remove Password", language: lang), systemImage: "trash")
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(L10n.tr("管理解锁密码", "Manage Unlock Password", language: lang))
                    }
                }
            }

            Toggle(isOn: $client.isObserveOnly) {
                Label(L10n.tr("锁定输入", "Lock Input", language: lang), systemImage: client.isObserveOnly ? "lock.fill" : "lock")
            }
        }
    }

    private func handlePastedProviders(_ providers: [NSItemProvider]) {
        guard !providers.isEmpty else { return }

        if let imageProvider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }) {
            let typeID = imageProvider.hasItemConformingToTypeIdentifier(UTType.png.identifier)
                ? UTType.png.identifier
                : UTType.image.identifier
            let remoteClient = client
            _ = imageProvider.loadDataRepresentation(forTypeIdentifier: typeID) { data, _ in
                guard let data, !data.isEmpty else { return }
                Task { @MainActor in
                    remoteClient.pasteImageToMac(data)
                }
            }
            dismiss()
            return
        }

        if let textProvider = providers.first(where: { $0.canLoadObject(ofClass: NSString.self) }) {
            let remoteClient = client
            _ = textProvider.loadObject(ofClass: NSString.self) { reading, _ in
                guard let text = reading as? String, !text.isEmpty else { return }
                Task { @MainActor in
                    remoteClient.pasteClipboardToMac(text)
                }
            }
            dismiss()
        }
    }

    // MARK: - Preferences

    private var preferencesSection: some View {
        Section(L10n.tr("偏好", "Preferences", language: lang)) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L10n.tr("触控灵敏度", "Tracking Speed", language: lang))
                    Spacer()
                    Text(verbatim: String(format: "%.2fx", hostStore.preferences.trackpadSensitivity))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: $hostStore.preferences.trackpadSensitivity, in: 0.4...2.5, step: 0.05)
            }

            NavigationLink {
                CustomizeCapsuleView(hostStore: hostStore)
            } label: {
                Label(L10n.tr("边缘胶囊", "Edge Capsule", language: lang), systemImage: "slider.horizontal.3")
                    .foregroundStyle(.primary)
            }

            NavigationLink {
                GesturesReferenceView(language: lang)
            } label: {
                Label(L10n.tr("手势", "Gestures", language: lang), systemImage: "hand.draw")
                    .foregroundStyle(.primary)
            }

            NavigationLink {
                ConnectionStatusView(client: client, language: lang)
            } label: {
                LabeledContent {
                    Text(verbatim: connectionSummaryText)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } label: {
                    Label(L10n.tr("连接状态", "Connection", language: lang), systemImage: "waveform.path.ecg")
                        .foregroundStyle(.primary)
                }
            }

            Picker(L10n.tr("语言", "Language", language: lang), selection: $hostStore.preferences.language) {
                ForEach(AppLanguage.allCases) { option in
                    Text(option.displayName(in: lang)).tag(option)
                }
            }
            .pickerStyle(.menu)
        }
    }

    private var connectionSummaryText: String {
        let path: String = {
            if let st = client.stats {
                if st.transport == "tailscale" {
                    return st.tailscaleRelay == "derp"
                        ? L10n.tr("Tailscale 中继", "Tailscale Relay", language: lang)
                        : L10n.tr("Tailscale", "Tailscale", language: lang)
                }
                return L10n.tr("局域网", "LAN", language: lang)
            }
            return client.activeTransport?.displayName ?? L10n.tr("已连接", "Connected", language: lang)
        }()
        if let rtt = client.rttMs {
            return "\(path) · \(rtt) ms"
        }
        return path
    }

    // MARK: - Disconnect

    private var disconnectSection: some View {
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

// MARK: - Apple-Native Connection Status Detail View (`连接状态`)

private struct ConnectionStatusView: View {
    @ObservedObject var client: RemoteClient
    let language: AppLanguage

    private var transportText: String {
        if let st = client.stats {
            if st.transport == "tailscale" {
                return st.tailscaleRelay == "derp"
                    ? L10n.tr("Tailscale 中继", "Tailscale Relay", language: language)
                    : L10n.tr("Tailscale 直连", "Tailscale Direct", language: language)
            }
            return L10n.tr("局域网直连", "LAN Direct", language: language)
        }
        return client.activeTransport?.displayName ?? "—"
    }

    private var codecText: String {
        if let codec = client.stats?.codec {
            switch codec {
            case "videotoolbox-hevc": return "HEVC"
            case "videotoolbox-h264": return "H.264"
            case "dirty-rect-jpeg": return "JPEG"
            default: return codec
            }
        }
        return "—"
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
        return "\(kbps) Kbps"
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
                    value: client.isEncrypted ? "AES-256-GCM" : "—"
                )
                LabeledContent(L10n.tr("编码", "Codec", language: language), value: codecText)
            }

            Section {
                LabeledContent(L10n.tr("帧率", "Frame Rate", language: language), value: fpsText)
                LabeledContent(L10n.tr("延迟", "Latency", language: language), value: rttText)
                LabeledContent(L10n.tr("码率", "Bitrate", language: language), value: bitrateText)
                LabeledContent(L10n.tr("Mac 编码", "Mac Encode", language: language), value: msText(client.stats?.encodeMs))
                LabeledContent(L10n.tr("iOS 解码", "iOS Decode", language: language), value: msText(client.clientDecodeMs))
                LabeledContent(L10n.tr("补清耗时", "Crisp Patch", language: language), value: msText(client.stats?.crispMs))
            }
            .monospacedDigit()
        }
        .listStyle(.insetGrouped)
        .navigationTitle(L10n.tr("连接状态", "Connection", language: language))
        .navigationBarTitleDisplayMode(.inline)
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
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("取消", "Cancel", language: language)) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("保存", "Save", language: language)) {
                        do {
                            try onSave(password)
                            HapticFeedback.trigger(.success)
                            dismiss()
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(password.isEmpty)
                }
            }
        }
    }
}

// MARK: - Clean 1-Page Native SF Symbol Gestures Reference

private struct GesturesReferenceView: View {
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
                action: L10n.tr("右键菜单", "Right Click", language: language)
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
        .navigationTitle(L10n.tr("手势", "Gestures", language: language))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func gestureRow(_ item: GestureRowItem) -> some View {
        HStack(spacing: 12) {
            Image(systemName: item.symbol)
                .font(.body)
                .foregroundStyle(Color.accentColor)
                .frame(width: 24)
            Text(item.gesture)
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            Text(item.action)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }
}
