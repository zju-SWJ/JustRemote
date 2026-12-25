import SwiftUI
import UniformTypeIdentifiers

enum MacInputFocusPolicy {
    static let manualDismissCooldownSeconds: CFTimeInterval = 1.2

    struct Context {
        var isConnected: Bool = true
        var preferenceEnabled: Bool = true
        var isHoverActive: Bool = false
        var isScreenLocked: Bool = false
        var isObserveOnly: Bool = false
        var isPiPActive: Bool = false
        var hasModalPresented: Bool = false
        var isKeyboardActive: Bool = false
        var hasBiometricPassword: Bool = false
        var dismissedForCurrentSecureCycle: Bool = false
        var lastManualDismissAt: CFAbsoluteTime? = nil
        var now: CFAbsoluteTime = 100
        var cooldownSeconds: CFTimeInterval = manualDismissCooldownSeconds
    }

    static func shouldAutoShowKeyboard(focus: MacInputFocusState, context: Context) -> Bool {
        guard focus.sequence > 0, focus.trigger == "click",
              context.preferenceEnabled, !context.isHoverActive, !context.isScreenLocked,
              !context.isObserveOnly, !context.isPiPActive, !context.hasModalPresented,
              !context.isKeyboardActive, focus.editable,
              (!focus.secure || !context.hasBiometricPassword) else { return false }
        if let dismissedAt = context.lastManualDismissAt, (context.now - dismissedAt) < context.cooldownSeconds {
            return false
        }
        return true
    }

    static func shouldShowSecurePasswordPill(focus: MacInputFocusState, context: Context) -> Bool {
        context.isConnected && focus.secure && !context.isScreenLocked
            && context.hasBiometricPassword && !context.isObserveOnly
            && !context.isPiPActive && !context.isKeyboardActive
            && !context.dismissedForCurrentSecureCycle
    }
}

struct SessionView: View {
    @ObservedObject var client: RemoteClient
    @ObservedObject var hostStore: HostStore

    @StateObject private var zoomController = RemoteCanvasZoomController()
    @StateObject private var voiceDictation = VoiceDictationEngine()
    @StateObject private var phoneMicStreamer = PhoneMicStreamer()
    @State private var hardwarePartiallyOpen = false
    @State private var isNativeKeyboardActive = false
    @State private var keyboardHeight: CGFloat = 0
    @State private var composerBarHeight: CGFloat = 48
    @State private var topSafeArea: CGFloat = 0
    @State private var canvasTouchSignal: Int = 0
    @State private var showingControlSheet = false
    @State private var showingConnectionStatusSheet = false
    @State private var showingDirectFileImporter = false
    @State private var showingDirectBiometricSetup = false
    @State private var didApplyDebugLaunchFlags = false
    @State private var didApplyPersistedViewModeForConnection = false
    @State private var virtualDisplayResizeTask: Task<Void, Never>?
    @State private var lastSyncedViewportAspect: Double?
    @State private var voiceErrorMessage: String?
    @State private var voiceErrorClearTask: Task<Void, Never>?
    @State private var isCommittingVoice = false
    @State private var voiceBarAwaitingReturn = false
    @State private var voiceReturnAutoHideTask: Task<Void, Never>?
    @State private var lastManualKeyboardDismissAt: CFAbsoluteTime?
    @State private var securePasswordPillDismissed = false
    @State private var wantsPhoneMicActive = false
    @AppStorage("com.sunwujie.justremote.ios.unifiedPill.slot.v2")
    private var pillSlotRaw: String = PillSnapSlot.centerTrailing.rawValue

    private var lang: AppLanguage { hostStore.preferences.language }
    private var isPillDockedAtTop: Bool { (PillSnapSlot(rawValue: pillSlotRaw) ?? .centerTrailing).edgeAnchor == .top }
    private var hasBiometricPasswordForActiveHost: Bool { client.hasBiometricPasswordForActiveHost }
    private var isVoiceBarVisible: Bool { voiceDictation.isListening || voiceBarAwaitingReturn }
    private var isHoverActive: Bool { client.launchMockHover || hardwarePartiallyOpen }
    private var shouldShowRemoteCursor: Bool { isHoverActive || hostStore.preferences.touchInputMode != .direct }

    private var hasModalPresented: Bool {
        showingControlSheet || showingConnectionStatusSheet || showingDirectFileImporter
            || showingDirectBiometricSetup || client.receivedMacFileURL != nil
    }

    private func focusPolicyContext(now: CFAbsoluteTime = 0) -> MacInputFocusPolicy.Context {
        MacInputFocusPolicy.Context(
            isConnected: client.connectionState.isConnected,
            preferenceEnabled: hostStore.preferences.autoShowKeyboardOnTextFocus,
            isHoverActive: isHoverActive,
            isScreenLocked: client.isMacScreenLocked,
            isObserveOnly: client.isObserveOnly,
            isPiPActive: client.isPiPActive,
            hasModalPresented: hasModalPresented,
            isKeyboardActive: isNativeKeyboardActive,
            hasBiometricPassword: hasBiometricPasswordForActiveHost,
            dismissedForCurrentSecureCycle: securePasswordPillDismissed,
            lastManualDismissAt: lastManualKeyboardDismissAt,
            now: now
        )
    }

    private var shouldShowSecurePasswordPill: Bool {
        MacInputFocusPolicy.shouldShowSecurePasswordPill(focus: client.macInputFocus, context: focusPolicyContext())
    }

