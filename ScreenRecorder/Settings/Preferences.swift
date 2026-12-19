import Foundation
import Observation
import CoreGraphics

nonisolated enum Destination: String, CaseIterable, Codable, Sendable {
    case preview = "Quick Preview", edit = "Open Editor", file = "Save to File", clipboard = "Copy to Clipboard"
}

nonisolated struct Options: Codable, Sendable {
    var folder = URL.moviesDirectory.appending(path: "Screen Recorder", directoryHint: .isDirectory)
    var hideWhenIdle = false
    var hideDuringCapture = true
    var countdown = 0
    var highlight = true
    var showControls = true
    var autoZoom = true
    var separateCursor = true
    var showKeys = false
    var showNotes = false
    var camera: Device?
    var microphone: Device?
    var cameraLimit = 1080
    var systemAudio = false
    var after = Destination.preview
    var quick = Profile()
    var dimensions: [CGSize] = []
    var area: CGRect?
    var ratio: Double?
    var lastStyle = false
    var autosave = true
    var autosaveInterval = 30
}

@Observable final class Preferences {
    static let shared = Preferences()

    var options: Options {
        didSet {
            UserDefaults.standard.set(try? JSONEncoder().encode(options), forKey: "options")
            if options.hideWhenIdle != oldValue.hideWhenIdle { onChange?() }
        }
    }
    var recent: [URL] {
        didSet { UserDefaults.standard.set(recent.map(\.path), forKey: "recent") }
    }
    @ObservationIgnored var onChange: (() -> Void)?

    private init() {
        let defaults = UserDefaults.standard
        options = defaults.data(forKey: "options").flatMap { try? JSONDecoder().decode(Options.self, from: $0) } ?? Options()
        recent = (defaults.stringArray(forKey: "recent") ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    func remember(_ url: URL) {
        recent = [url] + recent.filter { $0.path != url.path }.prefix(39)
    }

    func forget(_ url: URL) {
        recent.removeAll { $0.path == url.path }
    }
}
