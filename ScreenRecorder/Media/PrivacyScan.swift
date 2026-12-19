import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import Vision

nonisolated struct PrivacyScan: Sendable, Equatable {
    private struct Match {
        let type: Finding.Kind
        let rect: CGRect
        let key: String
    }

    private struct Track {
        let key: String
        var last: Tick
        var finding: Finding

        var rect: CGRect { finding.positions.last!.rect }
    }

    let text: Bool
    let faces: Bool
    let phrases: Set<String>
    private let step = Tick.second / 4

    init(text: Bool, faces: Bool, phrases: String) {
        self.text = text
        self.faces = faces
        self.phrases = Set(phrases.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty })
    }

    @concurrent func scan(_ document: Document, progress: @escaping @Sendable (Double) -> Void) async throws -> [Effect] {
        guard let source = document.source.tracks.first(where: { $0.role == .screen }) else { throw Issue("No screen track was found.") }
        let url = try document.url.media.checkedFile(source.file)
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Issue("No video frames were found.") }
        let start = try await track.load(.timeRange).start
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 2560, height: 2560)
        generator.requestedTimeToleranceAfter = .zero
        generator.requestedTimeToleranceBefore = .zero
        let duration = document.source.duration
        var active: [Track] = []
        var covers: [Effect] = []
        let size = document.source.size

        func finish(_ track: Track) {
            let first = track.finding.positions[0]
            let a = max(0, first.time - step)
            let b = min(duration, track.last + 2 * step)
            covers.append(Effect(kind: .cover, start: a, end: b, rect: first.rect, finding: track.finding))
        }

        for at in stride(from: Tick(0), to: duration, by: Int(step)) {
            try Task.checkCancellation()
            let (image, _) = try await generator.image(at: start + at.time)
            let matches = try await detect(image, size: size)
            for item in active where item.last + step * 2 < at { finish(item) }
            active.removeAll { $0.last + step * 2 < at }

            for match in matches {
                let near = active.indices.filter {
                    active[$0].last != at && active[$0].key == match.key &&
                    active[$0].rect.origin.distance(to: match.rect.origin) < 0.35
                }
                let index = near.min { a, b in
                    active[a].rect.origin.distance(to: match.rect.origin) < active[b].rect.origin.distance(to: match.rect.origin)
                }
                let point = Finding.Position(time: at, rect: match.rect)
                if let index {
                    if active[index].rect != point.rect { active[index].finding.positions.append(point) }
                    active[index].last = at
                } else {
                    active.append(Track(key: match.key, last: at, finding: Finding(kind: match.type, positions: [point])))
                }
            }
            progress(min(1, Double(at + step) / Double(duration)))
        }
        for item in active { finish(item) }
        return covers.sorted { $0.start < $1.start }
    }

    private func detect(_ image: CGImage, size: CGSize) async throws -> [Match] {
        var matches: [Match] = []
        if text || !phrases.isEmpty {
            var request = RecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            for observation in try await request.perform(on: image) {
                guard let result = observation.topCandidates(1).first else { continue }
                let string = result.string.lowercased()
                let sensitive = string.contains("@") || string.range(of: #"(?:\d[\s\-\(\)]*){7,}|(?:sk-|ghp_|bearer |api[ _-]?key|password[:=])"#,
                                                                       options: .regularExpression) != nil
                guard (text && sensitive) || phrases.contains(where: { string.contains($0) }) else { continue }
                let area = observation.boundingBox.cgRect.flipped(in: 1).insetBy(dx: -8 / size.width, dy: -8 / size.height)
                matches.append(Match(type: .text, rect: area.intersection(.unit), key: string))
            }
        }
        if faces {
            for face in try await DetectFaceRectanglesRequest().perform(on: image) {
                let rect = face.boundingBox.cgRect.flipped(in: 1)
                let area = rect.insetBy(dx: -rect.width * 0.2, dy: -rect.height * 0.24)
                matches.append(Match(type: .face, rect: area.intersection(.unit), key: ""))
            }
        }
        return matches.filter { !$0.rect.isEmpty }
    }
}
