import AVFoundation
import SwiftUI
import VisionKit

struct TVLoginCamera: View {
    private enum Status { case checking, unsupported, denied, restricted, unavailable, ready }

    let onScan: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @State private var status = Status.checking

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("登录 Apple TV").font(Cinema.heading(29)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.body.weight(.medium))
                        .frame(width: 44, height: 44)
                        .background(Cinema.wash, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("取消")
            }
            switch status {
            case .checking, .ready:
                Text("扫描电视上的 Row 9 登录二维码")
                    .font(.subheadline).foregroundStyle(Cinema.quiet)
                viewfinder
                    .frame(maxWidth: verticalSize == .compact ? 220 : .infinity)
                    .frame(maxWidth: .infinity)
                    .padding(.top, verticalSize == .compact ? 6 : 18)
            case .unsupported, .restricted, .unavailable:
                Text(status == .unsupported ? "此设备不支持扫码" : "相机不可用")
                    .font(.headline).padding(.top, 16)
                Text("也可以在 Apple TV 上手动登录。")
                    .font(.subheadline).foregroundStyle(Cinema.quiet)
                if status == .unavailable {
                    Button("重试") { checkCamera() }.frame(minHeight: 44)
                }
            case .denied:
                Text("请允许 Row 9 使用相机扫码。")
                    .font(.subheadline).foregroundStyle(Cinema.quiet)
                Button("打开设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }.frame(minHeight: 44)
            }
        }
        .task {
            #if DEBUG && targetEnvironment(simulator)
            let environment = ProcessInfo.processInfo.environment
            if environment["ROW9_UI_TESTING"] == "1", environment["ROW9_TEST_OFFLINE"] == "1",
               environment["ROW9_TEST_TV_SCAN"] == "1" {
                status = .ready
                return
            }
            #endif
            guard DataScannerViewController.isSupported else {
                status = .unsupported
                return
            }
            if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .video)
            }
            if !Task.isCancelled { checkCamera() }
        }
        .onChange(of: phase) {
            if phase == .active, status == .denied || status == .ready { checkCamera() }
        }
    }

    private var viewfinder: some View {
        (status == .checking ? Cinema.wash : Color.black)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if status == .checking {
                    CinemaLoading("正在准备相机")
                } else if phase == .active {
                    #if DEBUG && targetEnvironment(simulator)
                    Button { onScan(TVPairInvitation().code.text) } label: {
                        Image(systemName: "qrcode").resizable().scaledToFit()
                            .padding(12).background(.white).foregroundStyle(.black)
                    }
                    .padding(.horizontal, 75)
                    .accessibilityIdentifier("tvLogin.simulatedCode")
                    #else
                    QRScanner(onScan: onScan, onFailure: { status = .unavailable })
                        .accessibilityLabel("扫描 Apple TV 登录二维码")
                    #endif
                    ViewfinderCorners().allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 22))
    }

    private func checkCamera() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: status = DataScannerViewController.isAvailable ? .ready : .unavailable
        case .denied: status = .denied
        default: status = .restricted
        }
    }
}

private struct ViewfinderCorners: View {
    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            let inset = size.width * 0.15
            let target = bounds.insetBy(dx: inset, dy: inset)
            var shade = Path(bounds)
            shade.addRoundedRect(in: target, cornerSize: CGSize(width: 16, height: 16))
            context.fill(shade, with: .color(.black.opacity(0.2)), style: FillStyle(eoFill: true))
            var corner = Path()
            corner.move(to: CGPoint(x: target.minX, y: target.minY + 28))
            corner.addArc(tangent1End: target.origin,
                          tangent2End: CGPoint(x: target.maxX, y: target.minY), radius: 16)
            corner.addLine(to: CGPoint(x: target.minX + 28, y: target.minY))
            for _ in 0..<4 {
                context.stroke(corner, with: .color(.white), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                context.translateBy(x: size.width, y: 0)
                context.rotate(by: .degrees(90))
            }
        }
    }
}

private struct QRScanner: UIViewControllerRepresentable {
    let onScan: (String) -> Void
    let onFailure: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(camera: self) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                isHighFrameRateTrackingEnabled: false,
                                                isGuidanceEnabled: false)
        scanner.delegate = context.coordinator
        Task { @MainActor [weak scanner] in
            guard let scanner, scanner.delegate != nil else { return }
            do { try scanner.startScanning() }
            catch { onFailure() }
        }
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.delegate = nil
        scanner.stopScanning()
    }

    final class Coordinator: DataScannerViewControllerDelegate {
        let camera: QRScanner
        init(camera: QRScanner) { self.camera = camera }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            guard case .barcode(let barcode) = items.first else { return }
            scanner.delegate = nil
            scanner.stopScanning()
            camera.onScan(barcode.payloadStringValue ?? "")
        }

        func dataScanner(_ scanner: DataScannerViewController,
                         becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            camera.onFailure()
        }
    }
}
