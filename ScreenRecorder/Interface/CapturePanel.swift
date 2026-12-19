import AppBase
import AppKit
import AVFoundation
import SwiftUI

final class CapturePanel {
    private unowned let capture: Capture
    private let bar = KeyPanel()
    private let camera = KeyPanel()
    private var controlFrame: CGRect?
    private var control = false
    var visible: Bool { bar.isVisible }

    init(_ capture: Capture) {
        self.capture = capture
        bar.title = "Screen Recorder"
        bar.isMovableByWindowBackground = true
        bar.onKey = { [unowned self] keys in handle(keys) }
        camera.title = "Camera Preview"
        camera.isMovableByWindowBackground = true
        camera.onKey = { [unowned self] keys in
            guard keys == Keys("⎋") else { return false }
            hideCamera()
            return true
        }

        let host = NSHostingView(rootView: CaptureBar(capture: capture))
        host.sizingOptions = []
        bar.content.pin(host)
        let preview = NSHostingView(rootView: CameraPreview(capture: capture))
        preview.sizingOptions = []
        camera.content.pin(preview)
    }

    private var screen: NSScreen? { capture.target?.screen ?? NSScreen.underPointer }

    func showBar() {
        guard let area = screen?.visibleFrame else { return }
        control = false
        let chosen = capture.target != nil
        let target = capture.target?.kind
        let width: Double = if capture.needsAccess { 680 }
        else if target == .device { 560 }
        else if target == .area { 900 }
        else if chosen { 750 }
        else { 866 }
        let height: Double = capture.needsAccess ? 136 : target == .device ? 354 : chosen ? 110 : 68
        let rect = CGRect(x: area.midX - width / 2, y: chosen && !capture.needsAccess && target != .device ? area.minY + 55 : area.midY - height / 2,
                          width: width, height: height).within(area.insetBy(dx: 10, dy: 10))
        bar.setFrame(rect.integral, display: true)
        bar.present()
        syncCamera()
    }

    func showCountdown() {
        guard let area = screen?.visibleFrame else { return }
        bar.setFrame(area.centered(CGSize(width: 130, height: 118)), display: true)
        bar.present()
    }

    func showControls() {
        guard let area = screen?.visibleFrame else { return }
        if control && bar.isVisible { controlFrame = bar.frame }
        control = true
        let fallback = CGRect(x: area.midX - 143, y: area.minY + 48, width: 286, height: 54)
        bar.setFrame((controlFrame ?? fallback).within(area), display: true)
        bar.orderFrontRegardless()
        syncCamera()
    }

    func hideControls() {
        if control && bar.isVisible { controlFrame = bar.frame }
        bar.orderOut(nil)
    }

    func bringForward() { if bar.isVisible { bar.present() } }

    func keepVisible() {
        for panel in [bar, camera] where panel.isVisible {
            if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(panel.frame) }), let frame = NSScreen.main?.visibleFrame {
                panel.setFrame(panel.frame.within(frame), display: true)
            }
        }
    }

    func syncCamera() {
        guard capture.inputs.feeds[.camera] != nil, capture.showCamera, capture.phase != .finishing, let area = screen?.visibleFrame,
              bar.isVisible || capture.isRecording else { return camera.orderOut(nil) }
        if !camera.isVisible {
            let frame = CGRect(x: area.maxX - 240, y: area.minY + 24, width: 216, height: 135)
            camera.setFrame(frame, display: true)
            camera.orderFrontRegardless()
        }
    }

    func hideCamera() {
        capture.showCamera = false
        camera.orderOut(nil)
    }

    func hide() {
        hideControls()
        camera.orderOut(nil)
        control = false
    }

    private func handle(_ keys: Keys) -> Bool {
        if keys == Keys("⎋") { capture.back(); return true }
        if bar.firstResponder is NSTextView { return false }
        if keys == Keys("↩"), capture.canStart { capture.start(); return true }
        if keys == Keys(",", .command) { capture.studio.settings.show(); return true }
        guard capture.phase == .choosing, capture.target?.kind == .area, var region = capture.target?.area else { return false }
        let step: CGFloat = keys.flags.contains(.shift) ? 10 : 1
        switch keys.key {
        case "←": region.move(x: region.frame.minX - step)
        case "→": region.move(x: region.frame.minX + step)
        case "↑": region.move(y: region.frame.minY - step)
        case "↓": region.move(y: region.frame.minY + step)
        default: return false
        }
        capture.updateArea(region)
        return true
    }
}

private struct CameraPreview: View {
    let capture: Capture

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if let feed = capture.inputs.feeds[.camera] { LiveVideo(feed: feed, fill: true) }
            Button("Hide Camera Preview", systemImage: "xmark.circle.fill") { capture.panel.hideCamera() }
                .buttonStyle(.plain)
                .labelStyle(.iconOnly)
                .font(.title3)
                .foregroundStyle(.white)
                .shadow(radius: 2)
                .padding(9)
                .help("Hide Camera Preview")
        }
        .clipShape(.rect(cornerRadius: Style.radius))
    }
}

struct LiveVideo: NSViewRepresentable {
    let feed: Feed
    var fill = false

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        let preview = AVCaptureVideoPreviewLayer(session: feed.session)
        preview.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        view.layer = preview
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let preview = view.layer as? AVCaptureVideoPreviewLayer else { return }
        if preview.session !== feed.session { preview.session = feed.session }
    }
}
