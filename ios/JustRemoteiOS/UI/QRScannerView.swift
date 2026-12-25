import AVFoundation
import SwiftUI
import UIKit
import VisionKit

private enum CameraUnavailableReason {
    case unsupported
    case permissionDenied
    case startFailed

    func message(in language: AppLanguage) -> String {
        switch self {
        case .unsupported:
            return L10n.tr(
                "当前设备暂不支持相机扫码，请粘贴配对链接或手动输入地址。",
                "QR scanning is unavailable on this device. Paste a pairing link or enter the address manually.",
                language: language
            )
        case .permissionDenied:
            return L10n.tr(
                "请在“设置 > 轻远控”中允许访问相机，或手动输入地址。",
                "Allow camera access in Settings > JustRemote, or enter the address manually.",
                language: language
            )
        case .startFailed:
            return L10n.tr(
                "无法启动相机，请重试或手动输入地址。",
                "Unable to start the camera. Try again or enter the address manually.",
                language: language
            )
        }
    }
}

struct QRScannerSheetView: View {
    var language: AppLanguage = .system
    let onScanned: (String) -> Void
    let onManualEntry: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var torchEnabled = false
    @State private var unavailableReason: CameraUnavailableReason? = Self.initialUnavailableReason()

    private var hasTorch: Bool {
        AVCaptureDevice.default(for: .video)?.hasTorch == true
    }

    private static func initialUnavailableReason() -> CameraUnavailableReason? {
        if !DataScannerViewController.isSupported {
            return .unsupported
        }
        if !DataScannerViewController.isAvailable {
            return .permissionDenied
        }
        return nil
    }

    var body: some View {
        ZStack {
            if let reason = unavailableReason {
                NavigationStack {
                    ContentUnavailableView {
                        Label(L10n.tr("相机暂不可用", "Camera Unavailable", language: language), systemImage: "camera.fill")
                    } description: {
                        Text(reason.message(in: language))
                    } actions: {
                        if reason == .permissionDenied,
                           let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                            Button {
                                openURL(settingsURL)
                            } label: {
                                Label(L10n.tr("打开设置", "Open Settings", language: language), systemImage: "gear")
                            }
                            .buttonStyle(.borderedProminent)
                        }

                        PasteButton(payloadType: String.self) { strings in
                            if let first = strings.first?.trimmingCharacters(in: .whitespacesAndNewlines),
                               !first.isEmpty {
                                onScanned(first)
                                dismiss()
                            }
                        }
                        .buttonBorderShape(.capsule)

                        Button(L10n.tr("手动连接", "Manual Connect", language: language)) {
                            dismiss()
                            onManualEntry()
                        }
                        .buttonStyle(.bordered)
                    }
                    .navigationTitle(L10n.tr("扫码配对", "Scan QR Code", language: language))
                    .navigationBarTitleDisplayMode(.inline)
                    .sheetCloseToolbar(language: language) { dismiss() }
                }
            } else {
                VisionQRScannerRepresentable(
                    onScanned: { code in
                        setTorch(enabled: false)
                        HapticFeedback.trigger(.success)
                        onScanned(code)
                        dismiss()
                    },
                    onUnavailable: { reason in
                        setTorch(enabled: false)
                        unavailableReason = reason
                    }
                )
                .ignoresSafeArea()
                .onDisappear {
                    setTorch(enabled: false)
                }

                scannerOverlay
            }
        }
        .background(Color.black)
    }

    private var scannerOverlay: some View {
        VStack(spacing: 0) {
            HStack {
                scannerCircleButton(
                    systemImage: "xmark",
                    accessibilityLabel: L10n.tr("关闭扫码", "Close Scanner", language: language)
                ) {
                    setTorch(enabled: false)
                    dismiss()
                }

                Spacer()

                if hasTorch {
                    scannerCircleButton(
                        systemImage: torchEnabled ? "flashlight.on.fill" : "flashlight.off.fill",
                        foreground: torchEnabled ? .yellow : .white,
                        accessibilityLabel: torchEnabled
                            ? L10n.tr("关闭闪光灯", "Turn Off Torch", language: language)
                            : L10n.tr("打开闪光灯", "Turn On Torch", language: language)
                    ) {
                        torchEnabled.toggle()
                        setTorch(enabled: torchEnabled)
                        HapticFeedback.selection()
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)

            Spacer()

            GlassStatusPill(
                text: L10n.tr("扫描 Mac 上的二维码", "Scan QR Code on Your Mac", language: language),
                font: .subheadline.weight(.medium),
                textColor: .white
            )
            .padding(.bottom, 14)

            scannerCircleButton(
                systemImage: "keyboard",
                accessibilityLabel: L10n.tr("手动连接", "Manual Connect", language: language)
            ) {
                setTorch(enabled: false)
                dismiss()
                onManualEntry()
            }
            .padding(.bottom, 34)
        }
        .environment(\.colorScheme, .dark)
    }

    private func scannerCircleButton(
        systemImage: String,
        foreground: Color = .white,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.callout.weight(.semibold))
                .foregroundStyle(foreground)
                .frame(width: JustUI.touchTarget, height: JustUI.touchTarget)
                .adaptiveGlass(in: Circle(), interactive: true)
        }
        .accessibilityLabel(accessibilityLabel)
    }

    private func setTorch(enabled: Bool) {
        guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            let target: AVCaptureDevice.TorchMode = enabled ? .on : .off
            if device.isTorchModeSupported(target) {
                device.torchMode = target
            }
        } catch {
            // Camera hardware locked by another session; never unlock without holding the lock.
        }
    }
}

