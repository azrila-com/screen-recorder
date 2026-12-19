import Foundation

nonisolated enum Subtitles {
    static func text(_ effects: [Effect], timeline: Timeline, format: String) -> String {
        let vtt = format == "vtt"
        let cues = effects.filter { $0.enabled && !$0.text.isEmpty }.compactMap { effect -> (Range<Tick>, String)? in
            guard let range = timeline.visible(effect.range) else { return nil }
            return (range, effect.text)
        }
        if format == "txt" { return cues.map(\.1).joined(separator: "\n") }
        var lines = vtt ? "WEBVTT\n\n" : ""
        for (index, cue) in cues.enumerated() {
            let start = timestamp(cue.0.lowerBound, vtt: vtt)
            let end = timestamp(cue.0.upperBound, vtt: vtt)
            lines += "\(index + 1)\n\(start) --> \(end)\n\(cue.1)\n\n"
        }
        return lines
    }

    private static func timestamp(_ time: Tick, vtt: Bool) -> String {
        let ms = (time + .second / 2000) / (.second / 1000)
        return String(format: "%02lld:%02lld:%02lld%@%03lld", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60,
                      vtt ? "." : ",", ms % 1000)
    }
}

nonisolated extension Effect {
    func correctedWords(for text: String, in timeline: Timeline) -> [Word]? {
        guard var words else { return nil }
        let parts = text.split(whereSeparator: \.isWhitespace)
        let indices = words.indices.filter { words[$0].visible(in: range, timeline: timeline) }
        guard indices.count == parts.count else { return nil }
        for (index, value) in zip(indices, parts) {
            let space = words[index].text.prefix(while: \.isWhitespace)
            words[index].text = String(space + value)
        }
        return words
    }
}
