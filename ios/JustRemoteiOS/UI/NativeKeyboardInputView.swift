import SwiftUI
import UIKit

// MARK: - Local Draft Bridge Composer Bar

struct KeyboardDraftComposerBar: View {
    @ObservedObject var client: RemoteClient
    @Binding var isActive: Bool
    var hasBiometricPassword: Bool
    var language: AppLanguage
    var onManualDismiss: (() -> Void)?

    @State private var draftText = ""
    @State private var hasMarkedText = false
    @State private var measuredTextHeight: CGFloat = 26
    @State private var commitTrigger: DraftCommitTrigger?

    struct DraftCommitTrigger: Equatable {
        enum Action: Equatable { case insert, submit, clear }
        let id = UUID()
        let action: Action
    }

    private var hasDraftContent: Bool { !draftText.isEmpty || hasMarkedText }

    var body: some View {
        InputComposerShell(expandsToFillWidth: true) {
            ZStack(alignment: .leading) {
                if !hasDraftContent {
                    Text(L10n.tr("输入或语音…", "Type or dictate…", language: language))
                        .font(.subheadline.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                        .padding(.horizontal, 2).allowsHitTesting(false)
                }
                NativeKeyboardInputView(
                    client: client, isActive: $isActive, draftText: $draftText, hasMarkedText: $hasMarkedText,
                    measuredHeight: $measuredTextHeight, commitTrigger: $commitTrigger,
                    hasBiometricPassword: hasBiometricPassword, language: language, onManualDismiss: onManualDismiss
                )
                .frame(minWidth: 0, maxWidth: .infinity).frame(height: min(max(measuredTextHeight, 26), 84))
            }
            .frame(minHeight: 32)
        } actions: {
            if hasDraftContent {
                FloatingCircleIconButton.dismiss(accessibilityLabel: L10n.tr("清空草稿", "Clear Draft", language: language)) {
                    HapticFeedback.selection(); commitTrigger = DraftCommitTrigger(action: .clear)
                }
                FloatingCircleIconButton.secondary(systemImage: "arrow.up", accessibilityLabel: L10n.tr("填入文字", "Insert Text", language: language)) {
                    commitTrigger = DraftCommitTrigger(action: .insert)
                }
                FloatingCircleIconButton.primary(systemImage: "return", accessibilityLabel: L10n.tr("填入并发送", "Insert & Send", language: language)) {
                    commitTrigger = DraftCommitTrigger(action: .submit)
                }
            } else {
                FloatingCircleIconButton.secondary(systemImage: "arrow.up", foreground: .secondary,
                                                   accessibilityLabel: L10n.tr("填入文字", "Insert Text", language: language)) {}
                    .disabled(true)
            }
        }
        .animation(.easeInOut, value: hasDraftContent)
    }
}

// MARK: - Local Draft Native Keyboard Bridge

struct NativeKeyboardInputView: UIViewRepresentable {
    @ObservedObject var client: RemoteClient
    @Binding var isActive: Bool
    @Binding var draftText: String
    @Binding var hasMarkedText: Bool
    @Binding var measuredHeight: CGFloat
    @Binding var commitTrigger: KeyboardDraftComposerBar.DraftCommitTrigger?
    var hasBiometricPassword: Bool
    var language: AppLanguage
    var onManualDismiss: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(client: client, isActiveBinding: $isActive, onManualDismiss: onManualDismiss) }

    private func bindDraftCallback(to coordinator: Coordinator) {
        coordinator.onDraftStateChange = { text, marked, height in
            DispatchQueue.main.async {
                if draftText != text { draftText = text }
                if hasMarkedText != marked { hasMarkedText = marked }
                let clamped = min(max(height, 26), 84)
                if abs(measuredHeight - clamped) > 0.5 { measuredHeight = clamped }
            }
        }
    }

