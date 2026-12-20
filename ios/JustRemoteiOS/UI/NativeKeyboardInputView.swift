import SwiftUI
import UIKit

// MARK: - SwiftUI Bridge (`UIViewRepresentable`) for Native iOS System Keyboard + 42pt Mac Accessory Bar

struct NativeKeyboardInputView: UIViewRepresentable {
    @ObservedObject var client: RemoteClient
    @Binding var isActive: Bool
    var hasBiometricPassword: Bool
    var suppressAccessoryBar: Bool = false
    var resetShadowSignal: Int = 0
    var language: AppLanguage

    func makeCoordinator() -> Coordinator {
        Coordinator(client: client, isActiveBinding: $isActive)
    }

    func makeUIView(context: Context) -> RemoteNativeTextView {
        let tv = RemoteNativeTextView()
        tv.delegate = context.coordinator
        tv.onEmptyBackspace = { [weak coordinator = context.coordinator] in
            coordinator?.handleEmptyBackspace()
        }
        tv.onDictationFinished = { [weak coordinator = context.coordinator, weak tv] in
            guard let tv else { return }
            coordinator?.syncPendingTextIfNeeded(tv)
        }

        let accessory = MacKeyboardAccessoryBar(
            onToggleModifier: { [weak coordinator = context.coordinator] mod in
                coordinator?.toggleModifier(mod)
            },
            onSendKey: { [weak coordinator = context.coordinator] key, code in
                coordinator?.sendAccessoryKey(key: key, code: code)
            },
            onSendBiometricPassword: { [weak coordinator = context.coordinator] in
                coordinator?.triggerBiometricUnlock()
            },
            onDismiss: { [weak coordinator = context.coordinator] in
                coordinator?.dismissKeyboard()
            }
        )
        accessory.updateBiometricKeyVisibility(isVisible: hasBiometricPassword)
        accessory.updateAccessibility(language: language)
        tv.inputAccessoryView = suppressAccessoryBar ? nil : accessory
        context.coordinator.accessoryBar = accessory
        context.coordinator.textView = tv
        return tv
    }

    func updateUIView(_ uiView: RemoteNativeTextView, context: Context) {
        context.coordinator.client = client
        context.coordinator.isActiveBinding = $isActive
        context.coordinator.accessoryBar?.updateBiometricKeyVisibility(isVisible: hasBiometricPassword)
        context.coordinator.accessoryBar?.updateAccessibility(language: language)
        let desiredAccessory: UIView? = suppressAccessoryBar ? nil : context.coordinator.accessoryBar
        if uiView.inputAccessoryView !== desiredAccessory {
            uiView.inputAccessoryView = desiredAccessory
            if uiView.isFirstResponder {
                uiView.reloadInputViews()
            }
        }
        context.coordinator.handleResetSignalIfNeeded(resetShadowSignal, textView: uiView)

        if isActive {
            if !uiView.isFirstResponder {
                DispatchQueue.main.async {
                    guard self.isActive, uiView.window != nil, !uiView.isFirstResponder else { return }
                    uiView.becomeFirstResponder()
                }
            }
        } else {
            if uiView.isFirstResponder {
                context.coordinator.resetShadow(uiView)
                uiView.resignFirstResponder()
            }
        }
    }

    // MARK: - Coordinator (Common-Prefix Shadow Diff for Apple IME, WeChat/Sogou Streaming Voice ASR & Sticky Modifiers)

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var client: RemoteClient
        var isActiveBinding: Binding<Bool>
        weak var textView: RemoteNativeTextView?
        weak var accessoryBar: MacKeyboardAccessoryBar?

        private var stickyModifiers: Set<String> = []
        private var committedShadow: String = ""
        private var isMutatingText: Bool = false
        private var lastResetSignal: Int = 0

        init(client: RemoteClient, isActiveBinding: Binding<Bool>) {
            self.client = client
            self.isActiveBinding = isActiveBinding
            super.init()
        }

        func handleResetSignalIfNeeded(_ signal: Int, textView: UITextView) {
            guard signal != lastResetSignal else { return }
            lastResetSignal = signal
            // User moved/clicked Mac cursor -> start a fresh shadow unless IME is mid-composition.
            guard textView.markedTextRange == nil else { return }
            resetShadow(textView)
        }

        func toggleModifier(_ mod: String) {
            HapticFeedback.selection()
            if stickyModifiers.contains(mod) {
                stickyModifiers.remove(mod)
            } else {
                stickyModifiers.insert(mod)
            }
            accessoryBar?.syncModifiers(stickyModifiers)
        }

