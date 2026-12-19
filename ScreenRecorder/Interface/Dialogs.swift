import AppKit

extension NSOpenPanel {
    func choose() -> Bool {
        NSApp.activate()
        level = .modalPanel
        return runModal() == .OK
    }

    static func directory(prompt: String, at url: URL? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.prompt = prompt
        panel.directoryURL = url
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.canChooseFiles = false
        return panel.choose() ? panel.url : nil
    }
}

func confirm(_ title: String, _ message: String, action: String, destructive: Bool = false) -> Bool {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    alert.addButton(withTitle: action).hasDestructiveAction = destructive
    alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
    alert.window.level = .modalPanel
    NSApp.activate()
    return alert.runModal() == .alertFirstButtonReturn
}

func confirmRemoval(_ url: URL) -> Bool {
    confirm("Move “\(url.deletingPathExtension().lastPathComponent)” to the Trash?",
            "This includes the original tracks and edits. Exported files stay where they are.", action: "Move to Trash", destructive: true)
}

func prompt(_ title: String, initial: String, action: String = "Rename") -> String? {
    let alert = NSAlert()
    alert.messageText = title
    let text = NSTextField(string: initial)
    text.frame = NSRect(x: 0, y: 0, width: 310, height: 24)
    alert.accessoryView = text
    alert.addButton(withTitle: action)
    alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
    alert.window.initialFirstResponder = text
    alert.window.level = .modalPanel
    NSApp.activate()
    return alert.runModal() == .alertFirstButtonReturn ? text.stringValue : nil
}

func report(_ error: Error) {
    if error is CancellationError { return }
    let alert = NSAlert()
    alert.messageText = "Screen Recorder"
    alert.informativeText = error.localizedDescription
    alert.addButton(withTitle: "OK")
    alert.window.level = .modalPanel
    NSApp.activate()
    alert.runModal()
}

func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
