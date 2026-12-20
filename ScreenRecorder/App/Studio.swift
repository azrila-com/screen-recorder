import AppBase
import AppKit
import SwiftUI
import UniformTypeIdentifiers

final class Studio {
    static let shared = Studio()
    let preferences = Preferences.shared
    let shortcuts = Shortcuts(defaults: Shortcut.defaults)
    lazy var access = Permission()
    let presets = Presets()
    lazy var recording = Recording(shortcuts) { Shortcut(rawValue: $0)?.name ?? $0 }
    lazy var capture = Capture(self)
    lazy var projects = Projects(self)
    lazy var settings = SettingsWindow(self)
    lazy var status = Status(self)
    lazy var notes = NotesWindow()
    private var windows: [String: ProjectWindow] = [:]
    private var opening = Set<String>()
    private var isQuitting = false
    var current: ProjectWindow? { windows.values.first { $0.window.isMainWindow } }

    func start(showPanel: Bool) {
        _ = status
        shortcuts.onTrigger = { [unowned self] id in Shortcut(rawValue: id).map(run) }
        preferences.onChange = { [unowned self] in updateDock() }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) {
            [weak self] _ in MainActor.assumeIsolated { self?.capture.screensChanged() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) {
            [weak self] _ in MainActor.assumeIsolated { self?.capture.checkAccess() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) {
            [weak self] _ in MainActor.assumeIsolated { self?.capture.pauseIfNeeded("Recording paused when the Mac went to sleep.") }
        }
        updateDock()
        if showPanel { capture.open() }
        projects.checkRecovery()
    }

    func updateDock() {
        let options = preferences.options
        let hidden = capture.inProgress ? capture.sessionOptions.hideDuringCapture : options.hideWhenIdle && windows.isEmpty
        let policy: NSApplication.ActivationPolicy = hidden ? .accessory : .regular
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }

    func chooseProject() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.screenProject]
        panel.directoryURL = preferences.options.folder
        panel.prompt = "Open"
        if panel.choose(), let url = panel.url { open(url) }
    }

    func importVideo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie]
        panel.prompt = "Import"
        panel.message = "Screen Recorder copies the video into a new project. The original stays where it is."
        if panel.choose(), let url = panel.url { open(url) }
    }

    func open(_ url: URL, previous: Bool = false) {
        let path = url.standardizedFileURL.path
        if !previous, let existing = windows[path] {
            projects.hide()
            capture.close()
            return existing.showEditor()
        }
        if url.path == capture.activeURL?.path { return Toast.show("Finish recording before opening this project.") }
        guard opening.insert(path).inserted else { return }
        let isPackage = url.pathExtension.lowercased() == "screenrec"
        if !capture.inProgress { capture.close() }
        Task {
            defer { opening.remove(path) }
            do {
                var document: Document
                if isPackage {
                    if !FileManager.default.fileExists(atPath: url.manifest.path), FileManager.default.fileExists(atPath: url.journal.path) {
                        document = try await Library.shared.recover(url)
                    } else {
                        document = try await Library.shared.open(url, previous: previous)
                    }
                } else {
                    projects.busy = "Importing \(url.lastPathComponent)…"
                    defer { projects.busy = nil }
                    document = try await Library.shared.importVideo(url, in: preferences.options.folder, look: presets.newLook)
                    try await presets.attachImage(to: &document)
                }
                present(document, after: .edit)
            } catch {
                if isPackage, !previous, FileManager.default.fileExists(atPath: url.previous.path),
                   confirm("Restore the previous save as a copy?", "The latest edit could not be opened. \(error.localizedDescription)",
                           action: "Restore Copy") {
                    opening.remove(path)
                    open(url, previous: true)
                } else {
                    report(error)
                }
            }
        }
    }

    func present(_ document: Document, after destination: Destination) {
        let path = document.url.standardizedFileURL.path
        projects.hide()
        if let existing = windows[path] { return existing.showEditor() }
        let controller = ProjectWindow(document, studio: self)
        windows[path] = controller
        preferences.remember(document.url)
        updateDock()
        controller.show(destination)
    }

    func closed(_ url: URL) {
        windows[url.standardizedFileURL.path] = nil
        updateDock()
        projects.refreshIfVisible()
    }

    func moved(from old: URL, to new: URL) {
        windows[new.standardizedFileURL.path] = windows.removeValue(forKey: old.standardizedFileURL.path)
        preferences.forget(old)
        preferences.remember(new)
        projects.refreshIfVisible()
    }

    func isOpen(_ url: URL) -> Bool { windows[url.standardizedFileURL.path] != nil || capture.activeURL?.path == url.path }

    func hasUnsavedEdits(_ url: URL) -> Bool { windows[url.standardizedFileURL.path]?.editor.dirty == true }

    func rename(_ url: URL) {
        if let project = windows[url.standardizedFileURL.path] { return project.rename() }
        guard !isOpen(url), let name = prompt("Rename Project", initial: url.deletingPathExtension().lastPathComponent) else { return }
        Task {
            do { moved(from: url, to: try await Library.shared.rename(url, to: name)) }
            catch { report(error) }
        }
    }

    func remove(_ url: URL) {
        if let project = windows[url.standardizedFileURL.path] { return project.remove() }
        guard !isOpen(url), confirmRemoval(url) else { return }
        Task {
            do {
                try await Library.shared.trash(url)
                preferences.forget(url)
                projects.refreshIfVisible()
            } catch { report(error) }
        }
    }

    func quit() -> NSApplication.TerminateReply {
        guard !isQuitting else { return .terminateLater }
        if let recording = windows.values.first(where: { $0.editor.sheet == .voiceover }) {
            recording.window.makeKeyAndOrderFront(nil)
            Toast.show("Use or cancel the voiceover before quitting.")
            return .terminateCancel
        }
        if capture.isRecording {
            let alert = NSAlert()
            alert.messageText = "Finish recording before quitting?"
            alert.informativeText = "The project will be saved with all of its tracks."
            alert.addButton(withTitle: "Finish and Quit")
            alert.addButton(withTitle: "Continue Recording").keyEquivalent = "\u{1b}"
            alert.addButton(withTitle: "Discard Recording…").hasDestructiveAction = true
            let choice = alert.runModal()
            if choice == .alertSecondButtonReturn { return .terminateCancel }
            let discard = choice == .alertThirdButtonReturn
            if discard, !confirm("Discard this recording?", "The current take will be lost.", action: "Discard", destructive: true) {
                return .terminateCancel
            }
            capture.stop(discard: discard, quitting: true)
        } else if capture.inProgress {
            Toast.show("Finish preparing or saving the recording first.")
            return .terminateCancel
        }
        guard !windows.isEmpty || capture.inProgress else { return .terminateNow }
        if windows.values.contains(where: { $0.editor.exporter.isBusy }),
           !confirm("Cancel the export and quit?", "The unfinished file will be removed.", action: "Cancel Export and Quit",
                    destructive: true) { return .terminateCancel }
        isQuitting = true
        Task {
            do {
                if let task = capture.finishTask { try await task.value }
                for project in Array(windows.values) { try await project.prepareToQuit() }
                NSApp.reply(toApplicationShouldTerminate: true)
            } catch {
                isQuitting = false
                NSApp.reply(toApplicationShouldTerminate: false)
                report(error)
            }
        }
        return .terminateLater
    }
}