        func sendAccessoryKey(key: String, code: String) {
            HapticFeedback.light()
            if let tv = textView {
                resetShadow(tv)
            }
            let mods = Array(stickyModifiers)
            client.sendKeyCombo(key: key, code: code, modifiers: mods)
            if !stickyModifiers.isEmpty {
                stickyModifiers.removeAll()
                accessoryBar?.syncModifiers(stickyModifiers)
            }
        }

        func handleEmptyBackspace() {
            HapticFeedback.light()
            committedShadow = ""
            let mods = Array(stickyModifiers)
            client.sendKeyCombo(key: "Backspace", code: "Backspace", modifiers: mods)
            if !stickyModifiers.isEmpty {
                stickyModifiers.removeAll()
                accessoryBar?.syncModifiers(stickyModifiers)
            }
        }

        func dismissKeyboard() {
            HapticFeedback.selection()
            clearStickyModifiers()
            if let tv = textView {
                resetShadow(tv)
                tv.resignFirstResponder()
            }
            if isActiveBinding.wrappedValue {
                isActiveBinding.wrappedValue = false
            }
        }

        private func clearStickyModifiers() {
            guard !stickyModifiers.isEmpty else { return }
            stickyModifiers.removeAll()
            accessoryBar?.syncModifiers(stickyModifiers)
        }

        func triggerBiometricUnlock() {
            HapticFeedback.light()
            if let tv = textView {
                resetShadow(tv)
            }
            let remoteClient = client
            Task { @MainActor in
                await remoteClient.sendBiometricPassword(submit: false)
            }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            clearStickyModifiers()
            resetShadow(textView)
            if isActiveBinding.wrappedValue {
                DispatchQueue.main.async {
                    self.isActiveBinding.wrappedValue = false
                }
            }
        }

        func syncPendingTextIfNeeded(_ textView: UITextView) {
            guard !isMutatingText, textView.markedTextRange == nil else { return }
            textViewDidChange(textView)
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !isMutatingText else { return }

            // Let Apple Pinyin, WeChat Input, Sogou, Gboard, etc. finish composing marked candidate text —
            // EXCEPT when a sticky Mac modifier (`⌘`/`⌥`/`⌃`) is armed and the user tapped a single ASCII shortcut key (e.g. ⌘C / ⌘V / ⌘Z)!
            if let markedRange = textView.markedTextRange {
                if !stickyModifiers.isEmpty,
                   let markedText = textView.text(in: markedRange),
                   markedText.count == 1,
                   markedText.unicodeScalars.allSatisfy({ $0.isASCII }) {
                    let result = NativeKeyboardRouter.route(
                        committed: markedText,
                        stickyModifiers: Array(stickyModifiers)
                    )
                    for event in result.events {
                        switch event {
                        case .keyCombo(let key, let code, let modifiers):
                            client.sendKeyCombo(key: key, code: code, modifiers: modifiers)
                        case .text(let text):
                            client.sendText(text)
                        }
                    }
                    if result.shouldClearStickyModifiers {
                        clearStickyModifiers()
                    }
                    textView.unmarkText()
                    setTextViewText(textView, to: committedShadow)
                }
                return
            }

            let currentText = textView.text ?? ""
            let diff = NativeKeyboardRouter.diff(previous: committedShadow, current: currentText)
            guard !diff.isEmpty else { return }

            // Sticky Mac modifiers (`⌘`/`⌥`/`⌃`) + single newly typed character -> send shortcut combo without polluting shadow.
            if !stickyModifiers.isEmpty && diff.deleteCount == 0 && diff.insertText.count == 1 {
                let result = NativeKeyboardRouter.route(
                    committed: diff.insertText,
                    stickyModifiers: Array(stickyModifiers)
                )
                for event in result.events {
                    switch event {
                    case .keyCombo(let key, let code, let modifiers):
                        client.sendKeyCombo(key: key, code: code, modifiers: modifiers)
                    case .text(let text):
                        client.sendText(text)
                    }
                }
                if result.shouldClearStickyModifiers {
                    stickyModifiers.removeAll()
                    accessoryBar?.syncModifiers(stickyModifiers)
                }
                setTextViewText(textView, to: committedShadow)
                return
            }

            // Newline commit (Return key or multi-line paste/dictation): send diff segments + Enter, then start a fresh shadow.
            if diff.insertText.contains("\n") {
                let segments = diff.insertText.split(separator: "\n", omittingEmptySubsequences: false)
                for (index, segment) in segments.enumerated() {
                    let piece = String(segment)
                    if index == 0 {
                        if diff.deleteCount > 0 || !piece.isEmpty {
                            client.sendTextDiff(deleteCount: diff.deleteCount, insertText: piece)
                        }
                    } else {
                        client.sendKeyCombo(key: "Enter", code: "Enter", modifiers: [])
                        if !piece.isEmpty {
                            client.sendTextDiff(deleteCount: 0, insertText: piece)
                        }
                    }
                }
                resetShadow(textView)
                return
            }

            // Standard typing & streaming third-party Voice ASR refinement (WeChat Input, Sogou, iFlytek, Apple Dictation):
            // Keep `textView.text` intact so subsequent ASR passes can replace/refine in-place and diff cleanly!
            committedShadow = currentText
            client.sendTextDiff(deleteCount: diff.deleteCount, insertText: diff.insertText)
        }

