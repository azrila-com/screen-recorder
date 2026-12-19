import AppKit
import CoreImage
import Foundation
import Observation

nonisolated struct Preset: Identifiable, Codable, Sendable {
    var version = 1
    var id = UUID()
    var name: String
    var look: Look
    var builtIn = false
}

@Observable final class Presets {
    private let directory = URL.applicationSupportDirectory.appending(path: "Screen Recorder/Presets", directoryHint: .isDirectory)
    private let defaults = UserDefaults.standard
    private let lastID = UUID(uuidString: "4F742DB9-784A-49BE-B66A-665A5D384F2C")!
    private var last: Preset?

    private(set) var saved: [Preset] = []
    var preferred: UUID? {
        didSet { defaults.set(preferred?.uuidString, forKey: "preferredPreset") }
    }

    let builtIn = [
        Preset(name: "Midnight", look: Look(aspect: .wide), builtIn: true),
        Preset(name: "Daylight", look: Look(aspect: .wide, startColor: RGB(0xD8E1F4), endColor: RGB(0xF5DEC9), shadow: 0.18), builtIn: true),
        Preset(name: "Portrait", look: Look(aspect: .vertical, startColor: RGB(0x141927), endColor: RGB(0x31525B), padding: 0.06), builtIn: true),
        Preset(name: "Edge to Edge", look: Look(padding: 0, radius: 0, shadow: 0), builtIn: true),
    ]

