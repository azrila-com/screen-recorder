import AppBase
import AppKit
import SwiftUI
import UniformTypeIdentifiers

final class ProjectWindow: NSObject, NSWindowDelegate {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 740),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: true)
    let editor: Editor
    lazy var palette = CommandPalette(editor)
    weak var titleWidth: NSLayoutConstraint?
    private unowned let studio: Studio
    private var monitor: Any?
    private var quick = false
    private var configured = false
    private(set) var busy = false

    init(_ document: Document, studio: Studio) {
        self.studio = studio
        editor = Editor(document)
        super.init()
        editor.owner = self
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.title = editor.name
        window.titleVisibility = .hidden
        window.tabbingMode = .disallowed
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === window, window.attachedSheet == nil, !busy,
                  !(window.firstResponder is NSTextView), NSApp.modalWindow == nil else { return event }
            if quick {
                if event.keyCode == 53 { window.performClose(nil); return nil }
                if event.keyCode == 49 { editor.playback.toggle(); return nil }
                return event
            }
            return editor.handle(event) ? nil : event
        }
    }

    func show(_ destination: Destination) {
        quick = destination != .edit
        editor.open(quick: quick)
        if !quick { return showEditor() }
        window.styleMask = [.titled, .fullSizeContentView, .closable]
        showWindowButtons(false)
        window.level = .floating
        window.titlebarAppearsTransparent = true
        let host = NSHostingView(rootView: QuickPreview(editor: editor).ignoresSafeArea())
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(CGSize(width: 412, height: 345))
        if let screen = NSScreen.main?.visibleFrame {
            window.setFrameOrigin(CGPoint(x: screen.maxX - window.frame.width - 20, y: screen.minY + 20))
        }
        window.makeKeyAndOrderFront(nil)
        if destination == .file || destination == .clipboard {
            editor.perform(destination == .file ? .file : .clipboard)
        }
    }

    private func showWindowButtons(_ visible: Bool) {
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = !visible
        }
    }

    func showEditor() {
        if !configured {
            if quick {
                editor.playback.pause()
                editor.playback.loop = false
            }
            quick = false
            window.level = .normal
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            showWindowButtons(true)
            installToolbar()
            let host = NSHostingView(rootView: EditorView(editor: editor))
            host.sizingOptions = [.minSize]
            window.contentView = host
            let screen = window.screen?.visibleFrame.size ?? NSScreen.main?.visibleFrame.size ?? window.frame.size
            let size = CGSize(width: min(1280, screen.width - 36), height: min(740, screen.height - 24))
            window.setFrame(NSRect(origin: window.frame.origin, size: size), display: false)
            window.center()
            window.setFrameAutosaveName("Editor")
            configured = true
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func rename() {
        guard !busy, !editor.exporter.isBusy, let name = prompt("Rename Project", initial: editor.name), name != editor.name else { return }
        run {
            try await self.editor.save()
            let old = self.editor.document.url
            let new = try await Library.shared.rename(old, to: name)
            self.editor.moved(to: new)
            self.window.title = self.editor.name
            self.studio.moved(from: old, to: new)
        }
    }

    func saveAs() {
        guard !busy, let name = prompt("Save Project As", initial: editor.name + " Copy", action: "Choose Folder…"),
              let folder = NSOpenPanel.directory(prompt: "Save", at: editor.document.url.deletingLastPathComponent()) else { return }
        run {
            let new = try await Library.shared.copy(self.editor.document, in: folder, name: name)
            self.studio.open(new)
        }
    }

    func remove() {
        let url = editor.document.url
        guard !busy, confirmRemoval(url), mayCancelExport() else { return }
        run {
            await self.editor.exporter.stop()
            try await Library.shared.trash(url)
            self.studio.preferences.forget(url)
            self.window.close()
        }
    }

    private func mayCancelExport() -> Bool {
        !editor.exporter.isBusy || confirm("Cancel the export?", "The unfinished file will be removed.",
                                            action: "Cancel Export", destructive: true)
    }

    private func run(_ operation: @escaping () async throws -> Void) {
        busy = true
        editor.playback.pause()
        window.contentView?.alphaValue = 0.65
        window.ignoresMouseEvents = true
        Task {
            defer {
                busy = false
                window.contentView?.alphaValue = 1
                window.ignoresMouseEvents = false
            }
            do { try await operation() }
            catch { report(error) }
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !busy, mayCancelExport() else { return false }
        run {
            try await self.prepareToQuit()
            self.window.close()
        }
        return false
    }

    func prepareToQuit() async throws {
        editor.group(false)
        if !studio.preferences.options.autosave && editor.dirty {
            let alert = NSAlert()
            alert.messageText = "Save changes to “\(editor.name)”?"
            alert.informativeText = "Your original recording stays in the project."
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
            alert.addButton(withTitle: "Don’t Save").hasDestructiveAction = true
            switch alert.runModal() {
            case .alertSecondButtonReturn: throw CancellationError()
            case .alertThirdButtonReturn:
                await editor.exporter.stop()
                return
            default: break
            }
        }
        await editor.exporter.stop()
        if editor.dirty || (!quick && (editor.document.project.playhead != editor.playback.position ||
                                        editor.document.project.magnification != editor.magnification)) {
            try await editor.save()
        }
        if !quick { studio.presets.remember(editor.document) }
    }

    func windowWillClose(_ notification: Notification) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        editor.close()
        window.contentView = nil
        studio.closed(editor.document.url)
    }
}