// MARK: - Native Apple VisionKit `DataScannerViewController` Bridge

private struct VisionQRScannerRepresentable: UIViewControllerRepresentable {
    let onScanned: (String) -> Void
    let onUnavailable: (CameraUnavailableReason) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onScanned: onScanned, onUnavailable: onUnavailable)
    }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .fast,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: true,
            isPinchToZoomEnabled: true,
            isGuidanceEnabled: false,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        DispatchQueue.main.async {
            context.coordinator.startScanningIfNeeded(scanner)
        }
        return scanner
    }

    func updateUIViewController(_ uiViewController: DataScannerViewController, context: Context) {
        context.coordinator.onScanned = onScanned
        context.coordinator.onUnavailable = onUnavailable
        context.coordinator.startScanningIfNeeded(uiViewController)
    }

    static func dismantleUIViewController(_ uiViewController: DataScannerViewController, coordinator: Coordinator) {
        if uiViewController.isScanning {
            uiViewController.stopScanning()
        }
    }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onScanned: (String) -> Void
        var onUnavailable: (CameraUnavailableReason) -> Void
        private var didDeliverResult = false

        init(
            onScanned: @escaping (String) -> Void,
            onUnavailable: @escaping (CameraUnavailableReason) -> Void
        ) {
            self.onScanned = onScanned
            self.onUnavailable = onUnavailable
        }

        func startScanningIfNeeded(_ scanner: DataScannerViewController) {
            guard !didDeliverResult, !scanner.isScanning, scanner.view.window != nil else { return }
            do {
                try scanner.startScanning()
            } catch {
                onUnavailable(.startFailed)
            }
        }

        func dataScanner(
            _ dataScanner: DataScannerViewController,
            didAdd addedItems: [RecognizedItem],
            allItems: [RecognizedItem]
        ) {
            handleItems(addedItems, from: dataScanner)
        }

        func dataScanner(
            _ dataScanner: DataScannerViewController,
            didUpdate updatedItems: [RecognizedItem],
            allItems: [RecognizedItem]
        ) {
            handleItems(updatedItems, from: dataScanner)
        }

        func dataScanner(
            _ dataScanner: DataScannerViewController,
            becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable
        ) {
            switch error {
            case .cameraRestricted:
                onUnavailable(.permissionDenied)
            case .unsupported:
                onUnavailable(.unsupported)
            @unknown default:
                onUnavailable(.startFailed)
            }
        }

        private func handleItems(_ items: [RecognizedItem], from scanner: DataScannerViewController) {
            guard !didDeliverResult else { return }
            for item in items {
                if case .barcode(let barcode) = item,
                   let raw = barcode.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !raw.isEmpty {
                    didDeliverResult = true
                    scanner.stopScanning()
                    onScanned(raw)
                    return
                }
            }
        }
    }
}
