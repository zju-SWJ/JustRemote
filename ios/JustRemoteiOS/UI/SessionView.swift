import SwiftUI
import UniformTypeIdentifiers

struct SessionView: View {
    @ObservedObject var client: RemoteClient
    @ObservedObject var hostStore: HostStore

    @StateObject private var zoomController = RemoteCanvasZoomController()
    @StateObject private var voiceDictation = VoiceDictationEngine()
    @State private var hardwarePartiallyOpen = false
    @State private var isNativeKeyboardActive = false
    @State private var keyboardHeight: CGFloat = 0
    @State private var canvasTouchSignal: Int = 0
    @State private var showingControlSheet = false
    @State private var showingDirectFileImporter = false
    @State private var showingDirectBiometricSetup = false
    @State private var didApplyDebugLaunchFlags = false
    @State private var virtualDisplayResizeTask: Task<Void, Never>?
    @State private var lastSyncedViewportAspect: Double?
    @State private var voiceErrorMessage: String?
    @State private var voiceErrorClearTask: Task<Void, Never>?
    @State private var isCommittingVoice: Bool = false
    @AppStorage("com.sunwujie.justremote.ios.unifiedPill.edge.v1")
    private var pillEdgeRaw: String = PillEdgeAnchor.trailing.rawValue

    private var lang: AppLanguage { hostStore.preferences.language }

    /// Strictly physical form-factor driven: iPhone Duo horizontal tabletop half-fold (`UIHingeInteraction`) or automated Simulator flag only.
    private var isHoverActive: Bool {
        client.launchMockHover || hardwarePartiallyOpen
    }

    var body: some View {
        ZStack {
            // Native iOS 27.1+ iPhone Duo tabletop/laptop hinge observer (horizontal crease ONLY, zero-touch passthrough)
            HingePostureObserver { isTabletopHover, _ in
                if hardwarePartiallyOpen != isTabletopHover {
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) {
                        hardwarePartiallyOpen = isTabletopHover
                        if isTabletopHover {
                            isNativeKeyboardActive = false
                        }
                    }
                    HapticFeedback.selection()
                }
            }
            .ignoresSafeArea(.all)
            .allowsHitTesting(false)

            // Hidden zero-interference native iOS keyboard host (Apple IME, WeChat/Sogou streaming Voice ASR + 42pt Mac accessory bar)
            NativeKeyboardInputView(
                client: client,
                isActive: $isNativeKeyboardActive,
                hasBiometricPassword: {
                    _ = hostStore.biometricPasswordRevision
                    return client.hasBiometricPasswordForActiveHost
                }(),
                suppressAccessoryBar: isHoverActive,
                resetShadowSignal: canvasTouchSignal,
                language: lang
            )
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)

