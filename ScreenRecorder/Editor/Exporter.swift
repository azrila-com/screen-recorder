import AppBase
import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

extension NSSavePanel {
    static func destination(_ name: String, type: UTType, outside package: URL, prompt: String = "Export") -> URL? {
        let panel = NSSavePanel()
        panel.prompt = prompt
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        panel.directoryURL = UserDefaults.standard.url(forKey: "exportDirectory") ?? package.deletingLastPathComponent()
        panel.level = .modalPanel
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard !url.resolvingSymlinksInPath().path.hasPrefix(package.resolvingSymlinksInPath().path + "/") else {
            report(Issue("Choose a location outside the project."))
            return nil
        }
        UserDefaults.standard.set(url.deletingLastPathComponent(), forKey: "exportDirectory")
        return url
    }
}

@Observable final class Exporter {
    static let previous = URL.applicationSupportDirectory.appending(path: "Screen Recorder/Exports", directoryHint: .isDirectory)
    private(set) var progress = 0.0
    private(set) var status = ""
    private(set) var lastFile: URL?
    private(set) var isBusy = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var job = UUID()
    @ObservationIgnored private var picker: NSSharingServicePicker?

    func movie(_ editor: Editor, to destination: EditorAction, profile: Profile, both: Bool = false) {
        guard !isBusy, editor.review.readyToExport() else { return }
        let document = editor.document
        let url: URL
        if both {
            guard let folder = NSOpenPanel.directory(prompt: "Export Both", at: document.url.deletingLastPathComponent()) else { return }
            url = folder.available(document.name + "-h264", extension: "mp4")
        } else if destination == .file {
            guard let target = NSSavePanel.destination(document.name + "." + profile.format.suffix, type: profile.format.type,
                                                       outside: document.url) else { return }
            url = target
        } else {
            do {
                try FileManager.default.createDirectory(at: Self.previous, withIntermediateDirectories: true)
                url = Self.previous.available(document.name, extension: profile.format.suffix)
            } catch { return report(error) }
        }

        start("Preparing") { [self] in
            let id = job
            let codecs = both ? [Profile.Codec.h264, .hevc] : [profile.codec]
            for (i, codec) in codecs.enumerated() {
                var jobProfile = profile
                jobProfile.codec = codec
                let target = i == 0 ? url : url.deletingLastPathComponent().available(document.name + "-hevc", extension: "mp4")
                let export = Export(document: document, profile: jobProfile, cursors: .system) { [weak self] fraction, label in
                    Task { @MainActor in
                        guard let self, self.job == id, self.isBusy else { return }
                        self.progress = (Double(i) + fraction) / Double(codecs.count)
                        self.status = both ? "\(label) \(codec.rawValue)" : label
                    }
                }
                do {
                    try await export.write(to: target)
                    lastFile = target
                } catch {
                    if i > 0 && !Task.isCancelled {
                        throw Issue("Saved “\(url.lastPathComponent)”. Export HEVC separately to try the second file again. \(error.localizedDescription)")
                    }
                    throw error
                }
            }
            switch destination {
            case .clipboard: try copy(url)
            case .share: share(url, in: editor.owner?.window)
            default: Toast.show(both ? "Exported both movies" : "Saved “\(url.lastPathComponent)”")
            }
        }
    }

    func frame(_ editor: Editor, copy: Bool) {
        guard !isBusy, editor.review.readyToExport() else { return }
        let document = editor.document
        let time = editor.playback.position
        let name = "\(editor.name) – Frame \(time / .frame).png"
        let url = copy ? nil : NSSavePanel.destination(name, type: .png, outside: document.url)
        guard copy || url != nil else { return }
        start("Rendering frame") { [self] in
            let data = try await Export.frame(document, at: time, shortSide: 2160, cursors: .system)
            try Task.checkCancellation()
            if let url {
                try data.write(to: url, options: .atomic)
                lastFile = url
                Toast.show("Saved “\(url.lastPathComponent)”")
            } else {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                guard pasteboard.setData(data, forType: .png) else { throw Issue("Could not copy this frame.") }
                Toast.show("Copied current frame")
            }
        }
    }

