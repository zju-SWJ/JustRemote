import SwiftUI

struct DiscoveryView: View {
    @ObservedObject var client: RemoteClient
    @ObservedObject var hostStore: HostStore
    @ObservedObject var browser: BonjourBrowser

    @State private var showingQRScanner = false
    @State private var pendingManualEntry = false
    @State private var showingManualSheet = false
    @State private var showingSettingsSheet = false
    @State private var manualPrefillURL: String = ""
    @State private var manualPrefillName: String = ""

    private var lang: AppLanguage { hostStore.preferences.language }

    private var unexpectedFailureMessage: String? {
        guard case .failed(let message) = client.connectionState else { return nil }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "连接已断开", trimmed != "Disconnected" else { return nil }
        return trimmed
    }

    private var unpairedNearbyMacs: [DiscoveredMac] {
        browser.discoveredMacs.filter { mac in
            !hostStore.savedHosts.contains { matches(saved: $0, nearby: mac) }
        }
    }

    private var isEmptyState: Bool {
        hostStore.savedHosts.isEmpty && unpairedNearbyMacs.isEmpty && unexpectedFailureMessage == nil
    }

    var body: some View {
        NavigationStack {
            Group {
                if isEmptyState {
                    ContentUnavailableView {
                        Label(L10n.tr("添加 Mac", "Add a Mac", language: lang), systemImage: "macbook.and.iphone")
                    } description: {
                        VStack(spacing: 6) {
                            if let error = browser.lastError, !error.isEmpty {
                                Text(error)
                                    .foregroundStyle(.orange)
                            } else if browser.isScanning {
                                Text(L10n.tr("正在搜索附近的 Mac…", "Looking for nearby Macs…", language: lang))
                            }
                            Text(L10n.tr("在 Mac 菜单栏打开轻远控，扫码即可配对", "Open JustRemote from your Mac's menu bar to scan its QR code", language: lang))
                        }
                    } actions: {
                        Button {
                            HapticFeedback.light()
                            showingQRScanner = true
                        } label: {
                            Label(L10n.tr("扫码配对", "Scan QR Code", language: lang), systemImage: "qrcode.viewfinder")
                        }
                        .buttonStyle(.borderedProminent)

                        Button(L10n.tr("手动连接", "Manual Connect", language: lang)) {
                            manualPrefillURL = ""
                            manualPrefillName = ""
                            showingManualSheet = true
                        }
                        .buttonStyle(.borderless)
                    }
                } else {
                    List {
                        if let failureMessage = unexpectedFailureMessage {
                            Section {
                                HStack(spacing: 12) {
                                    Image(systemName: "wifi.exclamationmark")
                                        .foregroundStyle(.orange)
                                    Text(failureMessage)
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                    Spacer(minLength: 8)
                                    if let host = client.activeHost {
                                        Button {
                                            client.connect(to: host)
                                        } label: {
                                            Image(systemName: "arrow.clockwise")
                                                .font(.subheadline.weight(.semibold))
                                        }
                                        .buttonStyle(.bordered)
                                        .buttonBorderShape(.circle)
                                        .controlSize(.small)
                                        .accessibilityLabel(L10n.tr("重连", "Reconnect", language: lang))
                                    }
                                }
                            }
                        }

                        if let browserError = browser.lastError, !browserError.isEmpty {
                            Section {
                                HStack(spacing: 12) {
                                    Image(systemName: "network.slash")
                                        .foregroundStyle(.orange)
                                    Text(browserError)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        if !hostStore.savedHosts.isEmpty {
                            Section(L10n.tr("我的 Mac", "My Macs", language: lang)) {
                                ForEach(hostStore.savedHosts) { host in
                                    let live = nearbyMatch(for: host)
                                    MacListRow(savedHost: host, nearby: live, language: lang) {
                                        handleTapSavedHost(host, nearby: live)
                                    }
                                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                        Button(role: .destructive) {
                                            hostStore.removeHost(id: host.id)
                                        } label: {
                                            Label(L10n.tr("移除", "Remove", language: lang), systemImage: "trash")
                                        }
                                    }
                                }
                            }
                        }

                        if !unpairedNearbyMacs.isEmpty {
                            Section(L10n.tr("附近", "Nearby", language: lang)) {
                                ForEach(unpairedNearbyMacs) { mac in
                                    MacListRow(unpairedMac: mac, language: lang) {
                                        HapticFeedback.light()
                                        showingQRScanner = true
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .refreshable {
                        browser.refresh()
                    }
                }
            }
            .navigationTitle(L10n.tr("轻远控", "JustRemote", language: lang))
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        HapticFeedback.light()
                        showingSettingsSheet = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel(L10n.tr("设置", "Settings", language: lang))
                }

                if !isEmptyState {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button {
                                HapticFeedback.light()
                                showingQRScanner = true
                            } label: {
                                Label(L10n.tr("扫码配对", "Scan QR Code", language: lang), systemImage: "qrcode.viewfinder")
                            }

                            Button {
                                manualPrefillURL = ""
                                manualPrefillName = ""
                                showingManualSheet = true
                            } label: {
                                Label(L10n.tr("手动连接", "Manual Connect", language: lang), systemImage: "keyboard")
                            }
                        } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel(L10n.tr("添加 Mac", "Add Mac", language: lang))
                    }
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = client.lastToast {
                GlassStatusPill(
                    systemImage: toast.kind.systemImage,
                    iconColor: toast.kind.tintColor,
                    text: toast.message,
                    shadowOpacity: 0
                )
                .padding(.horizontal, 20)
                .padding(.bottom, 18)
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.easeOut(duration: 0.2), value: client.lastToast)
        .onAppear {
            browser.start()
        }
        .onDisappear {
            browser.stop()
        }
        .sheet(isPresented: $showingSettingsSheet) {
            ControlCenterSheet(hostStore: hostStore)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .fullScreenCover(
            isPresented: $showingQRScanner,
            onDismiss: {
                if pendingManualEntry {
                    pendingManualEntry = false
                    showingManualSheet = true
                }
            }
        ) {
            QRScannerSheetView(
                language: lang,
                onScanned: { code in
                    _ = client.connect(pairingURLString: code)
                },
                onManualEntry: {
                    manualPrefillURL = ""
                    manualPrefillName = ""
                    pendingManualEntry = true
                }
            )
        }
        .sheet(isPresented: $showingManualSheet) {
            ManualConnectSheet(
                language: lang,
                initialAddress: manualPrefillURL,
                initialName: manualPrefillName,
                onConnectURL: { urlString in
                    _ = client.connect(pairingURLString: urlString)
                },
                onConnectManual: { address, token, name in
                    client.connectManual(baseURL: address, token: token, hostName: name)
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private func matches(saved: SavedMacHost, nearby: DiscoveredMac) -> Bool {
        if let base = nearby.baseURL,
           saved.lanURL == base || saved.bonjourURL == base {
            return true
        }
        if let resolved = nearby.resolvedHost,
           let lan = saved.lanURL,
           URL(string: lan)?.host?.caseInsensitiveCompare(resolved) == .orderedSame {
            return true
        }
        return saved.hostName.caseInsensitiveCompare(nearby.hostName) == .orderedSame
    }

    private func nearbyMatch(for host: SavedMacHost) -> DiscoveredMac? {
        browser.discoveredMacs.first { matches(saved: host, nearby: $0) }
    }

    private func handleTapSavedHost(_ host: SavedMacHost, nearby: DiscoveredMac?) {
        HapticFeedback.light()
        if host.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            showingQRScanner = true
            return
        }
        var target = host
        if let freshLAN = nearby?.baseURL, target.lanURL != freshLAN {
            target.lanURL = freshLAN
            target = hostStore.upsertHost(target)
        }
        client.connect(to: target)
    }
}

// MARK: - Native Row Component

private struct MacListRow: View {
    let hostName: String
    let subtitle: String?
    let isOnlineLAN: Bool
    let isPaired: Bool
    let language: AppLanguage
    let onTap: () -> Void

    init(savedHost host: SavedMacHost, nearby: DiscoveredMac?, language: AppLanguage, onTap: @escaping () -> Void) {
        self.hostName = host.hostName
        self.isOnlineLAN = nearby != nil
        self.isPaired = true
        self.language = language
        self.onTap = onTap
        if let nearby {
            let lan = L10n.tr("局域网", "LAN", language: language)
            self.subtitle = nearby.rttMs.map { "\(lan) · \($0) ms" } ?? lan
        } else {
            self.subtitle = host.tsURL != nil
                ? "\(host.primaryDisplayAddress) · Tailscale"
                : host.primaryDisplayAddress
        }
    }

    init(unpairedMac mac: DiscoveredMac, language: AppLanguage, onTap: @escaping () -> Void) {
        self.hostName = mac.hostName
        self.isOnlineLAN = false
        self.isPaired = false
        self.language = language
        self.onTap = onTap
        if let rtt = mac.rttMs {
            self.subtitle = "\(L10n.tr("局域网", "LAN", language: language)) · \(rtt) ms"
        } else if let host = mac.resolvedHost, let port = mac.port {
            self.subtitle = "\(host):\(String(port))"
        } else {
            self.subtitle = nil
        }
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Image(systemName: macIconName(for: hostName))
                    .font(.system(size: 19, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(isPaired ? Color.accentColor : Color.secondary)
                    .frame(width: 34, height: 34)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: hostName)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if let subtitle {
                        HStack(spacing: 5) {
                            if isOnlineLAN {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 6, height: 6)
                            }
                            Text(verbatim: subtitle)
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 8)

                if isPaired {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                } else {
                    Image(systemName: "qrcode.viewfinder")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(L10n.tr("配对", "Pair", language: language))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private func macIconName(for hostName: String) -> String {
    let lower = hostName.lowercased()
    if lower.contains("macbook") || lower.contains("air") || lower.contains("pro") {
        return "laptopcomputer"
    }
    if lower.contains("mini") {
        return "macmini"
    }
    if lower.contains("studio") {
        return "macstudio"
    }
    if lower.contains("imac") {
        return "desktopcomputer"
    }
    return "laptopcomputer"
}

// MARK: - Clean Native Manual Connect Sheet

struct ManualConnectSheet: View {
    let language: AppLanguage
    let initialAddress: String
    let initialName: String
    let onConnectURL: (String) -> Void
    let onConnectManual: (String, String, String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var address: String
    @State private var token: String = ""
    @State private var hostName: String

    init(
        language: AppLanguage = .system,
        initialAddress: String = "",
        initialName: String = "",
        onConnectURL: @escaping (String) -> Void,
        onConnectManual: @escaping (String, String, String?) -> Void
    ) {
        self.language = language
        self.initialAddress = initialAddress
        self.initialName = initialName
        self.onConnectURL = onConnectURL
        self.onConnectManual = onConnectManual
        _address = State(initialValue: initialAddress)
        _hostName = State(initialValue: initialName)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        Label(L10n.tr("粘贴配对链接", "Paste Pairing Link", language: language), systemImage: "doc.on.clipboard")
                            .foregroundStyle(.primary)
                        Spacer(minLength: 12)
                        PasteButton(payloadType: String.self) { strings in
                            handlePastedStrings(strings)
                        }
                        .buttonBorderShape(.capsule)
                    }
                }

                Section {
                    TextField(
                        L10n.tr("Mac 地址（如 192.168.1.42:9876）", "Mac Address (e.g. 192.168.1.42:9876)", language: language),
                        text: $address
                    )
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    SecureField(L10n.tr("配对令牌", "Pairing Token", language: language), text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    TextField(L10n.tr("名称（可选）", "Name (Optional)", language: language), text: $hostName)
                        .autocorrectionDisabled()
                }
            }
            .navigationTitle(L10n.tr("手动连接", "Manual Connect", language: language))
            .navigationBarTitleDisplayMode(.inline)
            .sheetCancelConfirmToolbar(
                language: language,
                confirmLabel: L10n.tr("连接", "Connect", language: language),
                confirmDisabled: address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                onCancel: { dismiss() },
                onConfirm: { submit() }
            )
        }
    }

    private func handlePastedStrings(_ strings: [String]) {
        guard let raw = strings.first?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return }

        if PairingURLParser.parse(raw) != nil {
            onConnectURL(raw)
            dismiss()
            return
        }

        if raw.contains(":") || raw.contains(".") {
            address = raw
        } else {
            token = raw
        }
    }

    private func submit() {
        onConnectManual(address, token, hostName.isEmpty ? nil : hostName)
        dismiss()
    }
}
