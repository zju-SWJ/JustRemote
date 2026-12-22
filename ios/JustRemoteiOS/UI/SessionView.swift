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
        guard focus.sequence > 0,
              focus.trigger == "click",
              context.preferenceEnabled,
              !context.isHoverActive,
              !context.isScreenLocked,
              !context.isObserveOnly,
              !context.isPiPActive,
              !context.hasModalPresented,
              !context.isKeyboardActive,
              focus.editable,
              (!focus.secure || !context.hasBiometricPassword) else {
            return false
        }
        if let dismissedAt = context.lastManualDismissAt, (context.now - dismissedAt) < context.cooldownSeconds {
            return false
        }
        return true
    }

    static func shouldShowSecurePasswordPill(focus: MacInputFocusState, context: Context) -> Bool {
        context.isConnected
            && focus.secure
            && !context.isScreenLocked
            && context.hasBiometricPassword
            && !context.isObserveOnly
            && !context.isPiPActive
            && !context.isKeyboardActive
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
    @State private var safeAreaInsets: EdgeInsets = EdgeInsets()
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
    @State private var isCommittingVoice: Bool = false
    @State private var voiceBarAwaitingReturn: Bool = false
    @State private var voiceReturnAutoHideTask: Task<Void, Never>?
    @State private var lastManualKeyboardDismissAt: CFAbsoluteTime?
    @State private var securePasswordPillDismissed: Bool = false
    @State private var wantsPhoneMicActive: Bool = false
    @AppStorage("com.sunwujie.justremote.ios.unifiedPill.slot.v2")
    private var pillSlotRaw: String = PillSnapSlot.centerTrailing.rawValue

    private var lang: AppLanguage { hostStore.preferences.language }

    private var isPillDockedAtTop: Bool {
        (PillSnapSlot(rawValue: pillSlotRaw) ?? .centerTrailing).edgeAnchor == .top
    }

    private var hasBiometricPasswordForActiveHost: Bool {
        client.hasBiometricPasswordForActiveHost
    }

    private var hasModalPresented: Bool {
        showingControlSheet
            || showingConnectionStatusSheet
            || showingDirectFileImporter
            || showingDirectBiometricSetup
            || client.receivedMacFileURL != nil
    }

    private var shouldShowRemoteCursor: Bool {
        isHoverActive || hostStore.preferences.touchInputMode != .direct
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
        MacInputFocusPolicy.shouldShowSecurePasswordPill(
            focus: client.macInputFocus,
            context: focusPolicyContext()
        )
    }

    private var isVoiceBarVisible: Bool {
        voiceDictation.isListening || voiceBarAwaitingReturn
    }

    /// Combined bottom occlusion (iOS system keyboard + 42pt Mac accessory bar + floating `KeyboardDraftComposerBar`)
    /// so `RemoteCanvasContainer` pans lower Mac input boxes cleanly above the draft composer.
    private var totalKeyboardOcclusionHeight: CGFloat {
        guard isNativeKeyboardActive else { return 0 }
        let barAllowance: CGFloat = max(composerBarHeight, 48) + 6
        return keyboardHeight + barAllowance
    }

    /// Computes bottom padding for `KeyboardDraftComposerBar` inside the safe-area-respecting `SessionView`
    /// container so `keyboardHeight` (measured from screen bottom) never double-counts `bottomSafeArea`,
    /// leaving a crisp `4pt` breathing gap above the keyboard accessory bar.
    static func composerBottomPadding(keyboardHeight: CGFloat, bottomSafeArea: CGFloat) -> CGFloat {
        guard keyboardHeight > 10 else { return 8 }
        return max(0, keyboardHeight - max(0, bottomSafeArea)) + 4
    }

    /// Preserves user-enabled Phone Mic intent across brief auto-reconnects and seamless WS->QUIC upgrades,
    /// without fighting explicit off, Observe-Only mode, or built-in voice dictation.
    static func shouldAutoRestorePhoneMic(
        wantsPhoneMicActive: Bool,
        isConnected: Bool,
        isObserveOnly: Bool,
        isMicDriverInstalled: Bool,
        isPhoneMicEnabled: Bool,
        isStreaming: Bool,
        isVoiceDictationListening: Bool
    ) -> Bool {
        wantsPhoneMicActive
            && isConnected
            && !isObserveOnly
            && isMicDriverInstalled
            && !isVoiceDictationListening
            && (!isPhoneMicEnabled || !isStreaming)
    }

    /// Strictly physical form-factor driven: iPhone Duo horizontal tabletop half-fold (`UIHingeInteraction`) or automated Simulator flag only.
    private var isHoverActive: Bool {
        client.launchMockHover || hardwarePartiallyOpen
    }

    private var canAutoApplyPersistedViewMode: Bool {
        client.connectionState.isConnected
            && client.hasCompletedInitialDisplaySync
            && !client.isAdaptingDisplay
            && !client.isObserveOnly
            && !client.isMacScreenLocked
            && !client.isPiPActive
            && client.hello?.capabilities?.features.contains("windowFocusMode") == true
    }

    var body: some View {
        ZStack {
            // Native iOS 27.1+ iPhone Duo tabletop/laptop hinge observer (horizontal crease ONLY, zero-touch passthrough)
            HingePostureObserver { isTabletopHover in
                withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) {
                    hardwarePartiallyOpen = isTabletopHover
                    if isTabletopHover {
                        isNativeKeyboardActive = false
                    }
                }
                HapticFeedback.selection()
            }
            .ignoresSafeArea(.all)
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
                            keyboardOcclusionHeight: isHoverActive ? 0 : totalKeyboardOcclusionHeight,
                            allowHardwareKeyboardFocus: !isNativeKeyboardActive && !hasModalPresented,
                            onCanvasInteraction: {
                                canvasTouchSignal &+= 1
                            },
                            onToggleKeyboard: {
                                if isHoverActive {
                                    hostStore.preferences.hoverKeyboardCollapsed.toggle()
                                } else {
                                    toggleNativeKeyboard()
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
                                || shouldShowSecurePasswordPill
                                || isVoiceBarVisible
                                || zoomController.isZoomed
                                || client.isObserveOnly
                            )
                    }
                    .frame(width: geo.size.width, height: topHeight)
                    .animation(client.isAdaptingDisplay ? nil : .easeOut(duration: 0.22), value: client.isAdaptingDisplay)
                    .animation(.easeOut(duration: 0.2), value: client.isMacScreenLocked)

                    if isHoverActive {
                        // Bottom Half: Authentic MacBook Deck with integrated Status + Text + Voice + Keyboard + More in hinge strip
                        HoverMacBookDeck(
                            client: client,
                            hostStore: hostStore,
                            isVoiceListening: voiceDictation.isListening,
                            isSystemKeyboardActive: isNativeKeyboardActive,
                            bottomSafeAreaInset: safeAreaInsets.bottom,
                            onExecuteAction: handleCapsuleAction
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
                    keyboardHeight: totalKeyboardOcclusionHeight,
                    topSafeArea: safeAreaInsets.top,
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
        .onGeometryChange(for: EdgeInsets.self) { proxy in
            proxy.safeAreaInsets
        } action: { newInsets in
            if abs(safeAreaInsets.top - newInsets.top) > 0.5
                || abs(safeAreaInsets.bottom - newInsets.bottom) > 0.5
                || abs(safeAreaInsets.leading - newInsets.leading) > 0.5
                || abs(safeAreaInsets.trailing - newInsets.trailing) > 0.5 {
                safeAreaInsets = newInsets
            }
        }
        .overlay(alignment: .bottom) {
            // Local Draft Composer Bar docked above the iOS keyboard + 42pt Mac Accessory Bar:
            // subtracts `safeAreaInsets.bottom` so `keyboardHeight` (from physical screen bottom) never
            // double-counts the Home Indicator safe area, while preserving horizontal safe area in landscape.
            if isNativeKeyboardActive {
                KeyboardDraftComposerBar(
                    client: client,
                    isActive: $isNativeKeyboardActive,
                    hasBiometricPassword: hasBiometricPasswordForActiveHost,
                    suppressAccessoryBar: false,
                    language: lang,
                    onManualDismiss: {
                        lastManualKeyboardDismissAt = CFAbsoluteTimeGetCurrent()
                    }
                )
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { newHeight in
                    if newHeight > 10 {
                        composerBarHeight = newHeight
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, Self.composerBottomPadding(
                    keyboardHeight: keyboardHeight,
                    bottomSafeArea: safeAreaInsets.bottom
                ))
                .animation(.snappy(duration: 0.22), value: keyboardHeight)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .background(Color.black)
        .ignoresSafeArea(.keyboard)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            applyOptionalVerificationFlags()
            let remoteClient = client
            voiceDictation.onAudioSessionWillActivate = { [weak remoteClient] in
                remoteClient?.suspendAudioForDictation()
            }
            voiceDictation.onAudioSessionNeedsRestore = { [weak remoteClient] in
                remoteClient?.restoreAudioAfterDictation()
            }
            phoneMicStreamer.onAudioSessionWillActivate = { [weak remoteClient] in
                remoteClient?.suspendAudioForDictation()
            }
            phoneMicStreamer.onAudioSessionNeedsRestore = { [weak remoteClient] in
                remoteClient?.restoreAudioAfterDictation()
            }
            phoneMicStreamer.onInterrupted = { [weak remoteClient] in
                wantsPhoneMicActive = false
                remoteClient?.setPhoneMicEnabled(false)
            }
            phoneMicStreamer.onDiagnostic = { [weak remoteClient] message in
                remoteClient?.logDiagnostic("mic", message)
            }
            scheduleAdaptiveVirtualDisplaySync(immediate: true)
            applyPersistedViewModeIfNeeded()
        }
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
                if !client.isMaintainingConnection {
                    wantsPhoneMicActive = false
                }
                stopPhoneMic(notifyMac: false)
                if voiceDictation.isListening {
                    voiceDictation.cancel()
                }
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
            if !enabled && !client.isPhoneMicEnabled && phoneMicStreamer.isStreaming {
                phoneMicStreamer.stop(restoreAudioSession: true)
            }
        }
        .onChange(of: client.macInputFocus) { _, focus in
            if !focus.secure {
                securePasswordPillDismissed = false
            }
            if MacInputFocusPolicy.shouldAutoShowKeyboard(
                focus: focus,
                context: focusPolicyContext(now: CFAbsoluteTimeGetCurrent())
            ) {
                dismissVoiceReturnPrompt()
                if voiceDictation.isListening {
                    voiceDictation.cancel()
                }
                isNativeKeyboardActive = true
            }
        }
        .onChange(of: canAutoApplyPersistedViewMode) { _, ready in
            if ready {
                applyPersistedViewModeIfNeeded()
            }
        }
        .onChange(of: canvasTouchSignal) { _, _ in
            dismissVoiceReturnPrompt()
        }
        .onChange(of: client.isObserveOnly) { _, observing in
            if observing {
                isNativeKeyboardActive = false
                dismissVoiceReturnPrompt()
                wantsPhoneMicActive = false
                stopPhoneMic(notifyMac: true)
                if voiceDictation.isListening {
                    voiceDictation.cancel()
                }
            }
        }
        .onChange(of: isNativeKeyboardActive) { _, active in
            client.logDiagnostic("keyboard", active ? "open" : "close")
            if active {
                client.cancelAllTouchInput()
                dismissVoiceReturnPrompt()
            } else {
                scheduleAdaptiveVirtualDisplaySync(immediate: false)
            }
            if active && voiceDictation.isListening {
                voiceDictation.cancel()
            }
        }
        .onChange(of: keyboardHeight) { _, height in
            if height < 10 && !isNativeKeyboardActive {
                scheduleAdaptiveVirtualDisplaySync(immediate: false)
            }
        }
        .onChange(of: client.isPiPActive) { _, active in
            if !active {
                scheduleAdaptiveVirtualDisplaySync(immediate: false)
            }
        }
        .onChange(of: hasModalPresented) { _, showing in
            if showing {
                dismissActiveInputsForModal(cancelVoice: showingDirectBiometricSetup)
            }
        }
        .onChange(of: zoomController.viewportSize) { _, _ in
            scheduleAdaptiveVirtualDisplaySync(immediate: false)
        }
        .onChange(of: isHoverActive) { _, _ in
            client.cancelAllTouchInput()
            scheduleAdaptiveVirtualDisplaySync(immediate: false)
            client.setCursorVisible(shouldShowRemoteCursor)
        }
        .onChange(of: hostStore.preferences.touchInputMode) { _, _ in
            client.setCursorVisible(shouldShowRemoteCursor)
        }
        .onChange(of: hostStore.preferences.displayScaleFactor) { _, _ in
            scheduleAdaptiveVirtualDisplaySync(immediate: false)
        }
        .onDisappear {
            virtualDisplayResizeTask?.cancel()
            voiceErrorClearTask?.cancel()
            dismissVoiceReturnPrompt()
            didApplyPersistedViewModeForConnection = false
            securePasswordPillDismissed = false
            lastManualKeyboardDismissAt = nil
            wantsPhoneMicActive = false
            stopPhoneMic(notifyMac: true)
            if voiceDictation.isListening {
                voiceDictation.cancel()
            }
            isNativeKeyboardActive = false
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            dismissVoiceReturnPrompt()
            if voiceDictation.isListening {
                voiceDictation.cancel()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            phoneMicStreamer.resumeIfPausedForInterruption()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let endFrame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            let window = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first(where: { $0.activationState == .foregroundActive })?
                .keyWindow
                ?? UIApplication.shared.connectedScenes
                    .compactMap { ($0 as? UIWindowScene)?.keyWindow }
                    .first
            guard let window else { return }
            let localEnd = window.convert(endFrame, from: nil)
            let visibleHeight = max(0, window.bounds.maxY - localEnd.minY)
            let nextHeight: CGFloat = visibleHeight > 40 ? visibleHeight : 0
            keyboardHeight = nextHeight < 10 ? 0 : nextHeight
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardHeight = 0
        }
        .sheet(isPresented: $showingControlSheet) {
            ControlCenterSheet(
                client: client,
                hostStore: hostStore,
                zoomController: zoomController
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingConnectionStatusSheet) {
            NavigationStack {
                ConnectionStatusView(
                    client: client,
                    language: lang,
                    showCloseButton: true
                )
            }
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
        .biometricPasswordSheet(
            isPresented: $showingDirectBiometricSetup,
            hostID: client.activeHost?.id,
            hostStore: hostStore,
            language: lang
        )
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
                ActivityShareSheet(items: [fileURL]) {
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

            // Compact one-tap biometric password fill pill when Mac focuses a secure password field
            if shouldShowSecurePasswordPill {
                securePasswordFillBanner
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            // Missing Mac permission warning badge (only shown if needed)
            if let perms = client.permissions, !perms.allGranted {
                GlassStatusPill(
                    systemImage: "exclamationmark.shield.fill",
                    iconColor: .orange,
                    text: perms.accessibility
                        ? L10n.tr("请在 Mac 授权屏幕录制", "Allow Screen Recording on Mac", language: lang)
                        : L10n.tr("请在 Mac 授权辅助功能", "Allow Accessibility on Mac", language: lang),
                    font: .caption.weight(.medium)
                )
                .allowsHitTesting(false)
            }

            Spacer()

            // Center-bottom Live Voice Bar (ZERO screen shrink!), gesture badge, toast, file progress, observe-only, or zoom reset
            if isVoiceBarVisible {
                liveVoiceBar
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if let voiceErr = voiceErrorMessage {
                GlassStatusPill(systemImage: "mic.slash.fill", iconColor: .orange, text: voiceErr)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if let badge = client.activeGestureBadge {
                GlassStatusPill(
                    systemImage: "hand.point.up.left.fill",
                    iconColor: .primary,
                    text: badge,
                    font: .subheadline.weight(.semibold)
                )
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if let toast = client.lastToast {
                GlassStatusPill(systemImage: toast.kind.systemImage, iconColor: toast.kind.tintColor, text: toast.message)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if let progress = client.incomingFileProgress {
                GlassStatusPill(progress: progress, text: L10n.tr("正在获取文件…", "Fetching File…", language: lang))
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if let progress = client.fileTransferProgress {
                GlassStatusPill(progress: progress, text: L10n.tr("正在发送文件…", "Sending File…", language: lang))
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if client.isObserveOnly {
                GlassStatusPill(
                    systemImage: "lock.fill",
                    iconColor: .primary,
                    text: L10n.tr("已锁定输入 · 轻点恢复", "Input Locked · Tap to Resume", language: lang)
                ) {
                    HapticFeedback.selection()
                    client.isObserveOnly = false
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if zoomController.isZoomed {
                GlassStatusPill(
                    trailingSystemImage: "arrow.counterclockwise",
                    text: String(format: "%.1f×", zoomController.zoomScale),
                    font: .caption.weight(.semibold),
                    monospacedDigits: true
                ) {
                    HapticFeedback.selection()
                    zoomController.resetZoom()
                }
                .accessibilityLabel(L10n.tr("重置缩放", "Reset Zoom", language: lang))
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.leading, max(safeAreaInsets.leading, 12))
        .padding(.trailing, max(safeAreaInsets.trailing, 12))
        .padding(.top, max(safeAreaInsets.top, 10) + ((!isHoverActive && isPillDockedAtTop) ? 52 : 0))
        .padding(
            .bottom,
            isHoverActive
                ? 12
                : (totalKeyboardOcclusionHeight > 0
                    ? totalKeyboardOcclusionHeight + 12
                    : max(safeAreaInsets.bottom + 8, 18))
        )
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: client.privacyOverrideAlert)
        .animation(.easeOut(duration: 0.18), value: client.activeGestureBadge)
        .animation(.easeOut(duration: 0.2), value: client.lastToast)
        .animation(.easeOut(duration: 0.2), value: client.isObserveOnly)
        .animation(.easeOut(duration: 0.2), value: client.fileTransferProgress != nil)
        .animation(.easeOut(duration: 0.2), value: client.incomingFileProgress != nil)
        .animation(.snappy(duration: 0.24), value: client.pendingMacFileOffer?.id)
        .animation(.snappy(duration: 0.24), value: shouldShowSecurePasswordPill)
        .animation(.easeOut(duration: 0.2), value: zoomController.isZoomed)
        .animation(.snappy(duration: 0.22), value: isVoiceBarVisible)
        .animation(.easeOut(duration: 0.2), value: voiceErrorMessage)
    }

    // MARK: - Floating Zero-Shrink Live Voice-to-Text Bar

    private var liveVoiceBar: some View {
        let isAwaitingReturn = !voiceDictation.isListening && voiceBarAwaitingReturn
        let trimmed = voiceDictation.liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)

        return InputComposerShell(expandsToFillWidth: false) {
            if isAwaitingReturn {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.green)
                    .frame(width: 24, height: 24)
            } else {
                StatusPulseDot(color: .red, level: voiceDictation.audioLevel, frameSize: 24)
            }
        } content: {
            if isAwaitingReturn {
                Text(L10n.tr("已填入", "Inserted", language: lang))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: 260, minHeight: 32, alignment: .leading)
            } else if trimmed.isEmpty {
                Text(L10n.tr("正在聆听…", "Listening…", language: lang))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: 260, minHeight: 32, alignment: .leading)
            } else {
                ViewThatFits(in: .vertical) {
                    Text(trimmed)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 260, minHeight: 32, alignment: .leading)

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
                .frame(minHeight: 32, maxHeight: 46)
            }
        } actions: {
            FloatingCircleIconButton.dismiss(
                accessibilityLabel: isAwaitingReturn
                    ? L10n.tr("关闭", "Dismiss", language: lang)
                    : L10n.tr("取消语音输入", "Cancel Voice Input", language: lang)
            ) {
                HapticFeedback.selection()
                if isAwaitingReturn {
                    dismissVoiceReturnPrompt()
                } else {
                    voiceDictation.cancel()
                }
            }
            .disabled(!isAwaitingReturn && isCommittingVoice)

            if isAwaitingReturn {
                FloatingCircleIconButton.secondary(
                    systemImage: "return",
                    foreground: .primary.opacity(0.75),
                    accessibilityLabel: L10n.tr("发送回车", "Send Return", language: lang)
                ) {
                    sendVoiceReturnAndDismiss()
                }
            } else if !trimmed.isEmpty {
                FloatingCircleIconButton.secondary(
                    systemImage: "arrow.up",
                    accessibilityLabel: L10n.tr("填入文字", "Insert Text", language: lang)
                ) {
                    commitVoiceDictation(submit: false)
                }
                .disabled(isCommittingVoice)

                FloatingCircleIconButton.primary(
                    systemImage: "return",
                    accessibilityLabel: L10n.tr("填入并发送", "Insert & Send", language: lang)
                ) {
                    commitVoiceDictation(submit: true)
                }
                .disabled(isCommittingVoice)
            } else {
                FloatingCircleIconButton.secondary(
                    systemImage: "arrow.up",
                    foreground: .secondary,
                    accessibilityLabel: L10n.tr("填入文字", "Insert Text", language: lang)
                ) {
                    commitVoiceDictation(submit: false)
                }
                .disabled(true)
            }
        }
        .animation(.easeInOut(duration: 0.16), value: isAwaitingReturn)
        .animation(.easeInOut(duration: 0.16), value: trimmed.isEmpty)
    }

    private func handleCapsuleAction(_ action: CapsuleActionID) {
        switch action {
        case .voice:
            toggleVoiceDictation()

        case .phoneMic:
            setPhoneMic(enabled: !(phoneMicStreamer.isStreaming || client.isPhoneMicEnabled))

        case .keyboard:
            HapticFeedback.light()
            toggleNativeKeyboard()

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
                client.showToast(.info, L10n.tr("剪贴板为空", "Clipboard is empty", language: lang))
            }

        case .audio:
            HapticFeedback.selection()
            client.toggleAudioMute()

        case .connectionStatus:
            HapticFeedback.light()
            showingConnectionStatusSheet = true

        case .settings:
            HapticFeedback.light()
            showingControlSheet = true

        case .disconnect:
            HapticFeedback.medium()
            wantsPhoneMicActive = false
            client.disconnect()

        case .lockInput:
            HapticFeedback.selection()
            client.isObserveOnly.toggle()

        case .sendFile:
            HapticFeedback.light()
            showingDirectFileImporter = true

        case .unlockMac:
            HapticFeedback.light()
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

        case .launchpad:
            HapticFeedback.light()
            client.sendAction(.launchpad)

        case .showDesktop:
            HapticFeedback.light()
            client.sendAction(.showDesktop)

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
            let size = zoomController.recommendedVirtualDisplayLogicalSize(
                scaleFactor: hostStore.preferences.displayScaleFactor
            )
            client.setViewDisplayMode(next, width: size.width, height: size.height)
            client.showGestureBadge(next.modeBadgeText(in: lang))

        case .shortcut(let shortcutID):
            guard let item = hostStore.preferences.resolveCapsuleShortcut(id: shortcutID) else { return }
            HapticFeedback.light()
            switch item.kind {
            case .shortcut(let key, let code, let modifiers):
                client.sendKeyCombo(key: key, code: code, modifiers: modifiers)
            }
        }
    }

    private func toggleNativeKeyboard() {
        if isNativeKeyboardActive {
            lastManualKeyboardDismissAt = CFAbsoluteTimeGetCurrent()
            isNativeKeyboardActive = false
            return
        }
        guard !client.isObserveOnly else { return }
        if voiceDictation.isListening {
            voiceDictation.cancel()
        }
        isNativeKeyboardActive = true
    }

    private func dismissActiveInputsForModal(cancelVoice: Bool = true) {
        client.cancelAllTouchInput()
        dismissVoiceReturnPrompt()
        if isNativeKeyboardActive {
            isNativeKeyboardActive = false
        }
        if cancelVoice && voiceDictation.isListening {
            voiceDictation.cancel()
        }
    }

    private func restorePhoneMicIfNeeded() {
        guard Self.shouldAutoRestorePhoneMic(
            wantsPhoneMicActive: wantsPhoneMicActive,
            isConnected: client.connectionState.isConnected,
            isObserveOnly: client.isObserveOnly,
            isMicDriverInstalled: client.isMicDriverInstalled,
            isPhoneMicEnabled: client.isPhoneMicEnabled,
            isStreaming: phoneMicStreamer.isStreaming,
            isVoiceDictationListening: voiceDictation.isListening
        ) else { return }
        setPhoneMic(enabled: true, showToast: false)
    }

    private func setPhoneMic(enabled: Bool, showToast: Bool = true) {
        if !enabled {
            wantsPhoneMicActive = false
            let wasActive = phoneMicStreamer.isStreaming || client.isPhoneMicEnabled
            stopPhoneMic(notifyMac: true)
            if showToast && wasActive {
                client.showToast(.info, L10n.tr("手机麦克风已关闭", "Phone Mic Off", language: lang))
            }
            return
        }
        guard client.connectionState.isConnected, !client.isObserveOnly else { return }
        guard client.isMicDriverInstalled else {
            _ = client.setPhoneMicEnabled(true)
            return
        }
        // Mutual exclusion with built-in voice-to-text dictation
        dismissVoiceReturnPrompt()
        if voiceDictation.isListening {
            voiceDictation.cancel()
        }
        wantsPhoneMicActive = true
        let remoteClient = client
        let language = lang
        phoneMicStreamer.start(
            language: language,
            onPacket: { [weak remoteClient] packet in
                remoteClient?.sendMicAudioFrame(packet)
            },
            onError: { message in
                wantsPhoneMicActive = false
                if showToast {
                    showVoiceError(message)
                }
            },
            onStarted: {
                if remoteClient.setPhoneMicEnabled(true) {
                    if !remoteClient.isAudioMuted {
                        Task { @MainActor in
                            remoteClient.resumeAudioAfterPhoneMicStart()
                        }
                    }
                    if showToast {
                        remoteClient.showToast(.info, L10n.tr("手机麦克风已开启", "Phone Mic On", language: language))
                    }
                } else {
                    wantsPhoneMicActive = false
                    phoneMicStreamer.stop(restoreAudioSession: true)
                }
            }
        )
    }

    private func stopPhoneMic(notifyMac: Bool, restoreAudioSession: Bool = true) {
        // Always stop unconditionally so a pending mic-permission request is cancelled cleanly too.
        phoneMicStreamer.stop(restoreAudioSession: restoreAudioSession)
        if notifyMac && client.isPhoneMicEnabled {
            client.setPhoneMicEnabled(false)
        }
    }

    private func toggleVoiceDictation() {
        if voiceDictation.isListening {
            commitVoiceDictation()
            return
        }
        guard client.connectionState.isConnected, !client.isObserveOnly, !isCommittingVoice else { return }
        // Mutual exclusion: starting voice-to-text dictation cleanly stops live Phone Mic streaming.
        wantsPhoneMicActive = false
        let suspendedPhoneMic = phoneMicStreamer.isStreaming || client.isPhoneMicEnabled
        if suspendedPhoneMic {
            stopPhoneMic(notifyMac: true, restoreAudioSession: false)
        }
        dismissVoiceReturnPrompt()
        isNativeKeyboardActive = false
        voiceErrorMessage = nil
        HapticFeedback.light()
        client.logDiagnostic("voice", "start")
        let remoteClient = client
        voiceDictation.start(language: lang) { message in
            if suspendedPhoneMic {
                remoteClient.restoreAudioAfterDictation()
            }
            showVoiceError(message)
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
                if submit {
                    dismissVoiceReturnPrompt()
                } else if client.connectionState.isConnected && !client.isObserveOnly && !isNativeKeyboardActive {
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
            guard !Task.isCancelled else { return }
            voiceBarAwaitingReturn = false
        }
    }

    private func dismissVoiceReturnPrompt() {
        voiceReturnAutoHideTask?.cancel()
        voiceReturnAutoHideTask = nil
        if voiceBarAwaitingReturn {
            voiceBarAwaitingReturn = false
        }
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
            guard !Task.isCancelled else { return }
            voiceErrorMessage = nil
        }
    }

    private var securePasswordFillBanner: some View {
        let bioKind = KeychainStore.currentBiometricKind()

        return HStack(spacing: 8) {
            Button {
                HapticFeedback.light()
                Task { @MainActor in
                    await client.sendBiometricPassword(submit: false)
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: bioKind.systemImage)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(L10n.tr("填入密码", "Fill Password", language: lang))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            FloatingCircleIconButton.dismiss(
                accessibilityLabel: L10n.tr("关闭", "Dismiss", language: lang)
            ) {
                HapticFeedback.selection()
                securePasswordPillDismissed = true
            }
        }
        .floatingCapsuleBannerChrome()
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

            HStack(spacing: 4) {
                FloatingCircleIconButton.primary(
                    systemImage: "arrow.down",
                    accessibilityLabel: L10n.tr("获取文件", "Get File", language: lang)
                ) {
                    dismissActiveInputsForModal(cancelVoice: false)
                    client.fetchPendingMacFile()
                }

                FloatingCircleIconButton.dismiss(
                    accessibilityLabel: L10n.tr("忽略文件", "Dismiss File Offer", language: lang)
                ) {
                    HapticFeedback.selection()
                    client.dismissMacFileOffer()
                }
            }
        }
        .floatingCapsuleBannerChrome()
    }

    // MARK: - Responsive Mac Local-Override Privacy Alert Banner (1-Row Wide / 2-Row Portrait — Zero Truncation!)

    private var privacyOverrideBanner: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                privacyOverrideHeader(singleLine: true)
                privacyOverrideActions
            }
            .floatingCapsuleBannerChrome()
            .overlay(
                Capsule()
                    .stroke(Color.orange.opacity(0.45), lineWidth: 1.0)
            )

            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    privacyOverrideHeader(singleLine: false)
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

    private func privacyOverrideHeader(singleLine: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.open.trianglebadge.exclamationmark.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.orange)

            Text(L10n.tr("Mac 端已手动解除隐私模式", "Privacy unlocked on Mac", language: lang))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(singleLine ? 1 : 2)
                .fixedSize(horizontal: singleLine, vertical: false)
        }
    }

    private var privacyOverrideActions: some View {
        HStack(spacing: 4) {
            privacyOverrideRelockButton
            privacyOverrideDisconnectButton
            privacyOverrideDismissButton
        }
    }

    private var privacyOverrideRelockButton: some View {
        FloatingCircleIconButton(
            systemImage: "lock.fill",
            glyphSize: 13,
            weight: .semibold,
            foreground: .white,
            background: .orange,
            accessibilityLabel: L10n.tr("重新锁定", "Relock", language: lang)
        ) {
            HapticFeedback.light()
            client.setPrivacyMode(enabled: true)
        }
    }

    private var privacyOverrideDisconnectButton: some View {
        FloatingCircleIconButton(
            systemImage: "power",
            glyphSize: 13,
            weight: .semibold,
            foreground: .white,
            background: .red,
            accessibilityLabel: L10n.tr("断开连接", "Disconnect", language: lang)
        ) {
            HapticFeedback.medium()
            client.disconnect()
        }
    }

    private var privacyOverrideDismissButton: some View {
        FloatingCircleIconButton.dismiss(
            accessibilityLabel: L10n.tr("忽略提醒", "Dismiss Alert", language: lang)
        ) {
            HapticFeedback.selection()
            client.dismissPrivacyOverrideAlert()
        }
    }

    // MARK: - Single-Layer Material Connecting Overlay, Mac Lock Card & Frosted Display Adaptation Veil

    private var macScreenLockedOverlay: some View {
        let hasBioPassword = client.hasBiometricPasswordForActiveHost
        let bioKind = KeychainStore.currentBiometricKind()

        return VStack(spacing: 14) {
            Image(systemName: "lock.fill")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(.primary)

            Text(L10n.tr("Mac 已锁定", "Mac is Locked", language: lang))
                .font(.headline)
                .foregroundStyle(.primary)

            HStack(spacing: 12) {
                if hasBioPassword {
                    Button {
                        HapticFeedback.light()
                        Task { @MainActor in
                            await client.sendBiometricPassword(submit: true)
                        }
                    } label: {
                        Image(systemName: bioKind.systemImage)
                            .font(.system(size: 18, weight: .semibold))
                            .frame(width: 44, height: 32)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .accessibilityLabel(bioKind.unlockTitle(in: lang))
                    .disabled(client.isObserveOnly)
                } else {
                    Button {
                        HapticFeedback.light()
                        showingDirectBiometricSetup = true
                    } label: {
                        Label(bioKind.setupUnlockTitle(in: lang), systemImage: bioKind.systemImage)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 6)
                            .frame(height: 32)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .disabled(client.activeHost == nil)
                }

                Button {
                    HapticFeedback.light()
                    isNativeKeyboardActive = true
                } label: {
                    Image(systemName: "keyboard")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 44, height: 32)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .accessibilityLabel(L10n.tr("键盘", "Keyboard", language: lang))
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

                Button {
                    client.disconnect()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .accessibilityLabel(L10n.tr("取消", "Cancel", language: lang))
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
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
            let target = zoomController.recommendedVirtualDisplayLogicalSize(scaleFactor: hostStore.preferences.displayScaleFactor)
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
            let target = zoomController.recommendedVirtualDisplayLogicalSize(scaleFactor: hostStore.preferences.displayScaleFactor)
            let liveSize = zoomController.viewportSize
            if liveSize.width > 50, liveSize.height > 50 {
                lastSyncedViewportAspect = Double(liveSize.width / liveSize.height)
            }
            client.setVirtualDisplay(enabled: true, width: target.width, height: target.height, scale: 2.0)
        }
    }

    /// Auto-applies persisted `.windowFocus` at most once per connection after initial virtual-display
    /// adaptation settles, skipping observe-only, PiP, locked-Mac, or legacy hosts without `"windowFocusMode"`.
    private func applyPersistedViewModeIfNeeded() {
        guard !didApplyPersistedViewModeForConnection,
              canAutoApplyPersistedViewMode,
              hostStore.preferences.viewDisplayMode == .windowFocus else {
            return
        }
        didApplyPersistedViewModeForConnection = true
        guard client.viewDisplayMode != .windowFocus else { return }
        let size = zoomController.recommendedVirtualDisplayLogicalSize(
            scaleFactor: hostStore.preferences.displayScaleFactor
        )
        client.setViewDisplayMode(.windowFocus, width: size.width, height: size.height)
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
