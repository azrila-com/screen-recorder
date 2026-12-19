import AppBase
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let studio = Studio.shared
    private var opening = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = studio.mainMenu()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier!).count == 1 else {
            NSApp.terminate(nil)
            return
        }
        studio.start(showPanel: !opening)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        opening = true
        for url in urls { studio.open(url) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if studio.capture.phase == .choosing { studio.capture.panel.bringForward() }
        else { studio.capture.open() }
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply { studio.quit() }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.items = studio.capture.isRecording
            ? [.action("Finish Recording") { Studio.shared.capture.stop() }]
            : [.action("New Recording") { Studio.shared.capture.open() }]
        return menu
    }
}