    private var totalKeyboardOcclusionHeight: CGFloat {
        isNativeKeyboardActive ? keyboardHeight + max(composerBarHeight, 48) + 6 : 0
    }

    /// Full-bleed bottom offset directly above the software keyboard (ignores container safe area).
    static func composerBottomPadding(keyboardHeight: CGFloat) -> CGFloat {
        keyboardHeight > 10 ? keyboardHeight + 4 : JustUI.compactGap
    }

    static func shouldAutoRestorePhoneMic(
        wantsPhoneMicActive: Bool,
        isConnected: Bool,
        isObserveOnly: Bool,
        isMicDriverInstalled: Bool,
        isPhoneMicEnabled: Bool,
        isStreaming: Bool,
        isVoiceDictationListening: Bool
    ) -> Bool {
        wantsPhoneMicActive && isConnected && !isObserveOnly && isMicDriverInstalled
            && !isVoiceDictationListening && (!isPhoneMicEnabled || !isStreaming)
    }

    private var canAutoApplyPersistedViewMode: Bool {
        client.connectionState.isConnected && client.hasCompletedInitialDisplaySync
            && !client.isAdaptingDisplay && !client.isObserveOnly
            && !client.isMacScreenLocked && !client.isPiPActive
            && client.hello?.capabilities?.features.contains("windowFocusMode") == true
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea(.all)

            ZStack {
                HingePostureObserver { isTabletopHover in
                    withAnimation(.spring) {
                        hardwarePartiallyOpen = isTabletopHover
                        if isTabletopHover { isNativeKeyboardActive = false }
                    }
                    HapticFeedback.selection()
                }
                .ignoresSafeArea(.all)
                .allowsHitTesting(false)

                GeometryReader { geo in
                    let topHeight = isHoverActive ? geo.size.height * 0.5 : geo.size.height
                    VStack(spacing: 0) {
                        ZStack {
                            RemoteCanvasContainer(
                                client: client, hostStore: hostStore, zoomController: zoomController,
                                isHoverMode: isHoverActive,
                                keyboardOcclusionHeight: isHoverActive ? 0 : totalKeyboardOcclusionHeight,
                                allowHardwareKeyboardFocus: !isNativeKeyboardActive && !hasModalPresented,
                                onCanvasInteraction: { canvasTouchSignal &+= 1 },
                                onToggleKeyboard: {
                                    if isHoverActive { hostStore.preferences.hoverKeyboardCollapsed.toggle() }
                                    else { toggleNativeKeyboard() }
                                }
                            )

                            if client.connectionState.isConnected && client.isMacScreenLocked
                                && !client.isAdaptingDisplay && !client.isPiPActive && !isNativeKeyboardActive {
                                macScreenLockedOverlay.transition(.opacity)
                            }
                            if client.connectionState.isConnected && client.isAdaptingDisplay && !client.isPiPActive {
                                displayAdaptationVeil.transition(.opacity)
                            }
                            transientOverlays.allowsHitTesting(
                                client.privacyOverrideAlert || client.pendingMacFileOffer != nil
                                    || shouldShowSecurePasswordPill || isVoiceBarVisible
                                    || zoomController.isZoomed || client.isObserveOnly
                            )
                        }
                        .frame(width: geo.size.width, height: topHeight)
                        .animation(client.isAdaptingDisplay ? nil : .easeOut, value: client.isAdaptingDisplay)
                        .animation(.easeOut, value: client.isMacScreenLocked)

                        if isHoverActive {
                            HoverMacBookDeck(
                                client: client, hostStore: hostStore,
                                isVoiceListening: voiceDictation.isListening,
                                isSystemKeyboardActive: isNativeKeyboardActive,
                                onExecuteAction: handleCapsuleAction
                            )
                            .frame(width: geo.size.width, height: geo.size.height - topHeight)
                        }
                    }
                }
                .ignoresSafeArea(.all)

                if !isHoverActive {
                    UnifiedFloatingPill(
                        client: client, hostStore: hostStore,
                        isNativeKeyboardActive: $isNativeKeyboardActive,
                        canvasTouchSignal: canvasTouchSignal,
                        keyboardHeight: totalKeyboardOcclusionHeight,
                        topSafeArea: topSafeArea,
                        isVoiceListening: voiceDictation.isListening,
                        onExecuteAction: handleCapsuleAction
                    )
                }
                if !client.connectionState.isConnected {
                    connectionStatusOverlay.transition(.opacity)
                }
            }
            .overlay(alignment: .bottom) {
                if isNativeKeyboardActive {
                    KeyboardDraftComposerBar(
                        client: client, isActive: $isNativeKeyboardActive,
                        hasBiometricPassword: hasBiometricPasswordForActiveHost,
                        language: lang,
                        onManualDismiss: { lastManualKeyboardDismissAt = CFAbsoluteTimeGetCurrent() }
                    )
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                        if h > 10 { composerBarHeight = h }
                    }
                    .padding(.horizontal, JustUI.compactGap)
                    .padding(.bottom, Self.composerBottomPadding(keyboardHeight: keyboardHeight))
                    .animation(.snappy, value: keyboardHeight)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .ignoresSafeArea(.all)
        }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { top in
            if abs(topSafeArea - top) > 0.5 { topSafeArea = top }
        }
        .ignoresSafeArea(.keyboard)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear(perform: handleAppear)
        .onDisappear(perform: handleDisappear)
        .onChange(of: client.connectionState.isConnected) { _, isConnected in
            if isConnected {
                scheduleAdaptiveVirtualDisplaySync(immediate: true)
                applyPersistedViewModeIfNeeded()
                client.setCursorVisible(shouldShowRemoteCursor)
                restorePhoneMicIfNeeded()
            } else {
                didApplyPersistedViewModeForConnection = false
                securePasswordPillDismissed = false
                lastManualKeyboardDismissAt = nil
                isNativeKeyboardActive = false
                dismissVoiceReturnPrompt()
                if !client.isMaintainingConnection { wantsPhoneMicActive = false }
                stopPhoneMic(notifyMac: false)
                if voiceDictation.isListening { voiceDictation.cancel() }
            }
        }
        .onChange(of: client.helloEpoch) { _, _ in
            guard client.connectionState.isConnected else { return }
            didApplyPersistedViewModeForConnection = false
            applyPersistedViewModeIfNeeded()
            client.setCursorVisible(shouldShowRemoteCursor)
            restorePhoneMicIfNeeded()
        }
        .onChange(of: client.isPhoneMicEnabled) { _, enabled in
            if !enabled && phoneMicStreamer.isStreaming { phoneMicStreamer.stop(restoreAudioSession: true) }
        }
        .onChange(of: client.macInputFocus) { _, focus in
            if !focus.secure { securePasswordPillDismissed = false }
            if MacInputFocusPolicy.shouldAutoShowKeyboard(focus: focus, context: focusPolicyContext(now: CFAbsoluteTimeGetCurrent())) {
                dismissVoiceReturnPrompt()
                if voiceDictation.isListening { voiceDictation.cancel() }
                isNativeKeyboardActive = true
            }
        }
        .onChange(of: canAutoApplyPersistedViewMode) { _, ready in if ready { applyPersistedViewModeIfNeeded() } }
        .onChange(of: canvasTouchSignal) { _, _ in dismissVoiceReturnPrompt() }
        .onChange(of: client.isObserveOnly) { _, observing in
            guard observing else { return }
            isNativeKeyboardActive = false
            dismissVoiceReturnPrompt()
            wantsPhoneMicActive = false
            stopPhoneMic(notifyMac: true)
            if voiceDictation.isListening { voiceDictation.cancel() }
        }
        .onChange(of: isNativeKeyboardActive) { _, active in
            client.logDiagnostic("keyboard", active ? "open" : "close")
            if active {
                client.cancelAllTouchInput()
                dismissVoiceReturnPrompt()
                if voiceDictation.isListening { voiceDictation.cancel() }
            } else {
                scheduleAdaptiveVirtualDisplaySync(immediate: false)
            }
        }
        .onChange(of: keyboardHeight) { _, h in if h < 10 && !isNativeKeyboardActive { scheduleAdaptiveVirtualDisplaySync(immediate: false) } }
        .onChange(of: client.isPiPActive) { _, active in if !active { scheduleAdaptiveVirtualDisplaySync(immediate: false) } }
        .onChange(of: hasModalPresented) { _, showing in if showing { dismissActiveInputsForModal(cancelVoice: showingDirectBiometricSetup) } }
        .onChange(of: zoomController.viewportSize) { _, _ in scheduleAdaptiveVirtualDisplaySync(immediate: false) }
        .onChange(of: isHoverActive) { _, _ in
            client.cancelAllTouchInput()
            scheduleAdaptiveVirtualDisplaySync(immediate: false)
            client.setCursorVisible(shouldShowRemoteCursor)
        }
        .onChange(of: hostStore.preferences.touchInputMode) { _, _ in client.setCursorVisible(shouldShowRemoteCursor) }
        .onChange(of: hostStore.preferences.displayScaleFactor) { _, _ in scheduleAdaptiveVirtualDisplaySync(immediate: false) }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            dismissVoiceReturnPrompt()
            if voiceDictation.isListening { voiceDictation.cancel() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            phoneMicStreamer.resumeIfPausedForInterruption()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification), perform: handleKeyboardFrameNotification)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardHeight = 0 }
        .sheet(isPresented: $showingControlSheet) {
            ControlCenterSheet(client: client, hostStore: hostStore, zoomController: zoomController)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingConnectionStatusSheet) {
            NavigationStack { ConnectionStatusView(client: client, language: lang, showCloseButton: true) }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .fileImporter(isPresented: $showingDirectFileImporter, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result { Task { @MainActor in await client.sendFileToMac(url: url) } }
        }
        .biometricPasswordSheet(isPresented: $showingDirectBiometricSetup, hostID: client.activeHost?.id, hostStore: hostStore, language: lang)
        .sheet(isPresented: Binding(get: { client.receivedMacFileURL != nil }, set: { if !$0 { client.clearReceivedMacFile() } })) {
            if let fileURL = client.receivedMacFileURL {
                ActivityShareSheet(items: [fileURL]) { client.clearReceivedMacFile() }.ignoresSafeArea()
            }
        }
    }

    private func handleAppear() {
        applyOptionalVerificationFlags()
        let rc = client
        let suspend: () -> Void = { [weak rc] in rc?.suspendAudioForDictation() }
        let restore: () -> Void = { [weak rc] in rc?.restoreAudioAfterDictation() }
        voiceDictation.onAudioSessionWillActivate = suspend
        voiceDictation.onAudioSessionNeedsRestore = restore
        phoneMicStreamer.onAudioSessionWillActivate = suspend
        phoneMicStreamer.onAudioSessionNeedsRestore = restore
        phoneMicStreamer.onInterrupted = { [weak rc] in
            wantsPhoneMicActive = false
            rc?.setPhoneMicEnabled(false)
        }
        phoneMicStreamer.onDiagnostic = { [weak rc] msg in rc?.logDiagnostic("mic", msg) }
        scheduleAdaptiveVirtualDisplaySync(immediate: true)
        applyPersistedViewModeIfNeeded()
    }

    private func handleDisappear() {
        virtualDisplayResizeTask?.cancel()
        voiceErrorClearTask?.cancel()
        dismissVoiceReturnPrompt()
        didApplyPersistedViewModeForConnection = false
        securePasswordPillDismissed = false
        lastManualKeyboardDismissAt = nil
        wantsPhoneMicActive = false
        stopPhoneMic(notifyMac: true)
        if voiceDictation.isListening { voiceDictation.cancel() }
        isNativeKeyboardActive = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func handleKeyboardFrameNotification(_ note: Notification) {
        guard let endFrame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let window = scenes.first(where: { $0.activationState == .foregroundActive })?.keyWindow
            ?? scenes.compactMap(\.keyWindow).first else { return }
        let visibleHeight = max(0, window.bounds.maxY - window.convert(endFrame, from: nil).minY)
        let nextHeight: CGFloat = visibleHeight > 40 ? visibleHeight : 0
        keyboardHeight = nextHeight < 10 ? 0 : nextHeight
    }

    // MARK: - Transient Overlays

    private var transientOverlays: some View {
        VStack(spacing: 8) {
            if client.privacyOverrideAlert {
                privacyOverrideBanner.transition(.opacity.combined(with: .move(edge: .top)))
            }
            if let offer = client.pendingMacFileOffer, !client.isMacScreenLocked {
                macFileOfferBanner(offer).transition(.opacity.combined(with: .move(edge: .top)))
            }
            if shouldShowSecurePasswordPill {
                securePasswordFillBanner.transition(.opacity.combined(with: .move(edge: .top)))
            }
            if let perms = client.permissions, !perms.allGranted {
                GlassStatusPill(
                    systemImage: "exclamationmark.shield.fill", iconColor: .orange,
                    text: perms.accessibility
                        ? L10n.tr("请在 Mac 授权屏幕录制", "Allow Screen Recording on Mac", language: lang)
                        : L10n.tr("请在 Mac 授权辅助功能", "Allow Accessibility on Mac", language: lang),
                    font: .caption.weight(.medium)
                )
                .allowsHitTesting(false)
            }

            Spacer()

            if isVoiceBarVisible {
                liveVoiceBar.transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if let voiceErr = voiceErrorMessage {
                GlassStatusPill(systemImage: "mic.slash.fill", iconColor: .orange, text: voiceErr)
                    .allowsHitTesting(false).transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if let badge = client.activeGestureBadge {
                GlassStatusPill(systemImage: "hand.point.up.left.fill", iconColor: .primary, text: badge, font: .subheadline.weight(.semibold))
                    .allowsHitTesting(false).transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if let toast = client.lastToast {
                GlassStatusPill(systemImage: toast.kind.systemImage, iconColor: toast.kind.tintColor, text: toast.message)
                    .allowsHitTesting(false).transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if let progress = client.incomingFileProgress {
                GlassStatusPill(progress: progress, text: L10n.tr("正在获取文件…", "Fetching File…", language: lang))
                    .allowsHitTesting(false).transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if let progress = client.fileTransferProgress {
                GlassStatusPill(progress: progress, text: L10n.tr("正在发送文件…", "Sending File…", language: lang))
                    .allowsHitTesting(false).transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if client.isObserveOnly {
                GlassStatusPill(systemImage: "lock.fill", iconColor: .primary,
                                text: L10n.tr("已锁定输入 · 轻点恢复", "Input Locked · Tap to Resume", language: lang)) {
                    HapticFeedback.selection()
                    client.isObserveOnly = false
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if zoomController.isZoomed {
                GlassStatusPill(trailingSystemImage: "arrow.counterclockwise",
                                text: String(format: "%.1f×", zoomController.zoomScale),
                                font: .caption.weight(.semibold), monospacedDigits: true) {
                    HapticFeedback.selection()
                    zoomController.resetZoom()
                }
                .accessibilityLabel(L10n.tr("重置缩放", "Reset Zoom", language: lang))
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, JustUI.edgeMargin)
        .padding(.top, max(topSafeArea, JustUI.edgeMargin) + ((!isHoverActive && isPillDockedAtTop) ? 52 : 0))
        .padding(.bottom, isHoverActive ? JustUI.edgeMargin : (totalKeyboardOcclusionHeight > 0 ? totalKeyboardOcclusionHeight + JustUI.edgeMargin : JustUI.edgeMargin))
        .animation(.spring, value: client.privacyOverrideAlert)
        .animation(.easeOut, value: client.activeGestureBadge)
        .animation(.easeOut, value: client.lastToast)
        .animation(.easeOut, value: client.isObserveOnly)
        .animation(.easeOut, value: client.fileTransferProgress != nil)
        .animation(.easeOut, value: client.incomingFileProgress != nil)
        .animation(.snappy, value: client.pendingMacFileOffer?.id)
        .animation(.snappy, value: shouldShowSecurePasswordPill)
        .animation(.easeOut, value: zoomController.isZoomed)
        .animation(.snappy, value: isVoiceBarVisible)
        .animation(.easeOut, value: voiceErrorMessage)
    }

    // MARK: - Live Voice Bar

    private var liveVoiceBar: some View {
        let isAwaitingReturn = !voiceDictation.isListening && voiceBarAwaitingReturn
        let trimmed = voiceDictation.liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)

        return InputComposerShell(expandsToFillWidth: false) {
            if isAwaitingReturn {
                Image(systemName: "checkmark.circle.fill").font(.callout.weight(.semibold)).foregroundStyle(.green).frame(width: 24, height: 24)
            } else {
                StatusPulseDot(color: .red, level: voiceDictation.audioLevel, frameSize: 24)
            }
        } content: {
            if isAwaitingReturn || trimmed.isEmpty {
                Text(isAwaitingReturn ? L10n.tr("已填入", "Inserted", language: lang) : L10n.tr("正在聆听…", "Listening…", language: lang))
                    .font(.subheadline.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                    .frame(maxWidth: 260, minHeight: 32, alignment: .leading)
            } else {
                ViewThatFits(in: .vertical) {
                    Text(trimmed).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 260, minHeight: 32, alignment: .leading)

                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(trimmed).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                                Color.clear.frame(height: 1).id("voiceTranscriptBottom")
                            }
                        }
                        .defaultScrollAnchor(.bottom).frame(height: 44)
                        .onAppear { proxy.scrollTo("voiceTranscriptBottom", anchor: .bottom) }
                        .onChange(of: trimmed) { _, _ in proxy.scrollTo("voiceTranscriptBottom", anchor: .bottom) }
                    }
                    .frame(maxWidth: 260, alignment: .leading)
                }
                .frame(minHeight: 32, maxHeight: 46)
            }
        } actions: {
            FloatingCircleIconButton.dismiss(
                accessibilityLabel: isAwaitingReturn
                    ? L10n.tr("关闭", "Dismiss", language: lang)
                    : L10n.tr("取消语音输入", "Cancel Voice Input", language: lang)
            ) {
                HapticFeedback.selection()
                if isAwaitingReturn { dismissVoiceReturnPrompt() } else { voiceDictation.cancel() }
            }
            .disabled(!isAwaitingReturn && isCommittingVoice)

            if isAwaitingReturn {
                FloatingCircleIconButton.secondary(
                    systemImage: "return", foreground: .primary.opacity(0.75),
                    accessibilityLabel: L10n.tr("发送回车", "Send Return", language: lang),
                    action: sendVoiceReturnAndDismiss
                )
            } else if !trimmed.isEmpty {
                FloatingCircleIconButton.secondary(systemImage: "arrow.up", accessibilityLabel: L10n.tr("填入文字", "Insert Text", language: lang)) {
                    commitVoiceDictation(submit: false)
                }
                .disabled(isCommittingVoice)
                FloatingCircleIconButton.primary(systemImage: "return", accessibilityLabel: L10n.tr("填入并发送", "Insert & Send", language: lang)) {
                    commitVoiceDictation(submit: true)
                }
                .disabled(isCommittingVoice)
            } else {
                FloatingCircleIconButton.secondary(systemImage: "arrow.up", foreground: .secondary,
                                                   accessibilityLabel: L10n.tr("填入文字", "Insert Text", language: lang)) {
                    commitVoiceDictation(submit: false)
                }
                .disabled(true)
            }
        }
        .animation(.easeInOut, value: isAwaitingReturn)
        .animation(.easeInOut, value: trimmed.isEmpty)
    }

    // MARK: - Actions

    private func handleCapsuleAction(_ action: CapsuleActionID) {
        switch action {
        case .voice: toggleVoiceDictation()
        case .phoneMic: setPhoneMic(enabled: !(phoneMicStreamer.isStreaming || client.isPhoneMicEnabled))
        case .keyboard: HapticFeedback.light(); toggleNativeKeyboard()
        case .paste: pasteFromIOSClipboard()
        case .audio: HapticFeedback.selection(); client.toggleAudioMute()
        case .connectionStatus: HapticFeedback.light(); showingConnectionStatusSheet = true
        case .settings: HapticFeedback.light(); showingControlSheet = true
        case .disconnect: HapticFeedback.medium(); wantsPhoneMicActive = false; client.disconnect()
        case .lockInput: HapticFeedback.selection(); client.isObserveOnly.toggle()
        case .sendFile: HapticFeedback.light(); showingDirectFileImporter = true
        case .unlockMac:
            HapticFeedback.light()
            if client.hasBiometricPasswordForActiveHost {
                Task { @MainActor in await client.sendBiometricPassword(submit: false) }
            } else if client.activeHost != nil {
                showingDirectBiometricSetup = true
            }
        case .missionControl: HapticFeedback.light(); client.sendAction(.missionControl)
        case .launchpad: HapticFeedback.light(); client.sendAction(.launchpad)
        case .showDesktop: HapticFeedback.light(); client.sendAction(.showDesktop)
        case .touchMode:
            HapticFeedback.selection()
            client.cancelAllTouchInput()
            let next: TouchInputMode = (hostStore.preferences.touchInputMode == .direct) ? .trackpad : .direct
            hostStore.preferences.touchInputMode = next
            client.showGestureBadge(next.modeBadgeText(in: lang))
        case .windowFocusMode:
            guard !client.isObserveOnly else { return }
            HapticFeedback.selection()
            let next: ViewDisplayMode = (client.viewDisplayMode == .windowFocus) ? .fullDesktop : .windowFocus
            hostStore.preferences.viewDisplayMode = next
            didApplyPersistedViewModeForConnection = true
            let size = zoomController.recommendedVirtualDisplayLogicalSize(scaleFactor: hostStore.preferences.displayScaleFactor)
            client.setViewDisplayMode(next, width: size.width, height: size.height)
            client.showGestureBadge(next.modeBadgeText(in: lang))
        case .shortcut(let shortcutID):
            guard let item = hostStore.preferences.resolveCapsuleShortcut(id: shortcutID) else { return }
            HapticFeedback.light()
            if case .shortcut(let key, let code, let modifiers) = item.kind {
                client.sendKeyCombo(key: key, code: code, modifiers: modifiers)
            }
        }
    }

    private func pasteFromIOSClipboard() {
        HapticFeedback.light()
        let pb = UIPasteboard.general
        if pb.hasImages {
            if let raw = [UTType.png, .jpeg, .heic, .image].lazy.compactMap({ pb.data(forPasteboardType: $0.identifier) }).first(where: { !$0.isEmpty }) {
                client.pasteImageToMac(raw)
            } else if let image = pb.image {
                let rc = client
                DispatchQueue.global(qos: .userInitiated).async {
                    guard let png = image.pngData(), !png.isEmpty else { return }
                    Task { @MainActor in rc.pasteImageToMac(png) }
                }
            }
        } else if pb.hasStrings, let text = pb.string, !text.isEmpty {
            client.pasteClipboardToMac(text)
        } else if pb.hasURLs, let urlString = pb.url?.absoluteString, !urlString.isEmpty {
            client.pasteClipboardToMac(urlString)
        } else {
            client.showToast(.info, L10n.tr("剪贴板为空", "Clipboard is empty", language: lang))
        }
    }

    private func toggleNativeKeyboard() {
        if isNativeKeyboardActive {
            lastManualKeyboardDismissAt = CFAbsoluteTimeGetCurrent()
            isNativeKeyboardActive = false
            return
        }
        guard !client.isObserveOnly else { return }
        if voiceDictation.isListening { voiceDictation.cancel() }
        isNativeKeyboardActive = true
    }

    private func dismissActiveInputsForModal(cancelVoice: Bool = true) {
        client.cancelAllTouchInput()
        dismissVoiceReturnPrompt()
        if isNativeKeyboardActive { isNativeKeyboardActive = false }
        if cancelVoice && voiceDictation.isListening { voiceDictation.cancel() }
    }

    private func restorePhoneMicIfNeeded() {
        guard Self.shouldAutoRestorePhoneMic(
            wantsPhoneMicActive: wantsPhoneMicActive, isConnected: client.connectionState.isConnected,
            isObserveOnly: client.isObserveOnly, isMicDriverInstalled: client.isMicDriverInstalled,
            isPhoneMicEnabled: client.isPhoneMicEnabled, isStreaming: phoneMicStreamer.isStreaming,
            isVoiceDictationListening: voiceDictation.isListening
        ) else { return }
        setPhoneMic(enabled: true, showToast: false)
    }

    private func setPhoneMic(enabled: Bool, showToast: Bool = true) {
        if !enabled {
            wantsPhoneMicActive = false
            let wasActive = phoneMicStreamer.isStreaming || client.isPhoneMicEnabled
            stopPhoneMic(notifyMac: true)
            if showToast && wasActive { client.showToast(.info, L10n.tr("手机麦克风已关闭", "Phone Mic Off", language: lang)) }
            return
        }
        guard client.connectionState.isConnected, !client.isObserveOnly else { return }
        guard client.isMicDriverInstalled else { _ = client.setPhoneMicEnabled(true); return }
        dismissVoiceReturnPrompt()
        if voiceDictation.isListening { voiceDictation.cancel() }
        wantsPhoneMicActive = true
        let rc = client, language = lang
        phoneMicStreamer.start(
            language: language,
            onPacket: { [weak rc] in rc?.sendMicAudioFrame($0) },
            onError: { msg in wantsPhoneMicActive = false; if showToast { showVoiceError(msg) } },
            onStarted: {
                if rc.setPhoneMicEnabled(true) {
                    if !rc.isAudioMuted { Task { @MainActor in rc.resumeAudioAfterPhoneMicStart() } }
                    if showToast { rc.showToast(.info, L10n.tr("手机麦克风已开启", "Phone Mic On", language: language)) }
                } else {
                    wantsPhoneMicActive = false
                    phoneMicStreamer.stop(restoreAudioSession: true)
                }
            }
        )
    }

    private func stopPhoneMic(notifyMac: Bool, restoreAudioSession: Bool = true) {
        phoneMicStreamer.stop(restoreAudioSession: restoreAudioSession)
        if notifyMac && client.isPhoneMicEnabled { client.setPhoneMicEnabled(false) }
    }

    private func toggleVoiceDictation() {
        if voiceDictation.isListening { commitVoiceDictation(); return }
        guard client.connectionState.isConnected, !client.isObserveOnly, !isCommittingVoice else { return }
        wantsPhoneMicActive = false
        let suspendedPhoneMic = phoneMicStreamer.isStreaming || client.isPhoneMicEnabled
        if suspendedPhoneMic { stopPhoneMic(notifyMac: true, restoreAudioSession: false) }
        dismissVoiceReturnPrompt()
        isNativeKeyboardActive = false
        voiceErrorMessage = nil
        HapticFeedback.light()
        client.logDiagnostic("voice", "start")
        let rc = client
        voiceDictation.start(language: lang) { msg in
            if suspendedPhoneMic { rc.restoreAudioAfterDictation() }
            showVoiceError(msg)
        }
    }

    private func commitVoiceDictation(submit: Bool = false) {
        guard !isCommittingVoice else { return }
        isCommittingVoice = true
        Task { @MainActor in
            defer { isCommittingVoice = false }
            let text = await voiceDictation.finishAndCommit()
            if !text.isEmpty {
                client.logDiagnostic("voice", "commit len=\(text.count) submit=\(submit)")
                HapticFeedback.trigger(.light)
                client.sendText(text, submit: submit)
                if submit { dismissVoiceReturnPrompt() }
                else if client.connectionState.isConnected && !client.isObserveOnly && !isNativeKeyboardActive {
                    showVoiceReturnPrompt()
                }
            } else {
                client.logDiagnostic("voice", "commit empty")
                HapticFeedback.selection()
                dismissVoiceReturnPrompt()
            }
        }
    }

    private func showVoiceReturnPrompt() {
        voiceReturnAutoHideTask?.cancel()
        voiceBarAwaitingReturn = true
        voiceReturnAutoHideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(4.0))
            if !Task.isCancelled { voiceBarAwaitingReturn = false }
        }
    }

    private func dismissVoiceReturnPrompt() {
        voiceReturnAutoHideTask?.cancel()
        voiceReturnAutoHideTask = nil
        if voiceBarAwaitingReturn { voiceBarAwaitingReturn = false }
    }

    private func sendVoiceReturnAndDismiss() {
        dismissVoiceReturnPrompt()
        guard client.connectionState.isConnected, !client.isObserveOnly else { return }
        client.logDiagnostic("voice", "sendReturn")
        HapticFeedback.light()
        client.sendKeyCombo(key: "Enter", code: "Enter", modifiers: [])
    }

    private func showVoiceError(_ message: String) {
        voiceErrorMessage = message
        voiceErrorClearTask?.cancel()
        voiceErrorClearTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.0))
            if !Task.isCancelled { voiceErrorMessage = nil }
        }
    }

    // MARK: - Banners & Overlays

    private var securePasswordFillBanner: some View {
        HStack(spacing: 8) {
            Button {
                HapticFeedback.light()
                Task { @MainActor in await client.sendBiometricPassword(submit: false) }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: KeychainStore.currentBiometricKind().systemImage).font(.subheadline.weight(.semibold)).foregroundStyle(Color.accentColor)
                    Text(L10n.tr("填入密码", "Fill Password", language: lang)).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                }
                .frame(minHeight: 32).contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            FloatingCircleIconButton.dismiss(accessibilityLabel: L10n.tr("关闭", "Dismiss", language: lang)) {
                HapticFeedback.selection(); securePasswordPillDismissed = true
            }
        }
        .floatingCapsuleBannerChrome()
    }

    private func macFileOfferBanner(_ offer: ClipboardFileOfferMessage) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.fill").font(.subheadline.weight(.semibold)).foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text(offer.fileName).font(.footnote.weight(.semibold)).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
                Text(ByteCountFormatter.string(fromByteCount: Int64(offer.totalBytes), countStyle: .file)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: 170, alignment: .leading)
            HStack(spacing: 4) {
                FloatingCircleIconButton.primary(systemImage: "arrow.down", accessibilityLabel: L10n.tr("获取文件", "Get File", language: lang)) {
                    dismissActiveInputsForModal(cancelVoice: false)
                    client.fetchPendingMacFile()
                }
                FloatingCircleIconButton.dismiss(accessibilityLabel: L10n.tr("忽略文件", "Dismiss File Offer", language: lang)) {
                    HapticFeedback.selection(); client.dismissMacFileOffer()
                }
            }
        }
        .floatingCapsuleBannerChrome()
    }

    private var privacyOverrideBanner: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                privacyOverrideHeader(singleLine: true)
                HStack(spacing: 4) { privacyOverrideRelockButton; privacyOverrideDisconnectButton; privacyOverrideDismissButton }
            }
            .floatingCapsuleBannerChrome()
            .overlay(Capsule().stroke(Color.orange.opacity(0.45), lineWidth: 1.0))

            VStack(spacing: 8) {
                HStack(spacing: 8) { privacyOverrideHeader(singleLine: false); Spacer(minLength: 4); privacyOverrideDismissButton }
                HStack(spacing: 8) { privacyOverrideRelockButton; privacyOverrideDisconnectButton }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .adaptiveGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous), interactive: true)
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.orange.opacity(0.45), lineWidth: 1.0))
        }
    }

    private func privacyOverrideHeader(singleLine: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.open.trianglebadge.exclamationmark.fill").font(.callout.weight(.semibold)).foregroundStyle(.orange)
            Text(L10n.tr("Mac 端已手动解除隐私模式", "Privacy unlocked on Mac", language: lang))
                .font(.footnote.weight(.semibold)).foregroundStyle(.primary)
                .lineLimit(singleLine ? 1 : 2).fixedSize(horizontal: singleLine, vertical: false)
        }
    }

    private var privacyOverrideRelockButton: some View {
        FloatingCircleIconButton(systemImage: "lock.fill", foreground: .white, background: .orange,
                                 accessibilityLabel: L10n.tr("重新锁定", "Relock", language: lang)) {
            HapticFeedback.light(); client.setPrivacyMode(enabled: true)
        }
    }

    private var privacyOverrideDisconnectButton: some View {
        FloatingCircleIconButton(systemImage: "power", foreground: .white, background: .red,
                                 accessibilityLabel: L10n.tr("断开连接", "Disconnect", language: lang)) {
            HapticFeedback.medium(); client.disconnect()
        }
    }

    private var privacyOverrideDismissButton: some View {
        FloatingCircleIconButton.dismiss(accessibilityLabel: L10n.tr("忽略提醒", "Dismiss Alert", language: lang)) {
            HapticFeedback.selection(); client.dismissPrivacyOverrideAlert()
        }
    }

    private var macScreenLockedOverlay: some View {
        let bioKind = KeychainStore.currentBiometricKind()
        return VStack(spacing: 14) {
            Image(systemName: "lock.fill").font(.title2.weight(.semibold)).foregroundStyle(.primary)
            Text(L10n.tr("Mac 已锁定", "Mac is Locked", language: lang)).font(.headline).foregroundStyle(.primary)
            HStack(spacing: JustUI.edgeMargin) {
                if client.hasBiometricPasswordForActiveHost {
                    Button {
                        HapticFeedback.light()
                        Task { @MainActor in await client.sendBiometricPassword(submit: true) }
                    } label: {
                        Image(systemName: bioKind.systemImage).font(.headline).frame(width: JustUI.touchTarget, height: 32)
                    }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                    .accessibilityLabel(bioKind.unlockTitle(in: lang)).disabled(client.isObserveOnly)
                } else {
                    Button { HapticFeedback.light(); showingDirectBiometricSetup = true } label: {
                        Label(bioKind.setupUnlockTitle(in: lang), systemImage: bioKind.systemImage)
                            .font(.subheadline.weight(.semibold)).padding(.horizontal, 6).frame(height: 32)
                    }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).disabled(client.activeHost == nil)
                }
                Button { HapticFeedback.light(); isNativeKeyboardActive = true } label: {
                    Image(systemName: "keyboard").font(.callout.weight(.semibold)).frame(width: JustUI.touchTarget, height: 32)
                }
                .buttonStyle(.bordered).buttonBorderShape(.capsule)
                .accessibilityLabel(L10n.tr("键盘", "Keyboard", language: lang)).disabled(client.isObserveOnly)
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 18)
        .adaptiveGlass(in: RoundedRectangle(cornerRadius: JustUI.cardRadius, style: .continuous), interactive: true)
        .shadow(color: .black.opacity(0.24), radius: 18, y: 8)
        .padding(.horizontal, 20)
    }

    private var displayAdaptationVeil: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(verbatim: client.adaptingDisplayReason.localizedLabel).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
            }
        }
        .allowsHitTesting(false)
    }

    private var connectionStatusOverlay: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).ignoresSafeArea(.all)
            VStack(spacing: 14) {
                ProgressView().controlSize(.regular)
                VStack(spacing: 4) {
                    Text(verbatim: client.activeHost?.hostName ?? "Mac").font(.headline).foregroundStyle(.primary)
                    Text(client.connectionState.statusLabel).font(.subheadline).foregroundStyle(.secondary)
                }
                Button { client.disconnect() } label: {
                    Image(systemName: "xmark").font(.subheadline.weight(.semibold)).frame(width: 28, height: 28)
                }
                .buttonStyle(.bordered).buttonBorderShape(.circle)
                .accessibilityLabel(L10n.tr("取消", "Cancel", language: lang))
            }
            .padding(.horizontal, 28).padding(.vertical, 22)
        }
    }

    // MARK: - Adaptive Virtual Display & View Mode

    private func scheduleAdaptiveVirtualDisplaySync(immediate: Bool) {
        guard !client.isPiPActive, !isNativeKeyboardActive, keyboardHeight < 10 else { return }
        let size = zoomController.viewportSize
        guard size.width > 50, size.height > 50 else { return }

        let nextAspect = Double(size.width / size.height)
        virtualDisplayResizeTask?.cancel()
        if immediate {
            let target = zoomController.recommendedVirtualDisplayLogicalSize(scaleFactor: hostStore.preferences.displayScaleFactor)
            lastSyncedViewportAspect = nextAspect
            client.setVirtualDisplay(enabled: true, width: target.width, height: target.height, scale: 2.0)
            return
        }

        if client.connectionState.isConnected,
           let prev = lastSyncedViewportAspect,
           abs(nextAspect - prev) / max(prev, 0.01) > RemoteClient.layoutAspectShiftThreshold {
            client.beginLayoutAdaptation(expectedAspectRatio: nextAspect)
        }

        virtualDisplayResizeTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, !client.isPiPActive, !isNativeKeyboardActive, keyboardHeight < 10 else { return }
            let target = zoomController.recommendedVirtualDisplayLogicalSize(scaleFactor: hostStore.preferences.displayScaleFactor)
            let liveSize = zoomController.viewportSize
            if liveSize.width > 50, liveSize.height > 50 {
                lastSyncedViewportAspect = Double(liveSize.width / liveSize.height)
            }
            client.setVirtualDisplay(enabled: true, width: target.width, height: target.height, scale: 2.0)
        }
    }

    private func applyPersistedViewModeIfNeeded() {
        guard !didApplyPersistedViewModeForConnection, canAutoApplyPersistedViewMode,
              hostStore.preferences.viewDisplayMode == .windowFocus else { return }
        didApplyPersistedViewModeForConnection = true
        guard client.viewDisplayMode != .windowFocus else { return }
        let size = zoomController.recommendedVirtualDisplayLogicalSize(scaleFactor: hostStore.preferences.displayScaleFactor)
        client.setViewDisplayMode(.windowFocus, width: size.width, height: size.height)
    }

    private func applyOptionalVerificationFlags() {
        guard !didApplyDebugLaunchFlags else { return }
        didApplyDebugLaunchFlags = true
        if ProcessInfo.processInfo.arguments.contains("-JRShowTools") { showingControlSheet = true }
    }
}