    init() {
        preferred = defaults.string(forKey: "preferredPreset").flatMap(UUID.init(uuidString:))
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for url in urls where url.pathExtension == "screenlook" {
            guard let preset = try? read(url) else { continue }
            if preset.id == lastID { last = preset } else { saved.append(preset) }
        }
        saved.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var initial: Preset? {
        if let preferred, let preset = saved.first(where: { $0.id == preferred }) { return preset }
        return Preferences.shared.options.lastStyle ? last : nil
    }

    var newLook: Look {
        var look = initial?.look ?? Look()
        if look.image != nil {
            look.image = nil
            look.background = .gradient
        }
        return look
    }

    func folder(_ preset: Preset) -> URL {
        directory.appending(path: "\(preset.id).screenlook", directoryHint: .isDirectory)
    }

    func attachImage(to document: inout Document) async throws {
        guard let initial, initial.look.image != nil else { return }
        document.project.edit.look = try await materialize(initial, in: document.url)
        document.project.revision += 1
        try await Library.shared.save(document)
    }

    func materialize(_ preset: Preset, in package: URL) async throws -> Look {
        var look = preset.look
        if let file = look.image {
            let resource = try folder(preset).checkedFile(file)
            look.image = try await Library.shared.add(resource, to: package)
        }
        return look
    }

    func save(_ document: Document, replacing preset: Preset? = nil) {
        let name = preset?.name ?? prompt("Create Preset", initial: "My Preset", action: "Create")
        guard let name else { return }
        do {
            let title = try Library.cleanName(name)
            let existing = saved.first { $0.name.localizedCaseInsensitiveCompare(title) == .orderedSame }
            if let existing, existing.id != preset?.id,
               !confirm("Replace “\(title)”?", "Projects that already use this preset won’t change.", action: "Replace") { return }
            let result = try store(document, id: preset?.id ?? existing?.id ?? UUID(), name: title)
            saved.removeAll { $0.id == result.id }
            saved.append(result)
        } catch { report(error) }
    }

    func remember(_ document: Document) {
        guard Preferences.shared.options.lastStyle else { return }
        do { last = try store(document, id: lastID, name: "Last Project") }
        catch { report(error) }
    }

    func rename(_ preset: Preset) {
        guard let name = prompt("Rename Preset", initial: preset.name), let index = saved.firstIndex(where: { $0.id == preset.id }) else { return }
        do {
            let title = try Library.cleanName(name)
            guard !saved.contains(where: { $0.id != preset.id && $0.name.localizedCaseInsensitiveCompare(title) == .orderedSame })
            else { throw Issue("A preset with this name already exists.") }
            var edited = preset
            edited.name = title
            try JSONEncoder().encode(edited).write(to: folder(preset).appending(component: "look.json"), options: .atomic)
            saved[index] = edited
        } catch { report(error) }
    }

    func remove(_ preset: Preset) {
        guard confirm("Remove “\(preset.name)”?", "Projects that use this preset won’t change.", action: "Remove", destructive: true) else { return }
        do {
            try FileManager.default.trashItem(at: folder(preset), resultingItemURL: nil)
            saved.removeAll { $0.id == preset.id }
            if preferred == preset.id { preferred = nil }
        } catch { report(error) }
    }

    func importPreset() {
        guard let url = NSOpenPanel.directory(prompt: "Import Preset") else { return }
        do {
            var preset = try read(url)
            preset.id = UUID()
            preset.builtIn = false
            let document = folder(preset)
            try FileManager.default.createDirectory(at: document, withIntermediateDirectories: true)
            if let name = preset.look.image {
                try FileManager.default.copyItem(at: url.checkedFile(name), to: document.appending(component: name))
            }
            try JSONEncoder().encode(preset).write(to: document.appending(component: "look.json"), options: .atomic)
            saved.append(preset)
        } catch { report(error) }
    }

    func applyToProjects(_ preset: Preset) {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.screenProject]
        picker.allowsMultipleSelection = true
        picker.directoryURL = Preferences.shared.options.folder
        guard picker.choose(), confirm("Apply “\(preset.name)” to \(picker.urls.count) projects?",
                                       picker.urls.map(\.lastPathComponent).joined(separator: "\n"), action: "Apply") else { return }
        Task {
            var issues: [String] = []
            for url in picker.urls {
                do {
                    guard !Studio.shared.isOpen(url) else { throw Issue("Close the project first.") }
                    var doc = try await Library.shared.open(url)
                    doc.project.edit.look = try await materialize(preset, in: url)
                    doc.project.revision += 1
                    try await Library.shared.save(doc)
                } catch {
                    issues.append("\(url.lastPathComponent) — \(error.localizedDescription)")
                }
            }
            Studio.shared.projects.refreshIfVisible()
            let info = NSAlert()
            info.messageText = "Updated \(picker.urls.count - issues.count) of \(picker.urls.count) projects"
            info.informativeText = issues.joined(separator: "\n")
            info.runModal()
        }
    }

    private func read(_ url: URL) throws -> Preset {
        let preset = try JSONDecoder().decode(Preset.self, from: Data(contentsOf: url.checkedFile("look.json")))
        guard preset.version == 1 else { throw Issue("This preset requires a different version of Screen Recorder.") }
        try preset.look.validate()
        if let image = preset.look.image {
            guard CIImage(contentsOf: try url.checkedFile(image)) != nil else { throw Issue("The preset background cannot be read.") }
        }
        return preset
    }

    private func store(_ document: Document, id: UUID, name: String) throws -> Preset {
        let files = FileManager.default
        var preset = Preset(id: id, name: name, look: document.edit.look)
        let url = folder(preset)
        let temporary = directory.appending(path: ".\(UUID())", directoryHint: .isDirectory)
        try files.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: temporary) }
        if let image = preset.look.image, preset.look.background == .image {
            let file = try document.url.assets.checkedFile(image)
            try files.copyItem(at: file, to: temporary.appending(component: image))
        } else {
            preset.look.image = nil
        }
        try JSONEncoder().encode(preset).write(to: temporary.appending(component: "look.json"), options: .atomic)
        if files.fileExists(atPath: url.path) {
            _ = try files.replaceItemAt(url, withItemAt: temporary)
        } else {
            try files.moveItem(at: temporary, to: url)
        }
        return preset
    }
}
