//
//  QRScannerView.swift
//  KlyxSign/App
//
//  Camera QR scanner used by the Containers `+` quick action. AVFoundation lives
//  here in the app layer (Features/ may not import it); `ScreenFactoryPort` hands
//  Features the `AnyView` wrapper with a plain `@escaping (String) -> Void`.
//
//  Fires exactly once per presented session; the sheet dismisses itself on the
//  first decoded payload. When the camera is unavailable or permission is denied
//  it renders guidance instead of a dead view.
//

import AVFoundation
import SwiftUI
import UIKit

struct QRScannerView: View {
    @Environment(\.dismiss) private var dismiss
    let onScanned: (String) -> Void

    var body: some View {
        NavigationStack {
            ScannerRepresentable { payload in
                if DependencyContainer.shared.appearance.preferences.haptics {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
                onScanned(payload)
                dismiss()
            }
            .navigationTitle("Scan QR")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

private struct ScannerRepresentable: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> QRScannerViewController {
        let controller = QRScannerViewController()
        controller.onCode = onCode
        return controller
    }

    func updateUIViewController(_ uiViewController: QRScannerViewController, context: Context) {}
}

private final class QRScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.klyxsign.qr.session")
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var didScan = false
    private let statusLabel = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.text = "Point the camera at a QR code"
        statusLabel.textColor = .white
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.font = .preferredFont(forTextStyle: .callout)
        view.addSubview(statusLabel)
        NSLayoutConstraint.activate([
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32),
            statusLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24),
        ])

        configureSession()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
        // Torch overlay deliberately omitted: the reader works on the bare feed.
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        sessionQueue.async { [session] in
            if !session.isRunning { session.startRunning() }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        sessionQueue.async { [session] in
            if session.isRunning { session.stopRunning() }
        }
    }

    private func configureSession() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            buildCaptureSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted {
                        self?.buildCaptureSession()
                    } else {
                        self?.showPermissionMessage("Camera access was denied. Enable it in Settings to scan QR codes.")
                    }
                }
            }
        case .denied, .restricted:
            showPermissionMessage("Camera access is off. Enable it in Settings to scan QR codes.")
        @unknown default:
            showPermissionMessage("The camera is not available on this device.")
        }
    }

    private func buildCaptureSession() {
        guard let device = AVCaptureDevice.default(for: .video) else {
            showPermissionMessage("No camera found on this device.")
            return
        }
        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else {
                showPermissionMessage("The camera could not be started for scanning.")
                return
            }
            session.addInput(input)

            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else {
                showPermissionMessage("The scanner could not be attached to the camera.")
                return
            }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]

            let preview = AVCaptureVideoPreviewLayer(session: session)
            preview.videoGravity = .resizeAspectFill
            preview.frame = view.bounds
            view.layer.addSublayer(preview)
            previewLayer = preview

            sessionQueue.async { [session] in session.startRunning() }
        } catch {
            showPermissionMessage("The camera could not be started: \(error.localizedDescription)")
        }
    }

    private func showPermissionMessage(_ message: String) {
        DispatchQueue.main.async { [weak self] in
            self?.statusLabel.text = message
        }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput,
                        didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard !didScan,
              let object = metadataObjects.compactMap({ $0 as? AVMetadataMachineReadableCodeObject }).first,
              let value = object.stringValue, !value.isEmpty else { return }
        didScan = true
        onCode?(value)
    }
}