    func makeUIView(context: Context) -> RemoteNativeTextView {
        let tv = RemoteNativeTextView()
        bindDraftCallback(to: context.coordinator)
        context.coordinator.attach(textView: tv)
        let accessory = MacKeyboardAccessoryBar(
            onToggleModifier: { [weak c = context.coordinator] in c?.toggleModifier($0) },
            onSendKey: { [weak c = context.coordinator] k, code in c?.sendAccessoryKey(key: k, code: code) },
            onSendBiometricPassword: { [weak c = context.coordinator] in c?.triggerBiometricUnlock() },
            onDismiss: { [weak c = context.coordinator] in c?.dismissKeyboard() }
        )
        accessory.updateBiometricKeyVisibility(isVisible: hasBiometricPassword)
        accessory.updateAccessibility(language: language)
        tv.inputAccessoryView = accessory
        context.coordinator.accessoryBar = accessory
        return tv
    }

    func updateUIView(_ uiView: RemoteNativeTextView, context: Context) {
        let c = context.coordinator
        c.client = client; c.isActiveBinding = $isActive; c.onManualDismiss = onManualDismiss
        bindDraftCallback(to: c)
        c.accessoryBar?.updateBiometricKeyVisibility(isVisible: hasBiometricPassword)
        c.accessoryBar?.updateAccessibility(language: language)

        if let trigger = commitTrigger, c.lastHandledTriggerID != trigger.id {
            c.lastHandledTriggerID = trigger.id
            switch trigger.action {
            case .insert: c.commitDraft(submit: false)
            case .submit: c.commitDraft(submit: true)
            case .clear: c.clearDraft()
            }
            DispatchQueue.main.async { if commitTrigger?.id == trigger.id { commitTrigger = nil } }
        }
        if isActive {
            if !uiView.isFirstResponder {
                DispatchQueue.main.async { if self.isActive, uiView.window != nil, !uiView.isFirstResponder { uiView.becomeFirstResponder() } }
            }
        } else if uiView.isFirstResponder {
            DispatchQueue.main.async { c.clearStickyModifiers(); c.clearBuffer(uiView); uiView.resignFirstResponder() }
        }
    }

