import CoreGraphics
import Foundation

nonisolated struct Issue: LocalizedError, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

nonisolated enum SourceKind: String, Codable, CaseIterable, Sendable {
    case display = "Display", window = "Window", area = "Area", device = "Device", video = "Video"

    var symbol: String {
        switch self {
        case .display: "display"
        case .window: "macwindow"
        case .area: "rectangle.dashed"
        case .device: "iphone"
        case .video: "film"
        }
    }
}

nonisolated struct Track: Codable, Equatable, Sendable {
    enum Role: String, Codable, Sendable {
        case screen, camera, microphone, system
        var isVideo: Bool { self == .screen || self == .camera }
    }
    let role: Role
    let file: String
    var offset: Tick = 0
    var duration: Tick = 0
    var index = 0
}

nonisolated struct Source: Codable, Equatable, Sendable {
    let kind: SourceKind
    let size: CGSize
    let scale: Double
    let duration: Tick
    let tracks: [Track]

    func has(_ role: Track.Role) -> Bool { tracks.contains { $0.role == role } }
}

nonisolated enum Aspect: String, CaseIterable, Codable, Sendable {
    case auto = "Auto", wide = "16:9", square = "1:1", classic = "4:3"
    case vertical = "9:16", tall = "3:4", portrait = "4:5"

    var ratio: Double? {
        switch self {
        case .auto: nil
        case .wide: 16.0 / 9
        case .classic: 4.0 / 3
        case .square: 1
        case .vertical: 9.0 / 16
        case .tall: 3.0 / 4
        case .portrait: 4.0 / 5
        }
    }
}

nonisolated struct RGB: Codable, Equatable, Sendable, Hashable {
    var red: Double
    var green: Double
    var blue: Double

    init(_ value: Int) {
        red = Double((value >> 16) & 255) / 255
        green = Double((value >> 8) & 255) / 255
        blue = Double(value & 255) / 255
    }

    var hex: String {
        String(format: "#%02X%02X%02X", Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
    }
}

nonisolated enum CameraLayout: String, CaseIterable, Codable, Sendable {
    case overlay = "Overlay", split = "Split Screen", full = "Camera Only", hidden = "Screen Only"
}

nonisolated struct Look: Codable, Equatable, Sendable {
    enum Corner: String, CaseIterable, Codable, Sendable {
        case topLeft = "Top Left", topRight = "Top Right", bottomLeft = "Bottom Left", bottomRight = "Bottom Right"
    }
    enum Background: String, Codable, CaseIterable, Sendable {
        case gradient = "Gradient", color = "Color", image = "Image"
    }
    enum Motion: String, Codable, CaseIterable, Sendable {
        case smooth = "Smooth", medium = "Medium", rapid = "Rapid", none = "None"
    }
    var aspect = Aspect.auto
    var background = Background.gradient
    var startColor = RGB(0x202B4C)
    var endColor = RGB(0x7059B7)
    var image: String?
    var angle = 45.0
    var blur = 0.0
    var padding = 0.1
    var radius = 16.0
    var shadow = 0.3
    var border = 0.0
    var cursorVisible = true
    var cursorSize = 48.0
    var cursorMotion = Motion.smooth
    var cursorDot = false
    var cursorIdle = 0.0
    var ripple = false
    var clickColor = RGB(0x8681FF)
    var transition = 0.35
    var cameraLayout = CameraLayout.overlay
    var cameraCorner = Corner.bottomRight
    var cameraSize = 0.23
    var cameraRoundness = 1.0
    var cameraZoomScale = 0.8
    var cameraMirror = true
    var captionsVisible = true
    var captionSize = 0.05
    var captionTop = false
    var shortcutsVisible = false
    var shortcutSize = 0.045

    func validate() throws {
        guard (0...1).contains(padding), (0...300).contains(radius), (0...1).contains(shadow),
              (0...100).contains(border), (0...180).contains(blur), (0...16).contains(transition),
              (1...512).contains(cursorSize), (0.01...1).contains(cameraSize), (0.01...2).contains(cameraZoomScale),
              (0...1).contains(cameraRoundness), (0.005...0.5).contains(captionSize), (0.005...0.5).contains(shortcutSize)
        else { throw Issue("The visual settings are outside the supported range.") }
    }
}

nonisolated struct Word: Codable, Equatable, Sendable {
    var text: String
    let start: Tick
    let end: Tick

    func visible(in cue: Range<Tick>, timeline: Timeline) -> Bool {
        let low = max(start, cue.lowerBound)
        let high = min(end, cue.upperBound)
        return low < high && timeline.visible(low..<high) != nil
    }
}

nonisolated struct Finding: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case text = "Text", face = "Face" }
    struct Position: Codable, Equatable, Sendable {
        var time: Tick
        let rect: CGRect
    }
    let kind: Kind
    var positions: [Position]

    func area(at time: Tick) -> CGRect {
        let next = positions.firstIndexAfter { $0.time > time }
        let current = positions[max(0, next - 1)].rect
        guard next < positions.count, positions[next].time - time < Tick.second / 2 else { return current }
        return current.union(positions[next].rect)
    }
}

