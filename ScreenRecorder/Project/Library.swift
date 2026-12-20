import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import UniformTypeIdentifiers

nonisolated extension UTType {
    static let screenProject = UTType(exportedAs: "com.azrila.screenrecorder.project", conformingTo: .package)
}

nonisolated extension URL {
    var media: URL { appending(path: "media", directoryHint: .isDirectory) }
    var assets: URL { appending(path: "assets", directoryHint: .isDirectory) }
    var manifest: URL { appending(path: "project.json") }
    var previous: URL { appending(path: "project.previous.json") }
    var journal: URL { appending(path: "recording.json") }
    var events: URL { appending(path: "events.json") }
    var poster: URL { appending(path: "preview.png") }

    func available(_ name: String, extension suffix: String) -> URL {
        let ext = suffix.isEmpty ? "" : "." + suffix
        var candidate = appending(component: name + ext)
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = appending(component: "\(name) \(number)" + ext)
            number += 1
        }
        return candidate
    }

    func checkedFile(_ name: String) throws -> URL {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else {
            throw Issue("This project contains an invalid file name.")
        }
        let file = appending(component: name)
        guard file.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL.path ==
                resolvingSymlinksInPath().standardizedFileURL.path else {
            throw Issue("A file points outside the project.")
        }
        guard FileManager.default.isReadableFile(atPath: file.path) else {
            throw Issue("“\(name)” is missing. Restore it in the \(lastPathComponent) folder of the project and try again.")
        }
        return file
    }

    func requireSpace(_ bytes: Int64) throws {
        let capacity = try resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let available = capacity.volumeAvailableCapacityForImportantUsage, available < bytes {
            let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            throw Issue("The destination needs about \(size) of free space. Choose another folder or free up space.")
        }
    }
}

nonisolated struct Summary: Hashable, Sendable {
    let url: URL
    let date: Date?
    let duration: Tick?
    let kind: SourceKind?
    let recoverable: Bool
    let hasPrevious: Bool
    let missing: Bool
    var name: String { url.deletingPathExtension().lastPathComponent }

    @concurrent func mediaSize() async -> Int64 {
        var size: Int64 = 0
        for dir in [url.media, url.assets] {
            let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])
            for file in items ?? [] {
                if Task.isCancelled { return 0 }
                size += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
        return size
    }
}

nonisolated struct Journal: Codable, Sendable {
    var kind: SourceKind
    var scale: Double
    var autoZoom: Bool
    var look: Look
    var tracks: [Track] = []
}