    static func fittedSize(for proposal: ProposedViewSize, textView: RemoteNativeTextView) -> CGSize {
        let width = proposal.width ?? max(textView.bounds.width, 1)
        let minH = ceil((textView.font?.lineHeight ?? 18) + textView.textContainerInset.top + textView.textContainerInset.bottom)
        let rawH = textView.sizeThatFits(CGSize(width: max(width, 1), height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: min(max(rawH, minH), 84))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: RemoteNativeTextView, context: Context) -> CGSize? {
        let size = Self.fittedSize(for: proposal, textView: uiView)
        let shouldScroll = uiView.sizeThatFits(CGSize(width: max(size.width, 1), height: .greatestFiniteMagnitude)).height > 84
        if uiView.isScrollEnabled != shouldScroll { uiView.isScrollEnabled = shouldScroll }
        return size
    }

    static func dismantleUIView(_ uiView: RemoteNativeTextView, coordinator: Coordinator) {
        uiView.delegate = nil; coordinator.clearStickyModifiers(); coordinator.clearBuffer(uiView)
        uiView.inputAccessoryView = nil; uiView.reloadInputViews(); uiView.resignFirstResponder()
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var client: RemoteClient
        var isActiveBinding: Binding<Bool>
        var onManualDismiss: (() -> Void)?
        var onDraftStateChange: ((String, Bool, CGFloat) -> Void)?
        var onTextSent: ((String, Bool) -> Void)?
        var onKeyComboSent: ((String, String, [String]) -> Void)?
        var lastHandledTriggerID: UUID?
        weak var textView: RemoteNativeTextView?
        weak var accessoryBar: MacKeyboardAccessoryBar?
        private(set) var stickyModifiers: Set<String> = []

        init(client: RemoteClient, isActiveBinding: Binding<Bool>, onManualDismiss: (() -> Void)? = nil) {
            self.client = client; self.isActiveBinding = isActiveBinding; self.onManualDismiss = onManualDismiss; super.init()
        }

        func attach(textView tv: RemoteNativeTextView) {
            tv.delegate = self
            tv.onEmptyBackspace = { [weak self] in self?.handleEmptyBackspace() }
            tv.onDraftChanged = { [weak self, weak tv] in if let tv { self?.notifyDraftChanged(tv) } }
            tv.onInterceptStickyMarkedText = { [weak self] in self?.interceptStickyShortcutIfNeeded($0) ?? false }
            textView = tv
        }

        func toggleModifier(_ mod: String) {
            HapticFeedback.selection()
            if stickyModifiers.contains(mod) { stickyModifiers.remove(mod) } else { stickyModifiers.insert(mod) }
            accessoryBar?.syncModifiers(stickyModifiers)
        }

        func sendAccessoryKey(key: String, code: String) {
            HapticFeedback.light(); emitKeyCombo(key: key, code: code, modifiers: Array(stickyModifiers)); clearStickyModifiers()
        }

        func handleEmptyBackspace() { sendAccessoryKey(key: "Backspace", code: "Backspace") }
        private func sendReturnDirect() { sendAccessoryKey(key: "Enter", code: "Enter") }

        private func emitKeyCombo(key: String, code: String, modifiers: [String]) {
            client.sendKeyCombo(key: key, code: code, modifiers: modifiers); onKeyComboSent?(key, code, modifiers)
        }

        func commitDraft(submit: Bool) {
            guard let tv = textView else { return }
            if tv.markedTextRange != nil { tv.unmarkText() }
            let content = tv.text ?? ""
            guard !content.isEmpty else { if submit { sendReturnDirect() }; return }
            clearBuffer(tv); HapticFeedback.light()
            client.sendText(content, submit: submit); onTextSent?(content, submit)
        }

        func clearDraft() { if let tv = textView { clearBuffer(tv) } }

        func dismissKeyboard() {
            HapticFeedback.selection(); clearStickyModifiers(); onManualDismiss?()
            if isActiveBinding.wrappedValue { isActiveBinding.wrappedValue = false }
            if let tv = textView { clearBuffer(tv); tv.resignFirstResponder() }
        }

        func clearStickyModifiers() {
            guard !stickyModifiers.isEmpty else { return }
            stickyModifiers.removeAll(); accessoryBar?.syncModifiers(stickyModifiers)
        }

        func triggerBiometricUnlock() {
            HapticFeedback.light(); let rc = client; Task { @MainActor in await rc.sendBiometricPassword(submit: false) }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            clearStickyModifiers(); clearBuffer(textView)
            if isActiveBinding.wrappedValue {
                onManualDismiss?(); DispatchQueue.main.async { self.isActiveBinding.wrappedValue = false }
            }
        }

        @discardableResult
        func interceptStickyShortcutIfNeeded(_ text: String) -> Bool {
            guard !stickyModifiers.isEmpty, text.count == 1, text.unicodeScalars.allSatisfy(\.isASCII) else { return false }
            let result = NativeKeyboardRouter.route(committed: text, stickyModifiers: Array(stickyModifiers))
            let combos: [(String, String, [String])] = result.events.compactMap {
                if case .keyCombo(let k, let c, let m) = $0 { return (k, c, m) }; return nil
            }
            guard !combos.isEmpty else { return false }
            HapticFeedback.light()
            combos.forEach { emitKeyCombo(key: $0.0, code: $0.1, modifiers: $0.2) }
            if result.shouldClearStickyModifiers { clearStickyModifiers() }
            return true
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            if !stickyModifiers.isEmpty, text.count == 1, text.unicodeScalars.allSatisfy(\.isASCII) {
                if interceptStickyShortcutIfNeeded(text) { return false }
                clearStickyModifiers()
            }
            if text == "\n", !Self.hasNonEmptyMarkedText(in: textView) {
                if (textView.text ?? "").isEmpty { sendReturnDirect() } else { commitDraft(submit: true) }
                return false
            }
            return true
        }

        func textViewDidChange(_ textView: UITextView) { notifyDraftChanged(textView) }

        func notifyDraftChanged(_ textView: UITextView) {
            let fitting = textView.sizeThatFits(CGSize(width: max(textView.bounds.width, 180), height: .greatestFiniteMagnitude)).height
            let scroll = fitting > 84
            if textView.isScrollEnabled != scroll { textView.isScrollEnabled = scroll }
            onDraftStateChange?(textView.text ?? "", Self.hasNonEmptyMarkedText(in: textView), fitting)
        }

        func clearBuffer(_ textView: UITextView) {
            if textView.markedTextRange != nil { textView.unmarkText() }
            if !(textView.text ?? "").isEmpty { textView.text = "" }
            notifyDraftChanged(textView)
        }

        static func hasNonEmptyMarkedText(in textView: UITextView) -> Bool {
            textView.markedTextRange.map { !(textView.text(in: $0) ?? "").isEmpty } ?? false
        }
    }
}

// MARK: - Local Draft UITextView

@MainActor
final class RemoteNativeTextView: UITextView {
    var onEmptyBackspace: (() -> Void)?
    var onDraftChanged: (() -> Void)?
    var onInterceptStickyMarkedText: ((String) -> Bool)?

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        backgroundColor = .clear; textColor = .label; font = .systemFont(ofSize: 15, weight: .medium)
        textContainerInset = UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        self.textContainer.lineFragmentPadding = 2; self.textContainer.widthTracksTextView = true; self.textContainer.lineBreakMode = .byWordWrapping
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal); setContentHuggingPriority(.defaultLow, for: .horizontal)
        isScrollEnabled = false; autocorrectionType = .default; autocapitalizationType = .none
        smartQuotesType = .no; smartDashesType = .no; smartInsertDeleteType = .no; spellCheckingType = .no
        keyboardType = .default; returnKeyType = .send
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func insertText(_ text: String) { super.insertText(text); onDraftChanged?() }
    override func replace(_ range: UITextRange, withText text: String) { super.replace(range, withText: text); onDraftChanged?() }
    override func unmarkText() { super.unmarkText(); onDraftChanged?() }

