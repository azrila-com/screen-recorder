import Foundation
import ScreenCaptureKit

final class WindowPicker: NSObject, SCContentSharingPickerObserver {
    private weak var capture: Capture?
    private let picker = SCContentSharingPicker.shared

    init(_ capture: Capture) {
        self.capture = capture
        super.init()
        var settings = SCContentSharingPickerConfiguration()
        settings.allowedPickerModes = .singleWindow
        settings.allowsChangingSelectedContent = false
        if let id = Bundle.main.bundleIdentifier { settings.excludedBundleIDs = [id] }
        picker.defaultConfiguration = settings
        picker.maximumStreamCount = 1
        picker.add(self)
        picker.isActive = true
    }

    func present() {
        picker.present(using: .window)
    }

    func close() {
        capture = nil
        picker.remove(self)
        picker.isActive = false
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        guard stream == nil else { return }
        nonisolated(unsafe) let window = filter
        Task { @MainActor [weak self] in self?.capture?.pickedWindow(window) }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        guard stream == nil else { return }
        Task { @MainActor [weak self] in self?.capture?.pickedWindow(nil) }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor [weak self] in self?.capture?.pickedWindow(nil, error: error.localizedDescription) }
    }
}