    func copy(_ url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { throw Issue("This export could not be found.") }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.writeObjects([url as NSURL]) else {
            reveal(url)
            throw Issue("The export was saved, but the clipboard could not be updated.")
        }
        Toast.show("Copied “\(url.lastPathComponent)”")
    }

    private func share(_ url: URL, in window: NSWindow?) {
        guard let view = window?.contentView else { return reveal(url) }
        picker = NSSharingServicePicker(items: [url])
        let anchor = NSRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        picker?.show(relativeTo: anchor, of: view, preferredEdge: .minY)
    }

    func extract(_ editor: Editor, archive: Bool) {
        guard !isBusy, confirm(archive ? "Create an editable archive?" : "Extract the original recording?",
                               "This includes the full recording. Anyone with these files can see areas you covered and parts you cut out.",
                               action: "Continue") else { return }
        let document = editor.document
        let url: URL
        if archive {
            guard let file = NSSavePanel.destination(document.name + ".zip", type: .zip, outside: document.url) else { return }
            url = file
        } else {
            guard let folder = NSOpenPanel.directory(prompt: "Extract Here") else { return }
            url = folder.available(document.name + " – Original", extension: "")
        }
        start(archive ? "Creating archive" : "Extracting files") { [self] in
            try await Self.extract(document, to: url, archive: archive)
            lastFile = url
            reveal(url)
        }
    }

    @concurrent private static func extract(_ document: Document, to url: URL, archive: Bool) async throws {
        let package = document.url
        guard !url.resolvingSymlinksInPath().path.hasPrefix(package.resolvingSymlinksInPath().path + "/") else {
            throw Issue("Choose a folder outside the project.")
        }
        let files = FileManager.default
        let staging = url.deletingLastPathComponent().appending(path: ".\(UUID())", directoryHint: .isDirectory)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }
        let copy = staging.appending(path: package.lastPathComponent, directoryHint: .isDirectory)
        let media = archive ? copy.media : copy
        try files.createDirectory(at: media, withIntermediateDirectories: true)
        let output: URL
        for name in Set(document.source.tracks.map(\.file)) {
            try Task.checkCancellation()
            try files.copyItem(at: package.media.checkedFile(name), to: media.appending(component: name))
        }
        if archive {
            try files.createDirectory(at: copy.assets, withIntermediateDirectories: true)
            let mix = document.edit.mix
            for name in Set([document.edit.look.image, mix.musicFile, mix.narrationFile].compactMap(\.self)) {
                try files.copyItem(at: package.assets.checkedFile(name), to: copy.assets.appending(component: name))
            }
            try JSONEncoder().encode(document.project).write(to: copy.manifest)
            try JSONEncoder().encode(document.events).write(to: copy.events)
            output = staging.appending(component: "project.zip")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-c", "-k", "--keepParent", "--norsrc", copy.path, output.path]
            try process.run()
            try await withTaskCancellationHandler {
                while process.isRunning { try await Task.sleep(for: .milliseconds(100)) }
            } onCancel: {
                if process.isRunning { process.terminate() }
            }
            guard process.terminationStatus == 0 else { throw Issue("Could not finish creating the project archive.") }
        } else {
            output = copy
        }
        try Task.checkCancellation()
        if archive && files.fileExists(atPath: url.path) { _ = try files.replaceItemAt(url, withItemAt: output) }
        else { try files.moveItem(at: output, to: url) }
    }

    private func start(_ label: String, work: @escaping () async throws -> Void) {
        job = UUID()
        status = label
        progress = 0
        isBusy = true
        task = Task {
            defer {
                isBusy = false
                task = nil
            }
            do { try await work() }
            catch { if !Task.isCancelled { report(error) } }
        }
    }

    func cancel() {
        status = "Cancelling"
        task?.cancel()
    }

    func stop() async {
        cancel()
        await task?.value
    }
}