    override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        if let markedText, onInterceptStickyMarkedText?(markedText) == true {
            if markedTextRange != nil { super.setMarkedText("", selectedRange: NSRange(location: 0, length: 0)); super.unmarkText() }
            if isFirstResponder {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isFirstResponder, self.markedTextRange == nil else { return }
                    self.inputDelegate?.selectionWillChange(self); self.inputDelegate?.textWillChange(self)
                    self.inputDelegate?.textDidChange(self); self.inputDelegate?.selectionDidChange(self)
                }
            }
            return
        }
        super.setMarkedText(markedText, selectedRange: selectedRange); onDraftChanged?()
    }

    override func deleteBackward() {
        if NativeKeyboardInputView.Coordinator.hasNonEmptyMarkedText(in: self) || !(text ?? "").isEmpty {
            super.deleteBackward(); onDraftChanged?(); return
        }
        if markedTextRange != nil { super.unmarkText() }
        onEmptyBackspace?()
    }
}

// MARK: - 42pt Adaptive Mac Keyboard Accessory Bar

@MainActor
final class MacKeyboardAccessoryBar: UIView {
    struct ActionKeySpec: Equatable, Sendable {
        let title, key, code, accessibilityLabel: String
        let minWidth: CGFloat
        init(title: String, code: String, accessibilityLabel: String? = nil, minWidth: CGFloat = 32) {
            self.title = title; self.key = ANSIKeyMap.keyForCode(code) ?? code; self.code = code
            self.accessibilityLabel = accessibilityLabel ?? title; self.minWidth = minWidth
        }
    }

    enum ActionKeyGroup: Equatable, Sendable { case navigation, command, controlOrOption }

    nonisolated static func keyGroup(for modifiers: Set<String>) -> ActionKeyGroup {
        modifiers.contains("cmd") ? .command : ((modifiers.contains("ctrl") || modifiers.contains("opt")) ? .controlOrOption : .navigation)
    }

