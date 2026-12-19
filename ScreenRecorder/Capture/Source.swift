import AppKit
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

extension NSScreen {
    var displayID: CGDirectDisplayID { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber).uint32Value }
    var globalFrame: CGRect { CGDisplayBounds(displayID) }

    static var underPointer: NSScreen? {
        screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? main
    }
}

struct Target {
    var kind: SourceKind
    var display: CGDirectDisplayID
    var area: Region
    var window: SCContentFilter?
    var device: Device?

    init(kind: SourceKind, screen: NSScreen, options: Options) {
        self.kind = kind
        display = screen.displayID
        let size = screen.frame.size
        let bounds = CGRect(origin: .zero, size: size)
        let initial = bounds.centered(CGSize(width: size.width * 0.65, height: size.height * 0.65)).fitted(ratio: 16 / 9)
        area = Region(size: size, frame: options.area ?? initial.roundedInward, ratio: options.ratio)
    }

    var screen: NSScreen? { NSScreen.screens.first { $0.displayID == display } }
    var scale: CGFloat {
        if let window { return CGFloat(window.pointPixelScale) }
        return kind == .device ? 1 : screen?.backingScaleFactor ?? 1
    }
    var region: CGRect {
        switch kind {
        case .area: area.frame
        case .window: window?.includedWindows.first?.frame ?? window?.contentRect ?? .zero
        default: CGRect(origin: .zero, size: area.bounds.size)
        }
    }
    var global: CGRect {
        if kind == .window { return region }
        let origin = CGDisplayBounds(display).origin
        return region.offsetBy(dx: origin.x, dy: origin.y)
    }
    var title: String {
        switch kind {
        case .window: windowTitle
        case .display: screen?.localizedName ?? "Display"
        case .area: "Area"
        case .device: device?.name ?? "Device"
        case .video: "Video"
        }
    }

    private var windowTitle: String {
        guard let window else { return "Choose a Window…" }
        guard let selected = window.includedWindows.first else { return "Selected Window" }
        let app = selected.owningApplication?.applicationName ?? "Window"
        guard let title = selected.title, !title.isEmpty, title != app else { return app }
        return "\(app) — \(title)"
    }

    func captureFilter() async throws -> SCContentFilter {
        if kind == .window {
            guard let window, window.style == .window else { throw Issue("Choose a single window to record.") }
            return window
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == display }),
              let screen, screen.frame.size == area.bounds.size else {
            throw Issue("The display changed. Select a display again.")
        }
        let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        guard !own.isEmpty else { throw Issue("Could not exclude the recording controls. Reopen the recording panel and try again.") }
        return SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
    }

    func stream(filter: SCContentFilter, options: Options, take: Take) throws -> SCStream {
        let configuration = SCStreamConfiguration()
        let pixels: CGRect
        let scale = CGFloat(filter.pointPixelScale)
        if kind == .window {
            configuration.ignoreShadowsSingleWindow = true
            configuration.includeChildWindows = false
            pixels = CGRect(origin: .zero, size: region.size).pixels(scale: scale)
        } else {
            pixels = region.pixels(scale: scale)
            if kind == .area {
                configuration.sourceRect = CGRect(x: pixels.minX / scale, y: pixels.minY / scale,
                                                  width: pixels.width / scale, height: pixels.height / scale)
            }
        }

        guard pixels.width >= 16, pixels.height >= 16 else { throw Issue("Select an area at least 16 pixels across.") }
        configuration.width = Int(pixels.width)
        configuration.height = Int(pixels.height)
        configuration.queueDepth = 5
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.scalesToFit = true
        configuration.preservesAspectRatio = true
        configuration.showsCursor = !options.separateCursor
        configuration.capturesAudio = options.systemAudio
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        configuration.streamName = title
        let stream = SCStream(filter: filter, configuration: configuration, delegate: take)
        try stream.addStreamOutput(take, type: .screen, sampleHandlerQueue: take.queue)
        if options.systemAudio { try stream.addStreamOutput(take, type: .audio, sampleHandlerQueue: take.queue) }
        return stream
    }
}