        func resetShadow(_ textView: UITextView) {
            committedShadow = ""
            setTextViewText(textView, to: "")
        }

        private func setTextViewText(_ textView: UITextView, to newText: String) {
            guard (textView.text ?? "") != newText else { return }
            isMutatingText = true
            textView.text = newText
            isMutatingText = false
        }
    }
}

// MARK: - Hidden Zero-Interference Native UITextView

@MainActor
final class RemoteNativeTextView: UITextView {
    var onEmptyBackspace: (() -> Void)?
    var onDictationFinished: (() -> Void)?

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        backgroundColor = .clear
        textColor = .clear
        tintColor = .clear
        alpha = 0.01
        isScrollEnabled = false
        autocorrectionType = .default
        autocapitalizationType = .none
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        spellCheckingType = .no
        keyboardType = .default
        returnKeyType = .default

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInputModeDidChange),
            name: UITextInputMode.currentInputModeDidChangeNotification,
            object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func handleInputModeDidChange() {
        if textInputMode?.primaryLanguage != "dictation" {
            onDictationFinished?()
        }
    }

    override func deleteBackward() {
        if markedTextRange == nil && (text ?? "").isEmpty {
            onEmptyBackspace?()
            return
        }
        super.deleteBackward()
    }

    override func dictationRecordingDidEnd() {
        super.dictationRecordingDidEnd()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.onDictationFinished?()
        }
    }
}

// MARK: - Thin 42pt Adaptive Light/Dark Mac Keyboard Accessory Bar

@MainActor
final class MacKeyboardAccessoryBar: UIView {
    private let onToggleModifier: (String) -> Void
    private let onSendKey: (String, String) -> Void
    private let onSendBiometricPassword: () -> Void
    private let onDismiss: () -> Void

    private var modifierButtons: [String: UIButton] = [:]
    private let biometricKeyButton = UIButton(type: .system)
    private let dismissButton = UIButton(type: .system)

    init(
        onToggleModifier: @escaping (String) -> Void,
        onSendKey: @escaping (String, String) -> Void,
        onSendBiometricPassword: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.onToggleModifier = onToggleModifier
        self.onSendKey = onSendKey
        self.onSendBiometricPassword = onSendBiometricPassword
        self.onDismiss = onDismiss
        super.init(frame: CGRect(x: 0, y: 0, width: 390, height: 42))
        autoresizingMask = [.flexibleWidth]
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
        blur.translatesAutoresizingMaskIntoConstraints = false
        addSubview(blur)

        let topBorder = UIView()
        topBorder.backgroundColor = .separator
        topBorder.translatesAutoresizingMaskIntoConstraints = false
        addSubview(topBorder)

        let scrollView = UIScrollView()
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        blur.contentView.addSubview(scrollView)

        let stack = UIStackView()
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)

        // Sticky Mac modifiers: ⌘, ⌥, ⌃
        for (title, mod, acc) in [("⌘", "cmd", "Command"), ("⌥", "opt", "Option"), ("⌃", "ctrl", "Control")] {
            let btn = makeKeyButton(title: title, minWidth: 36, accessibilityLabel: acc)
            btn.addAction(UIAction { [weak self] _ in
                self?.onToggleModifier(mod)
            }, for: .touchUpInside)
            modifierButtons[mod] = btn
            stack.addArrangedSubview(btn)
        }