            // Main layout: SINGLE persistent RemoteCanvasContainer (never torn down across iPhone Duo fold/unfold!)
            GeometryReader { geo in
                let topHeight = isHoverActive ? geo.size.height * 0.5 : geo.size.height

                VStack(spacing: 0) {
                    ZStack {
                        RemoteCanvasContainer(
                            client: client,
                            hostStore: hostStore,
                            zoomController: zoomController,
                            isHoverMode: isHoverActive,
                            keyboardOcclusionHeight: isHoverActive ? 0 : keyboardHeight,
                            allowHardwareKeyboardFocus: !isNativeKeyboardActive
                                && !showingControlSheet
                                && !showingDirectBiometricSetup,
                            onCanvasInteraction: {
                                canvasTouchSignal &+= 1
                            },
                            onToggleKeyboard: {
                                if isHoverActive {
                                    hostStore.preferences.hoverKeyboardCollapsed.toggle()
                                } else {
                                    isNativeKeyboardActive.toggle()
                                }
                            }
                        )

                        // Calm Apple-native lock card when Mac reports a live lock screen (auto-dismisses on unlock)
                        if client.connectionState.isConnected
                            && client.isMacScreenLocked
                            && !client.isAdaptingDisplay
                            && !client.isPiPActive
                            && !isNativeKeyboardActive {
                            macScreenLockedOverlay
                                .transition(.opacity)
                        }

                        // Apple-native frosted glass veil during initial display match & rotation/fold layout adaptation (zero flicker!)
                        if client.connectionState.isConnected && client.isAdaptingDisplay && !client.isPiPActive {
                            displayAdaptationVeil
                                .transition(.opacity)
                        }

                        // Keep transient HUDs, Voice Bar, Lock Input & Zoom Reset strictly inside the active Mac display area
                        // so they NEVER cover or hijack touches on iPhone Duo's bottom Force Touch Trackpad in Half-Fold.
                        transientOverlays
                            .allowsHitTesting(
                                client.privacyOverrideAlert
                                || client.pendingMacFileOffer != nil
                                || voiceDictation.isListening
                                || zoomController.isZoomed
                                || client.isObserveOnly
                            )
                    }
                    .frame(width: geo.size.width, height: topHeight)
                    .animation(.easeOut(duration: 0.22), value: client.isAdaptingDisplay)
                    .animation(.easeOut(duration: 0.2), value: client.isMacScreenLocked)

                    if isHoverActive {
                        // Bottom Half: Authentic MacBook Deck with integrated Status + Text + Voice + Keyboard + More in hinge strip
                        HoverMacBookDeck(
                            client: client,
                            hostStore: hostStore,
                            isVoiceListening: voiceDictation.isListening,
                            isSystemKeyboardActive: isNativeKeyboardActive,
                            onToggleNativeKeyboard: {
                                if isNativeKeyboardActive {
                                    isNativeKeyboardActive = false
                                } else {
                                    if voiceDictation.isListening {
                                        voiceDictation.cancel()
                                    }
                                    isNativeKeyboardActive = true
                                }
                            },
                            onToggleVoiceDictation: {
                                toggleVoiceDictation()
                            },
                            onPasteFromPhone: {
                                handleCapsuleAction(.paste)
                            },
                            onSendFile: {
                                handleCapsuleAction(.sendFile)
                            },
                            onMissionControl: {
                                handleCapsuleAction(.missionControl)
                            },
                            onOpenControlSheet: {
                                showingControlSheet = true
                            }
                        )
                        .frame(width: geo.size.width, height: geo.size.height - topHeight)
                    }
                }
            }
            .ignoresSafeArea(.all)

            // Single Unified Auto-Hiding 2-Layer Liquid Glass Edge Capsule (Full-Screen Mode ONLY; hidden completely in Half-Fold!)
            if !isHoverActive {
                UnifiedFloatingPill(
                    client: client,
                    hostStore: hostStore,
                    isNativeKeyboardActive: $isNativeKeyboardActive,
                    canvasTouchSignal: canvasTouchSignal,
                    keyboardHeight: keyboardHeight,
                    isVoiceListening: voiceDictation.isListening,
                    onExecuteAction: { action in
                        handleCapsuleAction(action)
                    }
                )
            }

