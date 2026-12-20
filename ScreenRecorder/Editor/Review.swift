import AppBase
import AppKit
import Observation
import SwiftUI

@Observable final class Review {
    var text = false
    var faces = false
    var phrases = ""
    private(set) var progress: Double?
    private(set) var lastScan: PrivacyScan?
    @ObservationIgnored private var task: Task<Void, Never>?

    var options: PrivacyScan { PrivacyScan(text: text, faces: faces, phrases: phrases) }
    var enabled: Bool { text || faces || !options.phrases.isEmpty }

    func start(_ editor: Editor) {
        guard enabled, progress == nil else { return }
        let scan = options
        if let lastScan, scan == lastScan,
           !confirm("Scan the same recording again?", "This replaces automatic covers for the selected categories. Your manual masks stay in place.",
                    action: "Scan Again") { return }
        let document = editor.document
        progress = 0
        task = Task { [weak editor] in
            defer { progress = nil; task = nil }
            do {
                let results = try await scan.scan(document) { [self] value in
                    Task { @MainActor in if self.progress != nil { self.progress = value } }
                }
                try Task.checkCancellation()
                guard let editor else { return }
                lastScan = scan
                editor.change { edit in
                    edit.effects.removeAll { effect in
                        guard let kind = effect.finding?.kind else { return false }
                        return kind == .face ? scan.faces : scan.text || !scan.phrases.isEmpty
                    }
                    edit.effects += results
                }
                if results.isEmpty { Toast.show("No matches found. Review the recording before sharing.") }
                else { Toast.show("Added \(results.count) automatic covers. Review before sharing.") }
            } catch { if !Task.isCancelled { report(error) } }
        }
    }

    func cancel() { task?.cancel() }

    func readyToExport() -> Bool {
        progress == nil || confirm("Export while the privacy scan is running?",
                                   "Only covers that are already on the timeline will be included. Wait to review new matches before sharing.",
                                   action: "Export Current Edit")
    }
}

struct ReviewSheet: View {
    let editor: Editor
    @Bindable var review: Review

    private var matches: [Effect] {
        editor.edit.effects.filter { $0.finding != nil && editor.timeline.visible($0.range) != nil }.sorted { $0.start < $1.start }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Label("Review Before Sharing", systemImage: "checkmark.shield").font(.title3.bold())
            Text("Scan the screen video on this Mac and add solid covers. The scan samples four frames per second and can miss content, especially while scrolling. Watch the result before sharing.")
                .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
            Group {
                Toggle("Email addresses, phone numbers and possible keys", isOn: $review.text)
                Toggle("Faces in the screen recording", isOn: $review.faces)
                TextField("Other text to cover, one phrase per line", text: $review.phrases, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(2...4)
            }
            .disabled(review.progress != nil)
            if let progress = review.progress {
                ProgressView(value: progress) {
                    Text(progress == 0 ? "Preparing on-device recognition…" : "Scanning… \(progress.formatted(.percent))")
                }
            }
            if !matches.isEmpty {
                Divider()
                Text("Automatic covers").fontWeight(.semibold)
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(matches) { effect in
                            if let range = editor.timeline.visible(effect.range) {
                                HStack {
                                    Button {
                                        editor.sheet = nil
                                        editor.playback.seek(range.lowerBound)
                                        editor.select(effect.id)
                                    } label: {
                                        HStack {
                                            Text(range.lowerBound.label).monospacedDigit().foregroundStyle(Color.accentColor)
                                            Text(effect.name)
                                        }
                                    }.buttonStyle(.plain)
                                    Spacer()
                                    Button("Remove") { editor.change { $0.effects.removeAll { $0.id == effect.id } } }
                                }
                            }
                        }
                    }
                }
                .frame(height: min(145, CGFloat(matches.count) * 33))
            }
            Divider()
            HStack {
                Button("Close") { editor.sheet = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                if review.progress != nil {
                    Button("Stop Scan", action: review.cancel)
                } else {
                    Button("Scan Recording") { review.start(editor) }.keyboardShortcut(.defaultAction).disabled(!review.enabled)
                }
            }
        }
        .padding(22)
        .frame(width: 442)
    }
}