    nonisolated static func actionKeys(for group: ActionKeyGroup) -> [ActionKeySpec] {
        switch group {
        case .navigation:
            return [ActionKeySpec(title: "Esc", code: "Escape", accessibilityLabel: "Escape", minWidth: 38),
                    ActionKeySpec(title: "Tab", code: "Tab", minWidth: 38),
                    ActionKeySpec(title: "←", code: "ArrowLeft", accessibilityLabel: "Left Arrow"),
                    ActionKeySpec(title: "↓", code: "ArrowDown", accessibilityLabel: "Down Arrow"),
                    ActionKeySpec(title: "↑", code: "ArrowUp", accessibilityLabel: "Up Arrow"),
                    ActionKeySpec(title: "→", code: "ArrowRight", accessibilityLabel: "Right Arrow")]
        case .command:
            return ["C", "V", "A", "Z", "X", "S", "F", "W", "T", "R"].map { ActionKeySpec(title: $0, code: "Key\($0)") }
                + [ActionKeySpec(title: "Space", code: "Space", minWidth: 52), ActionKeySpec(title: "Tab", code: "Tab", minWidth: 38),
                   ActionKeySpec(title: "←", code: "ArrowLeft", accessibilityLabel: "Left Arrow"),
                   ActionKeySpec(title: "→", code: "ArrowRight", accessibilityLabel: "Right Arrow")]
        case .controlOrOption:
            return [ActionKeySpec(title: "←", code: "ArrowLeft", accessibilityLabel: "Left Arrow"),
                    ActionKeySpec(title: "↓", code: "ArrowDown", accessibilityLabel: "Down Arrow"),
                    ActionKeySpec(title: "↑", code: "ArrowUp", accessibilityLabel: "Up Arrow"),
                    ActionKeySpec(title: "→", code: "ArrowRight", accessibilityLabel: "Right Arrow"),
                    ActionKeySpec(title: "Space", code: "Space", minWidth: 52), ActionKeySpec(title: "Tab", code: "Tab", minWidth: 38),
                    ActionKeySpec(title: "C", code: "KeyC"), ActionKeySpec(title: "D", code: "KeyD"),
                    ActionKeySpec(title: "Esc", code: "Escape", accessibilityLabel: "Escape", minWidth: 38)]
        }
    }

    private let onToggleModifier: (String) -> Void
    private let onSendKey: (String, String) -> Void
    private let onSendBiometricPassword: () -> Void
    private let onDismiss: () -> Void

    private var modifierButtons: [String: UIButton] = [:]
    private let actionScrollView = UIScrollView(), actionStack = UIStackView()
    private var dynamicActionButtons: [UIButton] = []
    private let biometricKeyButton = UIButton(type: .system), dismissButton = UIButton(type: .system)
    private var isBiometricKeyAvailable = false
    private(set) var activeKeyGroup: ActionKeyGroup = .navigation

    var visibleActionTitles: [String] { dynamicActionButtons.compactMap { $0.configuration?.title } }
    var measuredLayoutFrames: (modifiers: [String: CGRect], actions: [(title: String, frame: CGRect)], scrollView: CGRect, dismiss: CGRect) {
        (modifierButtons.mapValues(\.frame), dynamicActionButtons.map { ($0.configuration?.title ?? "", $0.frame) }, actionScrollView.frame, dismissButton.frame)
    }