actor Library {
    static let shared = Library()
    private nonisolated var files: FileManager { .default }

    nonisolated static func title(_ name: String) -> String {
        let date = Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day().time(includingFractionalSeconds: false)
            .timeSeparator(.omitted))
        return "\(name) \(date.replacingOccurrences(of: "T", with: " "))"
    }

    nonisolated static func cleanName(_ name: String) throws -> String {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !title.hasPrefix("."), !title.contains("/"), !title.contains(":") else {
            throw Issue("Choose a name without a slash, colon or leading period.")
        }
        return title
    }

    private nonisolated func packages(in folder: URL) -> [URL] {
        let items = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return items.filter { $0.pathExtension == "screenrec" }
    }

    @concurrent func interrupted(in folder: URL, recent: [URL]) async -> URL? {
        (recent + packages(in: folder)).first { files.fileExists(atPath: $0.journal.path) && !files.fileExists(atPath: $0.manifest.path) }
    }

    @concurrent func packages(in folder: URL, recent: [URL], cached: [Summary]) async -> [Summary] {
        let previous = Dictionary(uniqueKeysWithValues: cached.map { ($0.url, $0) })
        var seen = Set<String>()
        var summaries: [Summary] = []
        for url in recent + packages(in: folder) {
            if Task.isCancelled { return [] }
            guard seen.insert(url.standardizedFileURL.path).inserted else { continue }
            let manifest = url.manifest
            let date = try? manifest.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if let date, let entry = previous[url], entry.date == date {
                summaries.append(entry)
                continue
            }
            let project = try? read(manifest)
            let duration = project.flatMap { item -> Tick? in
                guard (try? validateTimeline(item)) != nil else { return nil }
                return item.edit.clips.reduce(0) { $0 + $1.duration }
            }
            summaries.append(Summary(url: url, date: date, duration: duration, kind: project?.source.kind,
                                     recoverable: project == nil && files.fileExists(atPath: url.journal.path),
                                     hasPrevious: files.fileExists(atPath: url.previous.path),
                                     missing: date == nil && !files.fileExists(atPath: url.path)))
        }
        return summaries.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    func prepare(in folder: URL, named title: String) throws -> URL {
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try folder.requireSpace(200_000_000)
        let package = folder.available(try Self.cleanName(title), extension: "screenrec")
        try files.createDirectory(at: package, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try files.createDirectory(at: package.media, withIntermediateDirectories: false)
            try files.createDirectory(at: package.assets, withIntermediateDirectories: false)
            return package
        } catch {
            try? files.removeItem(at: package)
            throw error
        }
    }

    func importVideo(_ url: URL, in folder: URL, look: Look) async throws -> Document {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let info = try await videoInfo(asset)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let file = "original." + url.pathExtension
        var tracks = [Track(role: .screen, file: file, duration: info.duration)]
        for index in audio.indices {
            let range = try await audio[index].load(.timeRange)
            let offset = Tick(time: range.start - info.start)
            let duration = Tick(time: range.duration)
            guard offset < info.duration, offset + duration > 0 else { continue }
            tracks.append(Track(role: .system, file: file, offset: offset, duration: duration, index: index))
        }

        let name = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: ":", with: "-")
        let package = try prepare(in: folder, named: name)
        do {
            try files.copyItem(at: url, to: package.media.appending(component: file))
            let source = Source(kind: .video, size: info.size, scale: 1, duration: info.duration, tracks: tracks)
            let document = Document(url: package, project: Project(source, look: look), events: Events())
            try save(document)
            return document
        } catch {
            try? files.removeItem(at: package)
            throw error
        }
    }

    func finish(_ url: URL, journal: Journal, events: Events) async throws -> Document {
        guard let screen = journal.tracks.first(where: { $0.role == .screen }) else {
            throw Issue("No screen frames arrived. Check the source and start again.")
        }
        let info = try await videoInfo(AVURLAsset(url: url.media.checkedFile(screen.file)))
        let duration = screen.duration > 0 ? min(info.duration, screen.duration) : info.duration
        let events = try events.validEvents(until: duration)
        var tracks: [Track] = []
        for var track in journal.tracks where track.offset < duration {
            let asset = AVURLAsset(url: try url.media.checkedFile(track.file))
            let time = try await asset.load(.duration)
            guard time.isNumeric && time > .zero else { continue }
            track.duration = Tick(time: time)
            tracks.append(track)
        }
        let source = Source(kind: journal.kind, size: info.size, scale: journal.scale, duration: duration, tracks: tracks)
        let zooms = journal.autoZoom ? events.zooms(duration: duration) : []
        let document = Document(url: url, project: Project(source, look: journal.look, zooms: zooms), events: events)
        try JSONEncoder().encode(events).write(to: url.events, options: .atomic)
        try save(document)
        try? files.removeItem(at: url.journal)
        try? files.removeItem(at: url.appending(component: "events.partial"))
        return document
    }

    func recover(_ url: URL) async throws -> Document {
        let journal = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: url.journal))
        let copy = try duplicate(url, in: url.deletingLastPathComponent(), name: url.deletingPathExtension().lastPathComponent + " Recovered")
        do {
            var events = Events()
            if let raw = try? Data(contentsOf: copy.appending(component: "events.partial")) {
                for line in raw.split(separator: 10) {
                    guard let part = try? JSONDecoder().decode(Events.self, from: line) else { break }
                    events.pointers += part.pointers
                    events.flags += part.flags
                    events.keys += part.keys
                    if let windows = part.windows {
                        if events.windows == nil { events.windows = [] }
                        events.windows?.append(contentsOf: windows)
                    }
                }
            }
            var recovered = journal
            recovered.tracks = []
            for track in journal.tracks {
                let asset = AVURLAsset(url: try copy.media.checkedFile(track.file))
                if (try? await asset.load(.isPlayable)) == true { recovered.tracks.append(track) }
            }
            return try await finish(copy, journal: recovered, events: events)
        } catch {
            try? files.removeItem(at: copy)
            throw Issue("The recording has no complete, readable video fragment. The original package is still in your projects folder.")
        }
    }

    func open(_ url: URL, previous: Bool = false) throws -> Document {
        let project = try read(previous ? url.previous : url.manifest)
        try validate(project, at: url)
        let events = files.fileExists(atPath: url.events.path)
            ? try JSONDecoder().decode(Events.self, from: Data(contentsOf: url.events)) : Events()
        let document = Document(url: url, project: project, events: try events.validEvents(until: project.source.duration))
        if previous {
            let new = try copy(document, in: url.deletingLastPathComponent(), name: document.name + " Restored")
            return try open(new)
        }
        return document
    }

    func save(_ document: Document) throws {
        let url = document.url
        let data = try JSONEncoder().encode(document.project)
        try validate(JSONDecoder().decode(Project.self, from: data), at: url)
        if files.fileExists(atPath: url.manifest.path) {
            let current = try read(url.manifest)
            guard current.version == Project.version, current.id == document.project.id else {
                throw Issue("The project changed on disk. Save a copy to keep your edits.")
            }
            guard current.revision <= document.project.revision else {
                throw Issue("A newer edit is already on disk. Use Save As to keep this version.")
            }
            if current.revision != document.project.revision {
                try Data(contentsOf: url.manifest).write(to: url.previous, options: .atomic)
                try? files.removeItem(at: url.poster)
            }
        }
        try data.write(to: url.manifest, options: .atomic)
    }

    func savePoster(_ data: Data, for document: Document) throws {
        let current = try read(document.url.manifest)
        guard current.id == document.project.id, current.revision == document.project.revision else { return }
        try data.write(to: document.url.poster, options: .atomic)
    }

    func copy(_ document: Document, in folder: URL, name: String) throws -> URL {
        let url = try duplicate(document.url, in: folder, name: name)
        do {
            var copy = document
            copy.url = url
            copy.project.id = UUID()
            copy.project.revision = 0
            for file in [url.manifest, url.previous, url.poster] where files.fileExists(atPath: file.path) {
                try files.removeItem(at: file)
            }
            try save(copy)
            return url
        } catch {
            try? files.removeItem(at: url)
            throw error
        }
    }

    func duplicate(_ url: URL, in folder: URL, name: String) throws -> URL {
        let destination = folder.available(try Self.cleanName(name), extension: "screenrec")
        guard !destination.resolvingSymlinksInPath().path.hasPrefix(url.resolvingSymlinksInPath().path + "/") else {
            throw Issue("Choose a folder outside the project.")
        }
        try files.copyItem(at: url, to: destination)
        return destination
    }

    func rename(_ url: URL, to name: String) throws -> URL {
        let title = try Self.cleanName(name)
        if title == url.deletingPathExtension().lastPathComponent { return url }
        let new = url.deletingLastPathComponent().available(title, extension: "screenrec")
        try files.moveItem(at: url, to: new)
        return new
    }

    func add(_ file: URL, to package: URL, named title: String? = nil) throws -> String {
        let destination = package.assets.available(title ?? file.deletingPathExtension().lastPathComponent, extension: file.pathExtension)
        try files.copyItem(at: file, to: destination)
        return destination.lastPathComponent
    }

    func trash(_ package: URL) throws {
        try files.trashItem(at: package, resultingItemURL: nil)
    }

    private nonisolated func read(_ url: URL) throws -> Project {
        try JSONDecoder().decode(Project.self, from: Data(contentsOf: url))
    }

    private nonisolated func validateTimeline(_ project: Project) throws {
        let source = project.source
        let edit = project.edit
        guard (2...65536).contains(source.size.width), (2...65536).contains(source.size.height), (0.5...8).contains(source.scale),
              source.duration > 0, source.duration <= Tick.seconds(60 * 60 * 24 * 30),
              source.has(.screen), edit.crop.isNormalized,
              min(edit.crop.width, edit.crop.height) >= 1.0 / 65536 else {
            throw Issue("The project’s source or crop is invalid.")
        }
        try validate(edit.clips, duration: source.duration)
        if let clips = edit.mix.narrationClips { try validate(clips, duration: source.duration) }
    }

    private nonisolated func validate(_ clips: [Clip], duration: Tick) throws {
        guard !clips.isEmpty else { throw Issue("The timeline has no clips.") }
        var end: Tick = 0
        for clip in clips {
            guard clip.start >= end, clip.end > clip.start, clip.end <= duration, clip.duration > 0 else {
                throw Issue("The timeline contains an invalid cut.")
            }
            end = clip.end
        }
    }

    private func validate(_ project: Project, at url: URL) throws {
        guard project.version == Project.version else { throw Issue("This project needs a different version of Screen Recorder.") }
        try validateTimeline(project)
        let source = project.source
        let edit = project.edit
        let ids = edit.clips.map(\.id) + edit.effects.map(\.id)
        guard Set(ids).count == ids.count, (0..<Int.max).contains(project.revision),
              (-Tick.second * 60...Tick.second * 60).contains(edit.cameraDelay),
              (0...source.duration).contains(edit.mix.narrationStart),
              source.tracks.allSatisfy({ (-Tick.seconds(60 * 60 * 24 * 30)...source.duration).contains($0.offset) && $0.index >= 0 }) else {
            throw Issue("This project contains invalid track information.")
        }
        try edit.look.validate()
        for effect in edit.effects {
            guard effect.start >= 0, effect.end > effect.start, effect.end <= source.duration,
                  effect.rect.isNormalized, (1...10).contains(effect.level),
                  (0...1).contains(effect.point.x), (0...1).contains(effect.point.y),
                  (0.01...1).contains(effect.diameter), (0...1).contains(effect.strength) else {
                throw Issue("An effect has an invalid position or time range.")
            }
            if let finding = effect.finding {
                guard !finding.positions.isEmpty,
                      finding.positions.allSatisfy({ $0.rect.isNormalized && (0...source.duration).contains($0.time) }) else {
                    throw Issue("An automatic cover has invalid positions.")
                }
            }
            if let words = effect.words,
               words.contains(where: { $0.start < 0 || $0.end > source.duration || $0.start >= $0.end }) {
                throw Issue("The transcript includes an invalid word time.")
            }
        }
        for directory in [url.media, url.assets] {
            guard try directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw Issue("Project media and assets must be inside the package.")
            }
        }
        for track in source.tracks { _ = try url.media.checkedFile(track.file) }
        for name in [edit.look.image, edit.mix.musicFile, edit.mix.narrationFile].compactMap(\.self) {
            _ = try url.assets.checkedFile(name)
        }
    }

    private func videoInfo(_ asset: AVURLAsset) async throws -> (size: CGSize, duration: Tick, start: CMTime) {
        guard try await asset.load(.isPlayable), let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw Issue("Choose a playable video, such as an H.264 MP4 or QuickTime movie.")
        }
        let (size, transform, range) = try await video.load(.naturalSize, .preferredTransform, .timeRange)
        let oriented = CGRect(origin: .zero, size: size).applying(transform).standardized.size
        guard range.duration.isNumeric, range.duration > .zero, oriented.width >= 2, oriented.height >= 2 else {
            throw Issue("This video has no readable frames.")
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 256, height: 256)
        _ = try await generator.image(at: range.start)
        return (oriented, Tick(time: range.duration), range.start)
    }
}
