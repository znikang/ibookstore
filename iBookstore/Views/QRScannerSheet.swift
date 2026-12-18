import SwiftUI
import AVFoundation
import VisionKit

/// 用相機掃 QR Code 的畫面。掃到第一個 QR Code 就回傳內容並關閉。
struct QRScannerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onScan: (String) -> Void

    @State private var cameraAllowed: Bool? = nil

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("掃描書單 QR Code")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }
                    }
                }
        }
        .task { cameraAllowed = await Self.requestCameraAccess() }
    }

    @ViewBuilder
    private var content: some View {
        switch cameraAllowed {
        case nil:
            ProgressView()
        case false?:
            ContentUnavailableView {
                Label("沒有相機權限", systemImage: "camera.fill")
            } description: {
                Text("請到「設定 → I我家書架」打開相機權限。也可以直接用 iPhone 的相機 App 掃 QR Code。")
            } actions: {
                Button("打開設定") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            }
        case true?:
            if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                QRScannerView { code in
                    onScan(code)
                    dismiss()
                }
                .ignoresSafeArea(edges: .bottom)
                .overlay(alignment: .bottom) {
                    Text("對準書單後台「設定卡」上的 QR Code")
                        .font(.footnote.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 40)
                }
            } else {
                ContentUnavailableView("這台裝置不支援掃描",
                                       systemImage: "qrcode.viewfinder",
                                       description: Text("請改用 iPhone 的相機 App 掃 QR Code，或在設定頁手動輸入書單網址。"))
            }
        }
    }

    private static func requestCameraAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }
}

/// VisionKit 的即時掃描器（iOS 16+）。
private struct QRScannerView: UIViewControllerRepresentable {
    let onFound: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFound: onFound) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        if !scanner.isScanning {
            try? scanner.startScanning()
        }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        private let onFound: (String) -> Void
        private var finished = false

        init(onFound: @escaping (String) -> Void) {
            self.onFound = onFound
        }

        func dataScanner(_ dataScanner: DataScannerViewController,
                         didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            guard !finished else { return }
            for item in addedItems {
                if case .barcode(let barcode) = item, let value = barcode.payloadStringValue {
                    finished = true
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    onFound(value)
                    return
                }
            }
        }
    }
}