        let sep = UIView()
        sep.backgroundColor = .separator
        sep.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            sep.widthAnchor.constraint(equalToConstant: 0.75),
            sep.heightAnchor.constraint(equalToConstant: 18)
        ])
        stack.addArrangedSubview(sep)

        // Optional monochrome Face ID Mac Unlock key (visible ONLY when a biometric password is saved for this Mac)
        var bioConfig = UIButton.Configuration.filled()
        bioConfig.image = UIImage(
            systemName: "key.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12.5, weight: .semibold)
        )
        bioConfig.baseBackgroundColor = .tertiarySystemFill
        bioConfig.baseForegroundColor = .label
        bioConfig.cornerStyle = .medium
        bioConfig.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 7, bottom: 4, trailing: 7)
        biometricKeyButton.configuration = bioConfig
        biometricKeyButton.translatesAutoresizingMaskIntoConstraints = false
        biometricKeyButton.isHidden = true
        biometricKeyButton.addAction(UIAction { [weak self] _ in
            self?.onSendBiometricPassword()
        }, for: .touchUpInside)
        NSLayoutConstraint.activate([
            biometricKeyButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 36),
            biometricKeyButton.heightAnchor.constraint(equalToConstant: 30)
        ])
        stack.addArrangedSubview(biometricKeyButton)

        // Essential Mac keys: Esc, Tab, ←, ↓, ↑, →
        let actionKeys: [(String, String, String, CGFloat)] = [
            ("Esc", "Escape", "Escape", 40),
            ("Tab", "Tab", "Tab", 40),
            ("←", "ArrowLeft", "ArrowLeft", 34),
            ("↓", "ArrowDown", "ArrowDown", 34),
            ("↑", "ArrowUp", "ArrowUp", 34),
            ("→", "ArrowRight", "ArrowRight", 34),
        ]
        for (title, key, code, width) in actionKeys {
            let btn = makeKeyButton(title: title, minWidth: width, accessibilityLabel: key)
            btn.addAction(UIAction { [weak self] _ in
                self?.onSendKey(key, code)
            }, for: .touchUpInside)
            stack.addArrangedSubview(btn)
        }

        // Right-side keyboard dismiss button
        var dismissConfig = UIButton.Configuration.plain()
        dismissConfig.image = UIImage(
            systemName: "keyboard.chevron.compact.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        )
        dismissConfig.baseForegroundColor = .secondaryLabel
        dismissConfig.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8)
        dismissButton.configuration = dismissConfig
        dismissButton.translatesAutoresizingMaskIntoConstraints = false
        dismissButton.addAction(UIAction { [weak self] _ in
            self?.onDismiss()
        }, for: .touchUpInside)
        blur.contentView.addSubview(dismissButton)

        NSLayoutConstraint.activate([
            blur.topAnchor.constraint(equalTo: topAnchor),
            blur.bottomAnchor.constraint(equalTo: bottomAnchor),
            blur.leadingAnchor.constraint(equalTo: leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: trailingAnchor),

            topBorder.topAnchor.constraint(equalTo: topAnchor),
            topBorder.leadingAnchor.constraint(equalTo: leadingAnchor),
            topBorder.trailingAnchor.constraint(equalTo: trailingAnchor),
            topBorder.heightAnchor.constraint(equalToConstant: 0.5),

            dismissButton.trailingAnchor.constraint(equalTo: blur.contentView.safeAreaLayoutGuide.trailingAnchor, constant: -6),
            dismissButton.centerYAnchor.constraint(equalTo: blur.contentView.centerYAnchor),
            dismissButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 40),
            dismissButton.heightAnchor.constraint(equalToConstant: 32),

            scrollView.leadingAnchor.constraint(equalTo: blur.contentView.safeAreaLayoutGuide.leadingAnchor, constant: 8),
            scrollView.trailingAnchor.constraint(equalTo: dismissButton.leadingAnchor, constant: -6),
            scrollView.topAnchor.constraint(equalTo: blur.contentView.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: blur.contentView.bottomAnchor),

            stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
        ])
    }

    private func makeKeyButton(title: String, minWidth: CGFloat, accessibilityLabel: String) -> UIButton {
        let btn = UIButton(type: .system)
        var config = UIButton.Configuration.filled()
        config.title = title
        config.baseBackgroundColor = .tertiarySystemFill
        config.baseForegroundColor = .label
        config.cornerStyle = .medium
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 7, bottom: 4, trailing: 7)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 13.5, weight: .medium)
            return out
        }
        btn.configuration = config
        btn.accessibilityLabel = accessibilityLabel
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(greaterThanOrEqualToConstant: minWidth),
            btn.heightAnchor.constraint(equalToConstant: 30)
        ])
        return btn
    }

    func syncModifiers(_ active: Set<String>) {
        for (mod, btn) in modifierButtons {
            let isOn = active.contains(mod)
            var config = btn.configuration
            config?.baseBackgroundColor = isOn ? .systemBlue : .tertiarySystemFill
            config?.baseForegroundColor = isOn ? .white : .label
            btn.configuration = config
        }
    }

    func updateBiometricKeyVisibility(isVisible: Bool) {
        if biometricKeyButton.isHidden == isVisible {
            biometricKeyButton.isHidden = !isVisible
        }
    }

    func updateAccessibility(language: AppLanguage) {
        biometricKeyButton.accessibilityLabel = KeychainStore.currentBiometricKind().unlockTitle(in: language)
        dismissButton.accessibilityLabel = L10n.tr("收起键盘", "Hide Keyboard", language: language)
    }
}