            // Connecting / Reconnecting calm frosted overlay (smoothly hands off to `displayAdaptationVeil` with zero black flash)
            if !client.connectionState.isConnected {
                connectionStatusOverlay
                    .transition(.opacity)
            }
        }
        .background(Color.black)
        .ignoresSafeArea(.keyboard)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            applyOptionalVerificationFlags()
            let remoteClient = client
            voiceDictation.onAudioSessionNeedsRestore = { [weak remoteClient] in
                remoteClient?.restoreAudioAfterDictation()
            }
            scheduleAdaptiveVirtualDisplaySync(immediate: true)
        }
        .onChange(of: client.connectionState.isConnected) { _, isConnected in
            if isConnected {
                scheduleAdaptiveVirtualDisplaySync(immediate: true)
            } else if voiceDictation.isListening {
                voiceDictation.cancel()
            }
        }
        .onChange(of: client.isObserveOnly) { _, observing in
            if observing && voiceDictation.isListening {
                voiceDictation.cancel()
            }
        }
        .onChange(of: isNativeKeyboardActive) { _, active in
            if active { client.cancelAllTouchInput() }
            if active && voiceDictation.isListening {
                voiceDictation.cancel()
            }
        }
        .onChange(of: showingControlSheet) { _, showing in
            if showing { dismissActiveInputsForModal() }
        }
        .onChange(of: showingDirectFileImporter) { _, showing in
            if showing { dismissActiveInputsForModal() }
        }
        .onChange(of: showingDirectBiometricSetup) { _, showing in
            if showing { dismissActiveInputsForModal() }
        }
        .onChange(of: zoomController.viewportSize) { _, _ in
            scheduleAdaptiveVirtualDisplaySync(immediate: false)
        }
        .onChange(of: isHoverActive) { _, _ in
            client.cancelAllTouchInput()
            scheduleAdaptiveVirtualDisplaySync(immediate: false)
        }
        .onDisappear {
            virtualDisplayResizeTask?.cancel()
            voiceErrorClearTask?.cancel()
            if voiceDictation.isListening {
                voiceDictation.cancel()
            }
            isNativeKeyboardActive = false
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            if voiceDictation.isListening {
                voiceDictation.cancel()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let endFrame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            let windowHeight: CGFloat = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first(where: { $0.activationState == .foregroundActive })?
                .keyWindow?.bounds.height ?? endFrame.maxY
            let visibleHeight = max(0, windowHeight - endFrame.minY)
            let nextHeight: CGFloat = visibleHeight > 40 ? visibleHeight : 0

            if nextHeight < 10 {
                keyboardHeight = 0
            } else if isNativeKeyboardActive && keyboardHeight > 0 && nextHeight > 60 && abs(nextHeight - keyboardHeight) < 60 {
                // Latch stable keyboard height plateau while typing so IME candidate-bar expand/collapse never jitters the Mac canvas.
                return
            } else {
                keyboardHeight = nextHeight
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardHeight = 0
        }
        .sheet(isPresented: $showingControlSheet) {
            ControlCenterSheet(
                client: client,
                hostStore: hostStore
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .fileImporter(
            isPresented: $showingDirectFileImporter,
            allowedContentTypes: [.item]
        ) { result in
            if case .success(let url) = result {
                Task { @MainActor in
                    await client.sendFileToMac(url: url)
                }
            }
        }
        .sheet(isPresented: $showingDirectBiometricSetup) {
            if let hostID = client.activeHost?.id {
                BiometricPasswordSetupSheet(
                    language: lang,
                    biometricKind: KeychainStore.currentBiometricKind(),
                    hasExistingPassword: client.hasBiometricPasswordForActiveHost,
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
        .sheet(
            isPresented: Binding(
                get: { client.receivedMacFileURL != nil },
                set: { presented in
                    if !presented {
                        client.clearReceivedMacFile()
                    }
                }
            )
        ) {
            if let fileURL = client.receivedMacFileURL {
                MacFileShareSheet(fileURL: fileURL) {
                    client.clearReceivedMacFile()
                }
                .ignoresSafeArea()
            }
        }
    }

    // MARK: - Transient Overlays (Privacy Alert Banner, Telemetry HUD, Permissions, Gesture Badge & Toast)

    private var transientOverlays: some View {
        VStack(spacing: 8) {
            // P0 Security Alert: Mac-local privacy curtain override (visible in BOTH Full-Screen & Half-Fold)
            if client.privacyOverrideAlert {
                privacyOverrideBanner
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            // AirDrop-style Mac -> iPhone on-demand file offer banner (appears only when user copies a file on Mac)
            if let offer = client.pendingMacFileOffer, !client.isMacScreenLocked {
                macFileOfferBanner(offer)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            // Missing Mac permission warning badge (only shown if needed)
            if let perms = client.permissions, !perms.allGranted {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.shield.fill")
                        .foregroundStyle(.orange)
                    Text(perms.accessibility
                         ? L10n.tr("请在 Mac 授权屏幕录制", "Allow Screen Recording on Mac", language: lang)
                         : L10n.tr("请在 Mac 授权辅助功能", "Allow Accessibility on Mac", language: lang))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .adaptiveGlass(in: Capsule())
                .allowsHitTesting(false)
            }

            Spacer()

            // Center-bottom Live Voice Bar (ZERO screen shrink!), gesture badge, toast, file progress, observe-only, or zoom reset
            if voiceDictation.isListening {
                liveVoiceBar
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if let voiceErr = voiceErrorMessage {
                HStack(spacing: 7) {
                    Image(systemName: "mic.slash.fill")
                        .foregroundStyle(.orange)
                        .font(.caption.weight(.semibold))
                    Text(voiceErr)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .adaptiveGlass(in: Capsule())
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if let badge = client.activeGestureBadge {
                HStack(spacing: 6) {
                    Image(systemName: "hand.point.up.left.fill")
                        .font(.caption.weight(.semibold))
                    Text(badge)
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .adaptiveGlass(in: Capsule())
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if let toast = client.lastToast {
                HStack(spacing: 7) {
                    Image(systemName: toastIcon(for: toast.kind))
                        .foregroundStyle(toastColor(for: toast.kind))
                        .font(.caption.weight(.semibold))
                    Text(toast.message)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .adaptiveGlass(in: Capsule())
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if let progress = client.incomingFileProgress {
                HStack(spacing: 8) {
                    ProgressView(value: progress)
                        .progressViewStyle(.circular)
                        .controlSize(.mini)
                    Text(L10n.tr("正在获取文件…", "Fetching File…", language: lang))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .adaptiveGlass(in: Capsule())
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if let progress = client.fileTransferProgress {
                HStack(spacing: 8) {
                    ProgressView(value: progress)
                        .progressViewStyle(.circular)
                        .controlSize(.mini)
                    Text(L10n.tr("正在发送文件…", "Sending File…", language: lang))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .adaptiveGlass(in: Capsule())
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if client.isObserveOnly {
                Button {
                    HapticFeedback.selection()
                    client.isObserveOnly = false
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "lock.fill")
                            .font(.caption.weight(.semibold))
                        Text(L10n.tr("已锁定输入 · 轻点恢复", "Input Locked · Tap to Resume", language: lang))
                            .font(.footnote.weight(.medium))
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .adaptiveGlass(in: Capsule(), interactive: true)
                }
                .buttonStyle(.plain)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if zoomController.isZoomed {
                Button {
                    HapticFeedback.selection()
                    zoomController.resetZoom()
                } label: {
                    HStack(spacing: 5) {
                        Text(verbatim: String(format: "%.1f×", zoomController.zoomScale))
                            .font(.caption.weight(.semibold).monospacedDigit())
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 10.5, weight: .bold))
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .adaptiveGlass(in: Capsule(), interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("重置缩放", "Reset Zoom", language: lang))
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 12)
        .padding(.top, (!isHoverActive && pillEdgeRaw == PillEdgeAnchor.top.rawValue) ? 62 : 10)
        .padding(.bottom, isHoverActive ? 12 : max(keyboardHeight + 12, 18))
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: client.privacyOverrideAlert)
        .animation(.easeOut(duration: 0.18), value: client.activeGestureBadge)
        .animation(.easeOut(duration: 0.2), value: client.lastToast)
        .animation(.easeOut(duration: 0.2), value: client.isObserveOnly)
        .animation(.easeOut(duration: 0.2), value: client.fileTransferProgress != nil)
        .animation(.easeOut(duration: 0.2), value: client.incomingFileProgress != nil)
        .animation(.snappy(duration: 0.24), value: client.pendingMacFileOffer?.id)
        .animation(.easeOut(duration: 0.2), value: zoomController.isZoomed)
        .animation(.snappy(duration: 0.22), value: voiceDictation.isListening)
        .animation(.easeOut(duration: 0.2), value: voiceErrorMessage)
    }

    // MARK: - Floating Zero-Shrink Live Voice-to-Text Bar

    private var liveVoiceBar: some View {
        let trimmed = voiceDictation.liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        let levelScale = 1.0 + CGFloat(min(max(voiceDictation.audioLevel, 0), 1)) * 0.75

        return HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(Color.red.opacity(0.24))
                    .frame(width: 14, height: 14)
                    .scaleEffect(levelScale)
                    .animation(.easeOut(duration: 0.1), value: voiceDictation.audioLevel)
                Circle()
                    .fill(Color.red)
                    .frame(width: 8, height: 8)
            }
            .frame(width: 20, height: 20)

            if trimmed.isEmpty {
                Text(L10n.tr("正在聆听…", "Listening…", language: lang))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: 260, alignment: .leading)
            } else {
                ViewThatFits(in: .vertical) {
                    Text(trimmed)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 260, alignment: .leading)

                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(trimmed)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Color.clear
                                    .frame(height: 1)
                                    .id("voiceTranscriptBottom")
                            }
                        }
                        .defaultScrollAnchor(.bottom)
                        .frame(height: 44)
                        .onAppear {
                            proxy.scrollTo("voiceTranscriptBottom", anchor: .bottom)
                        }
                        .onChange(of: trimmed) { _, _ in
                            proxy.scrollTo("voiceTranscriptBottom", anchor: .bottom)
                        }
                    }
                    .frame(maxWidth: 260, alignment: .leading)
                }
                .frame(maxHeight: 46)
            }

            Button {
                HapticFeedback.selection()
                voiceDictation.cancel()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 20))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isCommittingVoice)
            .layoutPriority(1)
            .accessibilityLabel(L10n.tr("取消语音输入", "Cancel Voice Input", language: lang))

            Button {
                commitVoiceDictation(submit: false)
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "text.insert")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text(L10n.tr("填入", "Insert", language: lang))
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize()
                }
                .foregroundStyle(trimmed.isEmpty ? Color.secondary.opacity(0.45) : Color.primary)
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(Color.primary.opacity(trimmed.isEmpty ? 0.05 : 0.10), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(trimmed.isEmpty || isCommittingVoice)
            .layoutPriority(1)
            .accessibilityLabel(L10n.tr("填入语音文字", "Insert Voice Text", language: lang))

            Button {
                commitVoiceDictation(submit: true)
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 24))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(trimmed.isEmpty ? Color.secondary.opacity(0.45) : Color.accentColor)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(trimmed.isEmpty || isCommittingVoice)
            .layoutPriority(1)
            .accessibilityLabel(L10n.tr("发送并回车", "Send & Return", language: lang))
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .adaptiveGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous), interactive: true)
    }

    private func handleCapsuleAction(_ action: CapsuleActionID) {
        switch action {
        case .voice:
            toggleVoiceDictation()

        case .keyboard:
            HapticFeedback.light()
            if isNativeKeyboardActive {
                isNativeKeyboardActive = false
            } else {
                if voiceDictation.isListening {
                    voiceDictation.cancel()
                }
                isNativeKeyboardActive = true
            }

        case .paste:
            HapticFeedback.light()
            let pb = UIPasteboard.general
            if pb.hasImages {
                if let rawData = pb.data(forPasteboardType: UTType.png.identifier)
                    ?? pb.data(forPasteboardType: UTType.jpeg.identifier)
                    ?? pb.data(forPasteboardType: UTType.heic.identifier)
                    ?? pb.data(forPasteboardType: UTType.image.identifier),
                   !rawData.isEmpty {
                    client.pasteImageToMac(rawData)
                } else if let image = pb.image {
                    let remoteClient = client
                    DispatchQueue.global(qos: .userInitiated).async {
                        guard let pngData = image.pngData(), !pngData.isEmpty else { return }
                        Task { @MainActor in
                            remoteClient.pasteImageToMac(pngData)
                        }
                    }
                }
            } else if pb.hasStrings, let text = pb.string, !text.isEmpty {
                client.pasteClipboardToMac(text)
            } else if pb.hasURLs, let urlString = pb.url?.absoluteString, !urlString.isEmpty {
                client.pasteClipboardToMac(urlString)
            } else {
                showVoiceError(L10n.tr("剪贴板为空", "Clipboard is empty", language: lang))
            }

        case .audio:
            HapticFeedback.selection()
            client.toggleAudioMute()

        case .settings:
            HapticFeedback.light()
            showingControlSheet = true

        case .disconnect:
            HapticFeedback.medium()
            client.disconnect()

        case .lockInput:
            HapticFeedback.selection()
            client.isObserveOnly.toggle()

        case .privacy:
            HapticFeedback.selection()
            client.setPrivacyMode(enabled: !client.privacyModeEnabled)

        case .pip:
            HapticFeedback.light()
            zoomController.togglePictureInPicture()

        case .sendFile:
            HapticFeedback.light()
            showingDirectFileImporter = true

        case .unlockMac:
            HapticFeedback.light()
            _ = hostStore.biometricPasswordRevision
            if client.hasBiometricPasswordForActiveHost {
                Task { @MainActor in
                    await client.sendBiometricPassword(submit: false)
                }
            } else if client.activeHost != nil {
                showingDirectBiometricSetup = true
            }

        case .missionControl:
            HapticFeedback.light()
            client.sendAction(.missionControl)

        case .showDesktop:
            HapticFeedback.light()
            client.sendAction(.showDesktop)

        case .shortcut(let shortcutID):
            guard let item = hostStore.preferences.resolveCapsuleShortcut(id: shortcutID) else { return }
            HapticFeedback.light()
            switch item.kind {
            case .hostAction(let hostAction):
                client.sendAction(hostAction)
            case .shortcut(let key, let code, let modifiers):
                client.sendKeyCombo(key: key, code: code, modifiers: modifiers)
            case .promptComposer:
                isNativeKeyboardActive = true
            }
        }
    }

    private func dismissActiveInputsForModal() {
        client.cancelAllTouchInput()
        if isNativeKeyboardActive {
            isNativeKeyboardActive = false
        }
        if voiceDictation.isListening {
            voiceDictation.cancel()
        }
    }

    private func toggleVoiceDictation() {
        if voiceDictation.isListening {
            commitVoiceDictation(submit: false)
            return
        }
        guard client.connectionState.isConnected, !client.isObserveOnly, !isCommittingVoice else { return }
        isNativeKeyboardActive = false
        voiceErrorMessage = nil
        HapticFeedback.light()
        voiceDictation.start(language: lang) { message in
            showVoiceError(message)
        }
    }

    private func commitVoiceDictation(submit: Bool) {
        guard !isCommittingVoice else { return }
        isCommittingVoice = true
        Task { @MainActor in
            defer { isCommittingVoice = false }
            let text = await voiceDictation.finishAndCommit()
            if !text.isEmpty {
                HapticFeedback.trigger(.success)
                client.sendText(text, submit: submit)
            } else {
                HapticFeedback.selection()
            }
        }
    }

    private func showVoiceError(_ message: String) {
        voiceErrorMessage = message
        voiceErrorClearTask?.cancel()
        voiceErrorClearTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.0))
            guard !Task.isCancelled else { return }
            voiceErrorMessage = nil
        }
    }

    private func macFileOfferBanner(_ offer: ClipboardFileOfferMessage) -> some View {
        let sizeLabel = ByteCountFormatter.string(fromByteCount: Int64(offer.totalBytes), countStyle: .file)

        return HStack(spacing: 10) {
            Image(systemName: "doc.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 1) {
                Text(offer.fileName)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(sizeLabel)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: 170, alignment: .leading)

            Button {
                dismissActiveInputsForModal()
                client.fetchPendingMacFile()
            } label: {
                Text(L10n.tr("获取", "Get", language: lang))
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
            .layoutPriority(1)

            Button {
                HapticFeedback.selection()
                client.dismissMacFileOffer()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .layoutPriority(1)
            .accessibilityLabel(L10n.tr("忽略文件", "Dismiss File Offer", language: lang))
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .adaptiveGlass(in: Capsule(), interactive: true)
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }

    // MARK: - Responsive Mac Local-Override Privacy Alert Banner (1-Row Wide / 2-Row Portrait — Zero Truncation!)

    private var privacyOverrideBanner: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                privacyOverrideHeader
                privacyOverrideActions
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .adaptiveGlass(in: Capsule(), interactive: true)
            .overlay(
                Capsule()
                    .stroke(Color.orange.opacity(0.45), lineWidth: 1.0)
            )

            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    privacyOverrideHeader
                    Spacer(minLength: 4)
                    privacyOverrideDismissButton
                }
                HStack(spacing: 8) {
                    privacyOverrideRelockButton
                    privacyOverrideDisconnectButton
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .adaptiveGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous), interactive: true)
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.orange.opacity(0.45), lineWidth: 1.0)
            )
        }
    }

    private var privacyOverrideHeader: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.open.trianglebadge.exclamationmark.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.orange)

            Text(L10n.tr("Mac 端已手动解除隐私模式", "Privacy unlocked on Mac", language: lang))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var privacyOverrideActions: some View {
        HStack(spacing: 8) {
            privacyOverrideRelockButton
            privacyOverrideDisconnectButton
            privacyOverrideDismissButton
        }
    }

    private var privacyOverrideRelockButton: some View {
        Button(L10n.tr("重新锁定", "Relock", language: lang)) {
            HapticFeedback.light()
            client.setPrivacyMode(enabled: true)
        }
        .buttonStyle(.borderedProminent)
        .tint(.orange)
        .controlSize(.mini)
    }

    private var privacyOverrideDisconnectButton: some View {
        Button(L10n.tr("断开", "Disconnect", language: lang)) {
            HapticFeedback.medium()
            client.disconnect()
        }
        .buttonStyle(.bordered)
        .tint(.red)
        .controlSize(.mini)
    }

    private var privacyOverrideDismissButton: some View {
        Button {
            HapticFeedback.selection()
            client.dismissPrivacyOverrideAlert()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.tr("忽略提醒", "Dismiss Alert", language: lang))
    }

    // MARK: - Single-Layer Material Connecting Overlay, Mac Lock Card & Frosted Display Adaptation Veil

    private var macScreenLockedOverlay: some View {
        let _ = hostStore.biometricPasswordRevision
        let hasBioPassword = client.hasBiometricPasswordForActiveHost
        let bioKind = KeychainStore.currentBiometricKind()

        return VStack(spacing: 14) {
            Image(systemName: "lock.fill")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(.primary)

            Text(L10n.tr("Mac 已锁定", "Mac is Locked", language: lang))
                .font(.headline)
                .foregroundStyle(.primary)

            HStack(spacing: 10) {
                if hasBioPassword {
                    Button {
                        HapticFeedback.light()
                        Task { @MainActor in
                            await client.sendBiometricPassword(submit: true)
                        }
                    } label: {
                        Label(bioKind.unlockTitle(in: lang), systemImage: bioKind.systemImage)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(client.isObserveOnly)
                } else {
                    Button {
                        HapticFeedback.light()
                        showingDirectBiometricSetup = true
                    } label: {
                        Label(L10n.tr("设置生物解锁", "Set Up Biometric Unlock", language: lang), systemImage: bioKind.systemImage)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(client.activeHost == nil)
                }

                Button {
                    HapticFeedback.light()
                    isNativeKeyboardActive = true
                } label: {
                    Label(L10n.tr("键盘输入", "Keyboard", language: lang), systemImage: "keyboard")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(client.isObserveOnly)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 18)
        .adaptiveGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous), interactive: true)
        .shadow(color: .black.opacity(0.24), radius: 18, y: 8)
        .padding(.horizontal, 20)
    }

    private var displayAdaptationVeil: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)

            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text(verbatim: client.adaptingDisplayReason.localizedLabel)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
            }
        }
        .allowsHitTesting(false)
    }

    private var connectionStatusOverlay: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea(.all)

            VStack(spacing: 14) {
                ProgressView()
                    .controlSize(.regular)

                VStack(spacing: 4) {
                    Text(verbatim: client.activeHost?.hostName ?? "Mac")
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(client.connectionState.statusLabel)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Button(L10n.tr("取消", "Cancel", language: lang)) {
                    client.disconnect()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
        }
    }

    private func toastIcon(for kind: ClientToast.Kind) -> String {
        switch kind {
        case .info: return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    private func toastColor(for kind: ClientToast.Kind) -> Color {
        switch kind {
        case .info: return .blue
        case .success: return .green
        case .warning: return .orange
        case .error: return .red
        }
    }

    /// Always-on Adaptive Virtual Display: automatically matches Mac desktop aspect ratio to live iPhone viewport
    /// on connect, rotation, fold/unfold, and Hover toggle — ignoring temporary iOS keyboard height animations & PiP.
    private func scheduleAdaptiveVirtualDisplaySync(immediate: Bool) {
        guard !client.isPiPActive, !isNativeKeyboardActive, keyboardHeight < 10 else { return }
        let size = zoomController.viewportSize
        guard size.width > 50, size.height > 50 else { return }

        let nextAspect = Double(size.width / size.height)
        virtualDisplayResizeTask?.cancel()
        if immediate {
            let target = zoomController.recommendedVirtualDisplayLogicalSize()
            lastSyncedViewportAspect = nextAspect
            client.setVirtualDisplay(enabled: true, width: target.width, height: target.height, scale: 2.0)
            return
        }

        // Immediately raise the frosted layout-adaptation veil BEFORE the debounce when orientation/fold aspect ratio shifts!
        if client.connectionState.isConnected,
           let prev = lastSyncedViewportAspect,
           abs(nextAspect - prev) / max(prev, 0.01) > 0.06 {
            client.beginLayoutAdaptation(expectedAspectRatio: nextAspect)
        }

        virtualDisplayResizeTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, !client.isPiPActive, !isNativeKeyboardActive, keyboardHeight < 10 else { return }
            let target = zoomController.recommendedVirtualDisplayLogicalSize()
            let liveSize = zoomController.viewportSize
            if liveSize.width > 50, liveSize.height > 50 {
                lastSyncedViewportAspect = Double(liveSize.width / liveSize.height)
            }
            client.setVirtualDisplay(enabled: true, width: target.width, height: target.height, scale: 2.0)
        }
    }

    private func applyOptionalVerificationFlags() {
        guard !didApplyDebugLaunchFlags else { return }
        didApplyDebugLaunchFlags = true
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-JRShowTools") {
            showingControlSheet = true
        }
    }
}

// MARK: - Native iOS Share / Save Sheet for Files Fetched from Mac

private struct MacFileShareSheet: UIViewControllerRepresentable {
    let fileURL: URL
    let onComplete: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in
            onComplete()
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