    init(onToggleModifier: @escaping (String) -> Void, onSendKey: @escaping (String, String) -> Void,
         onSendBiometricPassword: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        self.onToggleModifier = onToggleModifier; self.onSendKey = onSendKey
        self.onSendBiometricPassword = onSendBiometricPassword; self.onDismiss = onDismiss
        super.init(frame: CGRect(x: 0, y: 0, width: 390, height: 42))
        autoresizingMask = [.flexibleWidth]
        setupUI()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupUI() {
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
        blur.translatesAutoresizingMaskIntoConstraints = false; addSubview(blur)
        let topBorder = UIView(); topBorder.backgroundColor = .separator; topBorder.translatesAutoresizingMaskIntoConstraints = false; addSubview(topBorder)

        let modifierStack = UIStackView(); modifierStack.axis = .horizontal; modifierStack.alignment = .center; modifierStack.spacing = 4
        modifierStack.translatesAutoresizingMaskIntoConstraints = false
        modifierStack.setContentHuggingPriority(.required, for: .horizontal); modifierStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        blur.contentView.addSubview(modifierStack)

        for (title, mod, acc) in [("⌘", "cmd", "Command"), ("⌥", "opt", "Option"), ("⌃", "ctrl", "Control"), ("⇧", "shift", "Shift")] {
            let btn = makeKeyButton(title: title, width: 32, accessibilityLabel: acc)
            btn.addAction(UIAction { [weak self] _ in self?.onToggleModifier(mod) }, for: .touchUpInside)
            modifierButtons[mod] = btn; modifierStack.addArrangedSubview(btn)
        }

        let sep = UIView(); sep.backgroundColor = .separator; sep.translatesAutoresizingMaskIntoConstraints = false; blur.contentView.addSubview(sep)
        actionScrollView.showsHorizontalScrollIndicator = false; actionScrollView.alwaysBounceHorizontal = false; actionScrollView.translatesAutoresizingMaskIntoConstraints = false
        actionScrollView.setContentHuggingPriority(.defaultLow, for: .horizontal); actionScrollView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        blur.contentView.addSubview(actionScrollView)

        actionStack.axis = .horizontal; actionStack.alignment = .center; actionStack.spacing = 5; actionStack.translatesAutoresizingMaskIntoConstraints = false
        actionScrollView.addSubview(actionStack)

        var bioCfg = UIButton.Configuration.filled()
        bioCfg.buttonSize = .small; bioCfg.image = UIImage(systemName: "key.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12.5, weight: .semibold))
        bioCfg.baseBackgroundColor = .tertiarySystemFill; bioCfg.baseForegroundColor = .label; bioCfg.cornerStyle = .medium
        bioCfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 7, bottom: 4, trailing: 7)
        biometricKeyButton.configuration = bioCfg; biometricKeyButton.translatesAutoresizingMaskIntoConstraints = false
        biometricKeyButton.setContentHuggingPriority(.required, for: .horizontal); biometricKeyButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        biometricKeyButton.isHidden = true
        biometricKeyButton.addAction(UIAction { [weak self] _ in self?.onSendBiometricPassword() }, for: .touchUpInside)
        NSLayoutConstraint.activate([biometricKeyButton.widthAnchor.constraint(equalToConstant: 36), biometricKeyButton.heightAnchor.constraint(equalToConstant: 30)])
        actionStack.addArrangedSubview(biometricKeyButton)
        rebuildActionKeys(for: .navigation)

        var dismissCfg = UIButton.Configuration.plain()
        dismissCfg.image = UIImage(systemName: "keyboard.chevron.compact.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        dismissCfg.baseForegroundColor = .secondaryLabel; dismissCfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8)
        dismissButton.configuration = dismissCfg; dismissButton.translatesAutoresizingMaskIntoConstraints = false
        dismissButton.setContentHuggingPriority(.required, for: .horizontal); dismissButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        dismissButton.addAction(UIAction { [weak self] _ in self?.onDismiss() }, for: .touchUpInside)
        blur.contentView.addSubview(dismissButton)

        NSLayoutConstraint.activate([
            blur.topAnchor.constraint(equalTo: topAnchor), blur.bottomAnchor.constraint(equalTo: bottomAnchor),
            blur.leadingAnchor.constraint(equalTo: leadingAnchor), blur.trailingAnchor.constraint(equalTo: trailingAnchor),
            topBorder.topAnchor.constraint(equalTo: topAnchor), topBorder.leadingAnchor.constraint(equalTo: leadingAnchor),
            topBorder.trailingAnchor.constraint(equalTo: trailingAnchor), topBorder.heightAnchor.constraint(equalToConstant: 0.5),
            modifierStack.leadingAnchor.constraint(equalTo: blur.contentView.leadingAnchor, constant: 8),
            modifierStack.centerYAnchor.constraint(equalTo: blur.contentView.centerYAnchor),
            sep.leadingAnchor.constraint(equalTo: modifierStack.trailingAnchor, constant: 5), sep.centerYAnchor.constraint(equalTo: blur.contentView.centerYAnchor),
            sep.widthAnchor.constraint(equalToConstant: 0.75), sep.heightAnchor.constraint(equalToConstant: 18),
            dismissButton.trailingAnchor.constraint(equalTo: blur.contentView.trailingAnchor, constant: -6),
            dismissButton.centerYAnchor.constraint(equalTo: blur.contentView.centerYAnchor),
            dismissButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 36), dismissButton.heightAnchor.constraint(equalToConstant: 32),
            actionScrollView.leadingAnchor.constraint(equalTo: sep.trailingAnchor, constant: 6),
            actionScrollView.trailingAnchor.constraint(equalTo: dismissButton.leadingAnchor, constant: -4),
            actionScrollView.topAnchor.constraint(equalTo: blur.contentView.topAnchor), actionScrollView.bottomAnchor.constraint(equalTo: blur.contentView.bottomAnchor),
            actionStack.leadingAnchor.constraint(equalTo: actionScrollView.contentLayoutGuide.leadingAnchor),
            actionStack.trailingAnchor.constraint(equalTo: actionScrollView.contentLayoutGuide.trailingAnchor),
            actionStack.topAnchor.constraint(equalTo: actionScrollView.contentLayoutGuide.topAnchor),
            actionStack.bottomAnchor.constraint(equalTo: actionScrollView.contentLayoutGuide.bottomAnchor),
            actionStack.heightAnchor.constraint(equalTo: actionScrollView.frameLayoutGuide.heightAnchor)
        ])
    }

    private func rebuildActionKeys(for group: ActionKeyGroup) {
        activeKeyGroup = group
        dynamicActionButtons.forEach { actionStack.removeArrangedSubview($0); $0.removeFromSuperview() }
        dynamicActionButtons.removeAll()
        biometricKeyButton.isHidden = !(isBiometricKeyAvailable && group == .navigation)
        for spec in Self.actionKeys(for: group) {
            let btn = makeKeyButton(title: spec.title, width: spec.minWidth, accessibilityLabel: spec.accessibilityLabel)
            btn.addAction(UIAction { [weak self] _ in self?.onSendKey(spec.key, spec.code) }, for: .touchUpInside)
            dynamicActionButtons.append(btn); actionStack.addArrangedSubview(btn)
        }
        actionScrollView.setContentOffset(.zero, animated: false)
    }

    private func makeKeyButton(title: String, width: CGFloat, accessibilityLabel: String) -> UIButton {
        let btn = UIButton(type: .system)
        var cfg = UIButton.Configuration.filled()
        cfg.buttonSize = .small; cfg.title = title; cfg.baseBackgroundColor = .tertiarySystemFill; cfg.baseForegroundColor = .label
        cfg.cornerStyle = .medium; cfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 5, bottom: 4, trailing: 5)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { var o = $0; o.font = .systemFont(ofSize: 13.5, weight: .medium); return o }
        btn.configuration = cfg; btn.accessibilityLabel = accessibilityLabel; btn.translatesAutoresizingMaskIntoConstraints = false
        btn.setContentHuggingPriority(.required, for: .horizontal); btn.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([btn.widthAnchor.constraint(equalToConstant: width), btn.heightAnchor.constraint(equalToConstant: 30)])
        return btn
    }

    func syncModifiers(_ active: Set<String>) {
        for (mod, btn) in modifierButtons {
            let on = active.contains(mod)
            var cfg = btn.configuration
            cfg?.baseBackgroundColor = on ? .systemBlue : .tertiarySystemFill
            cfg?.baseForegroundColor = on ? .white : .label
            btn.configuration = cfg
        }
        let next = Self.keyGroup(for: active)
        if next != activeKeyGroup { rebuildActionKeys(for: next) }
    }

    func updateBiometricKeyVisibility(isVisible: Bool) {
        isBiometricKeyAvailable = isVisible
        biometricKeyButton.isHidden = !(isVisible && activeKeyGroup == .navigation)
    }

    func updateAccessibility(language: AppLanguage) {
        biometricKeyButton.accessibilityLabel = KeychainStore.currentBiometricKind().unlockTitle(in: language)
        dismissButton.accessibilityLabel = L10n.tr("收起键盘", "Hide Keyboard", language: language)
    }
}
