import AppBase
import AppKit
import Carbon.HIToolbox

enum Shortcut: String, CaseIterable {
    case toggle, display, window, area, pause, restart, flag, notes, prompter, controls

    var name: String {
        switch self {
        case .toggle: "New or Stop Recording"
        case .display: "Record Display"
        case .window: "Record Window"
        case .area: "Record Area"
        case .pause: "Pause or Resume"
        case .restart: "Restart Recording"
        case .flag: "Add Flag"
        case .notes: "Toggle Speaker Notes"
        case .prompter: "Toggle Prompter"
        case .controls: "Toggle Recording Controls"
        }
    }

    var key: Hotkey {
        switch self {
        case .toggle: Hotkey(kVK_Return, [.control, .command])
        case .display: Hotkey(kVK_ANSI_3, [.command, .option])
        case .window: Hotkey(kVK_ANSI_4, [.command, .option])
        case .area: Hotkey(kVK_ANSI_5, [.command, .option])
        case .pause: Hotkey(kVK_ANSI_P, [.command, .option])
        case .restart: Hotkey(kVK_ForwardDelete, [.command, .option])
        case .flag: Hotkey(kVK_ANSI_F, [.control, .option, .command])
        case .notes: Hotkey(kVK_ANSI_Slash, [.command, .option])
        case .prompter: Hotkey(kVK_ANSI_Period, [.command, .option])
        case .controls: Hotkey(kVK_ANSI_Quote, [.command, .option])
        }
    }

    static var defaults: [String: Hotkey] { Dictionary(uniqueKeysWithValues: allCases.map { ($0.rawValue, $0.key) }) }
}

extension Studio {
    func run(_ action: Shortcut) {
        switch action {
        case .toggle:
            if capture.isRecording { capture.stop() } else { capture.open() }
        case .display: capture.choose(.display)
        case .window: capture.choose(.window)
        case .area: capture.choose(.area)
        case .pause: capture.togglePause()
        case .restart: capture.discard(restart: true)
        case .flag: capture.flag()
        case .notes: notes.toggle()
        case .prompter: notes.toggleScrolling()
        case .controls: capture.toggleControls()
        }
    }

    func mainMenu() -> NSMenu {
        let menu = NSMenu.main { [unowned self] in settings.show() }
        let file = NSMenu(title: "File")
        file.items = [
            .action("New Recording", key: "n") { [unowned self] in capture.open() },
            .action("Projects…", key: "p") { [unowned self] in projects.show() },
            .action("Open Project…", key: "o") { [unowned self] in chooseProject() },
            .action("Open Last Project") { [unowned self] in preferences.recent.first.map { open($0) } }.keys("z", [.option, .command]),
            .action("Create Project from Video…", key: "i") { [unowned self] in importVideo() },
            .separator(),
            .action("Save", key: "s") { [unowned self] in current?.editor.saveNow() },
            .action("Save As…") { [unowned self] in current?.saveAs() }.keys("s", [.shift, .command]),
            .action("Show Project in Finder") { [unowned self] in current.map { reveal($0.editor.document.url) } }.keys("o", [.shift, .command]),
            .separator(),
            .action("Export…") { [unowned self] in current?.editor.perform(.export) }.keys("e", [.command, .shift]),
            .action("Export Current Frame…") { [unowned self] in current?.editor.perform(.saveFrame) },
            .action("Extract Raw Recording Files…") { [unowned self] in current?.editor.perform(.raw) },
            .action("Copy and Zip Project…") { [unowned self] in current?.editor.perform(.archive) },
        ]
        let view = NSMenu(title: "View")
        view.items = [
            .action("Search Commands", key: "k") { [unowned self] in current?.editor.perform(.commands) },
            .action("Toggle Preview") { [unowned self] in current?.editor.perform(.preview) }.keys("\r", [.shift, .command]),
            .action("Toggle Inspector") { [unowned self] in current?.editor.perform(.inspector) },
            .action("Toggle Timeline") { [unowned self] in current?.editor.perform(.timeline) },
            .action("Toggle Waveform") { [unowned self] in current?.editor.perform(.waveform) },
            .action("Toggle Reel Guides") { [unowned self] in current?.editor.perform(.reel) },
        ]

        for (index, submenu) in [(1, file), (3, view)] {
            let item = NSMenuItem()
            item.submenu = submenu
            menu.insertItem(item, at: index)
        }
        return menu
    }
}

private extension NSMenuItem {
    func keys(_ key: String, _ mask: NSEvent.ModifierFlags) -> NSMenuItem {
        keyEquivalent = key
        keyEquivalentModifierMask = mask
        return self
    }
}

final class Status: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private unowned let studio: Studio
    private var capture: Capture { studio.capture }

    init(_ studio: Studio) {
        self.studio = studio
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        item.button?.imagePosition = .imageLeading
        item.button?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        item.button?.setAccessibilityLabel("Screen Recorder")
        update()
    }

    func update() {
        let active = capture.isRecording
        let symbol = active ? (capture.phase == .paused ? "pause.circle.fill" : "stop.circle.fill") : "record.circle"
        item.button?.image = .symbol(symbol, size: 16, weight: .medium)
        item.button?.contentTintColor = active ? .systemRed : nil
        item.button?.title = active ? " \(capture.elapsed.clock)" : ""
        item.button?.toolTip = active ? "Recording controls" : "Screen Recorder"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        func entry(_ action: Shortcut, _ title: String? = nil) -> NSMenuItem {
            NSMenuItem.action(title ?? action.name) { [unowned studio] in studio.run(action) }
                .bound(to: studio.shortcuts.bindings[action.rawValue])
        }
        var items: [NSMenuItem] = []
        if capture.isRecording {
            items = [
                entry(.toggle, "Stop Recording"),
                entry(.pause, capture.phase == .paused ? "Resume" : "Pause"),
                entry(.flag), entry(.controls), entry(.notes), entry(.restart),
                .action("Cancel Recording…") { [unowned self] in capture.discard(restart: false) },
            ]
        } else if capture.inProgress {
            items = [.sectionHeader(title: capture.phase == .finishing ? "Saving Recording…" : "Preparing…")]
        } else {
            items = [
                entry(.toggle, "New Recording"), entry(.display), entry(.window), entry(.area),
                .action("Record Device") { [unowned self] in capture.choose(.device) },
                .separator(), entry(.notes),
            ]
        }
        items += [
            .separator(),
            .action("Projects…") { [unowned studio] in studio.projects.show() },
            .action("Open Project…", key: "o") { [unowned studio] in studio.chooseProject() },
            .action("Create Project from Video…") { [unowned studio] in studio.importVideo() },
        ]
        if !studio.preferences.recent.isEmpty {
            let recent = NSMenuItem()
            recent.title = "Open Recent"
            recent.submenu = NSMenu()
            recent.submenu?.items = studio.preferences.recent.prefix(8).map { url in
                .action(url.deletingPathExtension().lastPathComponent) { [unowned studio] in studio.open(url) }
            }
            items.append(recent)
        }
        menu.items = items + [
            .separator(), .action("Settings…", key: ",") { [unowned studio] in studio.settings.show() },
            .separator(), NSMenuItem(title: "Quit Screen Recorder", action: #selector(NSApplication.terminate), keyEquivalent: "q"),
        ]
    }
}