nonisolated struct Effect: Identifiable, Codable, Equatable, Sendable {
    enum Kind: String, CaseIterable, Codable, Sendable {
        case zoom = "Zoom", loupe = "Loupe", cover = "Cover", blur = "Blur", highlight = "Highlight"
        case layout = "Layout", caption = "Caption"

        var isZoom: Bool { self == .zoom || self == .loupe }
        var isMask: Bool { self == .cover || self == .blur || self == .highlight }
        var symbol: String {
            switch self {
            case .zoom: "plus.magnifyingglass"
            case .loupe: "magnifyingglass"
            case .cover: "rectangle.fill"
            case .blur: "drop.halffull"
            case .highlight: "viewfinder"
            case .layout: "rectangle.inset.filled"
            case .caption: "captions.bubble"
            }
        }
    }

    var id = UUID()
    var kind: Kind
    var start: Tick
    var end: Tick
    var enabled = true
    var automatic = false
    var point = CGPoint(x: 0.5, y: 0.5)
    var rect = CGRect(x: 0.2, y: 0.4, width: 0.6, height: 0.2)
    var level = 2.0
    var diameter = 0.35
    var instant = false
    var strength = 0.5
    var color = RGB(0x17181C)
    var layout = CameraLayout.overlay
    var text = ""
    var words: [Word]?
    var finding: Finding?

    var range: Range<Tick> { start..<end }
    func rect(at time: Tick) -> CGRect { finding?.area(at: time) ?? rect }
    func visibleCaption(in timeline: Timeline) -> Effect? {
        guard kind == .caption, timeline.visible(range) != nil else { return nil }
        guard let words else { return self }
        let kept = words.filter { $0.visible(in: range, timeline: timeline) }
        guard !kept.isEmpty else { return nil }
        var caption = self
        caption.words = kept
        caption.text = kept.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        return caption
    }
    var name: String {
        switch kind {
        case .zoom, .loupe: "\(automatic ? "Auto" : kind.rawValue) \(level.formatted(.number.precision(.fractionLength(0...1))))×"
        case .caption: text
        case .layout: layout.rawValue
        default: finding?.kind.rawValue ?? kind.rawValue
        }
    }
}

nonisolated struct Mix: Codable, Equatable, Sendable {
    enum Pitch: String, Codable, CaseIterable, Sendable {
        case speech = "Voice tracks", all = "All audio", off = "Off"
    }
    var pitch: Pitch?
    var system = 1.0
    var microphone = 1.0
    var music = 0.05
    var musicFile: String?
    var narrationFile: String?
    var narrationStart: Tick = 0
    var narrationClips: [Clip]?
    var narration = 1.0

    func preservesPitch(for role: Track.Role) -> Bool {
        switch pitch ?? .speech {
        case .speech: role == .microphone
        case .all: true
        case .off: false
        }
    }
}

nonisolated struct Edit: Codable, Equatable, Sendable {
    var clips: [Clip]
    var effects: [Effect] = []
    var crop = CGRect.unit
    var look = Look()
    var mix = Mix()
    var cameraDelay: Tick = 0
    var hiddenKeys: Set<Tick> = []

    func hasSameTiming(as other: Edit) -> Bool {
        clips.count == other.clips.count && zip(clips, other.clips).allSatisfy { a, b in
            a.start == b.start && a.end == b.end && a.speed == b.speed
        }
    }

    func hasSameMedia(as other: Edit) -> Bool {
        hasSameTiming(as: other) && cameraDelay == other.cameraDelay &&
            mix.musicFile == other.mix.musicFile && mix.narrationFile == other.mix.narrationFile &&
            mix.narrationStart == other.mix.narrationStart && mix.narrationClips == other.mix.narrationClips &&
            mix.pitch == other.mix.pitch && look.image == other.look.image &&
            (look.background == .image) == (other.look.background == .image)
    }

    func hasSamePicture(as other: Edit) -> Bool {
        look == other.look && effects == other.effects && crop == other.crop && hiddenKeys == other.hiddenKeys &&
            zip(clips, other.clips).allSatisfy { a, b in
                a.hideCursor == b.hideCursor && a.rawCursor == b.rawCursor
            }
    }

    func outputSize(for size: CGSize, shortSide: Int) -> CGSize {
        let ratio = look.aspect.ratio ?? (size.width * crop.width / (size.height * crop.height))
        let short = Double(shortSide)
        let long = floor(short * max(ratio, 1 / ratio) / 2 + 1e-8) * 2
        return ratio < 1 ? CGSize(width: short, height: long) : CGSize(width: long, height: short)
    }
}

nonisolated struct Project: Codable, Sendable {
    static let version = 1
    var version = Project.version
    var id = UUID()
    var revision = 0
    let source: Source
    var edit: Edit
    var playhead: Tick = 0
    var magnification = 1.0

    init(_ source: Source, look: Look, zooms: [Effect] = []) {
        self.source = source
        edit = Edit(clips: [Clip(start: 0, end: source.duration)], effects: zooms, look: look)
    }
}

nonisolated struct Document: Sendable {
    var url: URL
    var project: Project
    let events: Events

    var name: String { url.deletingPathExtension().lastPathComponent }
    var source: Source { project.source }
    var edit: Edit { project.edit }
    var timeline: Timeline { Timeline(edit.clips) }
}

nonisolated extension CGRect {
    static let unit = CGRect(x: 0, y: 0, width: 1, height: 1)

    var isNormalized: Bool { !isEmpty && CGRect.unit.insetBy(dx: -1e-9, dy: -1e-9).contains(self) }

    func within(_ bounds: CGRect) -> CGRect {
        let w = min(width, bounds.width)
        let h = min(height, bounds.height)
        return CGRect(x: min(max(minX, bounds.minX), bounds.maxX - w),
                      y: min(max(minY, bounds.minY), bounds.maxY - h), width: w, height: h)
    }
}
