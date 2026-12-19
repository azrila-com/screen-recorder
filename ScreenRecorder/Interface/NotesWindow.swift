import AppBase
import AppKit
import SwiftUI

@Observable final class NotesWindow: NSObject, NSWindowDelegate {
    var paused = false { didSet { updateTimer() } }
    var running = false { didSet { updateTimer() } }
    var speed = 5.0
    var opacity = 1.0 { didSet { panel.alphaValue = opacity } }
    var fontSize = 14.0 { didSet { text.font = .systemFont(ofSize: fontSize) } }
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let scroll = NSTextView.scrollableTextView()
    @ObservationIgnored private lazy var text = scroll.documentView as! NSTextView
    @ObservationIgnored private lazy var panel: NSPanel = {
        let window = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 400, height: 310),
                             styleMask: [.titled, .closable, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.title = "Speaker Notes"
        window.delegate = self
        window.minSize = CGSize(width: 270, height: 160)
        text.isRichText = false
        text.font = .systemFont(ofSize: fontSize)
        text.textContainerInset = NSSize(width: 14, height: 14)
        text.allowsUndo = true
        scroll.borderType = .noBorder
        let controls = NSHostingView(rootView: NotesControls(notes: self))
        let stack = NSStackView(views: [scroll, controls])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .width
        window.contentView = stack
        window.setFrameAutosaveName("SpeakerNotes")
        if window.frame.origin == .zero { window.center() }
        return window
    }()

    func show() { panel.makeKeyAndOrderFront(nil) }

    func toggle() {
        if panel.isVisible { panel.close() } else { show() }
    }

    func stop() { running = false }

    func toggleScrolling() {
        if !panel.isVisible { show() }
        running.toggle()
    }

    func windowWillClose(_ notification: Notification) { stop() }

    private func updateTimer() {
        timer?.invalidate()
        timer = nil
        guard !paused, running else { return }
        let timer = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.advance() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func advance() {
        let position = scroll.contentView.bounds
        guard position.maxY < text.bounds.height else { return stop() }
        scroll.contentView.scroll(to: CGPoint(x: 0, y: position.minY + speed * 0.3))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
}

private struct NotesControls: View {
    @Bindable var notes: NotesWindow
    @State private var showing = false

    var body: some View {
        HStack {
            Button(notes.running ? "Pause Prompter" : "Start Prompter", systemImage: notes.running ? "pause.fill" : "play.fill") {
                notes.toggleScrolling()
            }
            .disabled(notes.paused)
            Spacer()
            IconButton("Prompter Settings", "slider.horizontal.3") { showing.toggle() }
                .popover(isPresented: $showing) {
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                        GridRow {
                            Text("Speed")
                            Slider(value: $notes.speed, in: 1...15)
                        }
                        GridRow {
                            Text("Opacity")
                            Slider(value: $notes.opacity, in: 0.25...1)
                        }
                        GridRow {
                            Text("Font Size")
                            Slider(value: $notes.fontSize, in: 12...48, step: 1)
                        }
                        Button("Reset") { notes.speed = 5; notes.opacity = 1; notes.fontSize = 14 }
                    }
                    .frame(width: 270).padding(18)
                }
        }
        .padding(.horizontal, 10)
        .frame(height: 42)
    }
}
