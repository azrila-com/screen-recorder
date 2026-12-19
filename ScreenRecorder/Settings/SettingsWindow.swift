import AppBase
import AppKit
import SwiftUI

final class SettingsWindow {
    private unowned let studio: Studio

    private lazy var window = PaneWindow([
        Pane("General", "gearshape", GeneralPane(preferences: studio.preferences)),
        Pane("Recording", "record.circle", provide(RecordingPane(preferences: studio.preferences))),
        Pane("Editing", "slider.horizontal.3", EditingPane(preferences: studio.preferences)),
        Pane("Quick Export", "square.and.arrow.up", QuickPane(preferences: studio.preferences)),
        Pane("Shortcuts", "keyboard", provide(ShortcutsPane())),
    ])

    init(_ studio: Studio) { self.studio = studio }

    private func provide(_ pane: some View) -> AnyView {
        AnyView(pane.environment(studio.access).environment(studio.shortcuts).environment(studio.recording))
    }

    func show(_ tab: Int? = nil) {
        studio.capture.close()
        window.show(tab)
    }
}

private struct GeneralPane: View {
    @Bindable var preferences: Preferences

    var body: some View {
        PaneForm {
            Section {
                LoginToggle()
                Toggle("Hide Dock icon when no project is open", isOn: $preferences.options.hideWhenIdle)
                Toggle("Hide Dock icon while recording", isOn: $preferences.options.hideDuringCapture)
            }
            Section("Projects") {
                LabeledContent("Save new projects to") {
                    Button {
                        if let url = NSOpenPanel.directory(prompt: "Choose", at: preferences.options.folder) {
                            preferences.options.folder = url
                            Studio.shared.projects.refreshIfVisible()
                        }
                    } label: {
                        Label(preferences.options.folder.lastPathComponent, systemImage: "folder")
                    }
                    .help(preferences.options.folder.path)
                }
                Text("Projects keep your original media, including anything covered or cut in the editor. Share an exported video when you only want to share the result.")
                    .foregroundStyle(.secondary).font(.callout)
            }
        }
    }
}

private struct RecordingPane: View {
    @Bindable var preferences: Preferences
    @Environment(Permission.self) var access

    var body: some View {
        PaneForm(height: 510) {
            Section {
                Picker("Countdown", selection: $preferences.options.countdown) {
                    Text("Off").tag(0)
                    ForEach([3, 5, 10], id: \.self) { Text("\($0) seconds") }
                }
                Picker("After recording", selection: $preferences.options.after) {
                    ForEach(Destination.allCases, id: \.self) { Text($0.rawValue) }
                }
                Picker("Camera resolution limit", selection: $preferences.options.cameraLimit) {
                    Text("720p").tag(720)
                    Text("1080p").tag(1080)
                    Text("4K").tag(2160)
                }
                Toggle("Dim outside the recorded area", isOn: $preferences.options.highlight)
                Toggle("Show recording controls", isOn: $preferences.options.showControls)
                Toggle("Open speaker notes before recording", isOn: $preferences.options.showNotes)
            }
            Section("Cursor and Clicks") {
                Toggle(isOn: $preferences.options.separateCursor) {
                    Text("Record cursor separately")
                    Text("Change its size, shape and motion later. If off, the cursor is part of the video.")
                }
                Toggle("Create zooms from clicks", isOn: $preferences.options.autoZoom)
            }
            Section("Keyboard") {
                Toggle(isOn: $preferences.options.showKeys) {
                    Text("Show Command shortcuts in recordings")
                    Text("Saves Command combinations only. Skips ordinary typing, secure input, and recording controls.")
                }
                if preferences.options.showKeys {
                    AccessRow("Shortcut labels need Accessibility access. Recording and editing work without it.")
                }
            }
            Section {
                Button("Screen Recording Access…") { privacy("ScreenCapture") }
                Button("Microphone Access…") { privacy("Microphone") }
                Button("Camera Access…") { privacy("Camera") }
            }
        }
    }
}

private struct EditingPane: View {
    @Bindable var preferences: Preferences

    var body: some View {
        PaneForm {
            Section {
                Toggle(isOn: $preferences.options.lastStyle) {
                    Text("Use last project settings")
                    Text("A default preset takes priority. Existing projects keep their own edits.")
                }
                Toggle("Save changes automatically", isOn: $preferences.options.autosave)
                if preferences.options.autosave {
                    Picker("Save every", selection: $preferences.options.autosaveInterval) {
                        ForEach([10, 30, 60, 120], id: \.self) { Text("\($0) seconds") }
                    }
                }
            }
        }
    }
}

private struct QuickPane: View {
    @Bindable var preferences: Preferences
    var body: some View {
        PaneForm {
            Section("Quick Export") {
                ProfileFields(profile: $preferences.options.quick)
            }
            Text("Save and Copy use these settings. Export in the editor lets you choose a different format for one file.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct ProfileFields: View {
    @Binding var profile: Profile
    @State private var previous: [Profile.Format: Profile] = [:]

    var body: some View {
        Picker("Format", selection: Binding(get: { profile.format }, set: { format in
            previous[profile.format] = profile
            profile = previous[format] ?? Profile.standard(format)
        })) {
            ForEach(Profile.Format.allCases, id: \.self) { Text($0.rawValue) }
        }
        .pickerStyle(.segmented)
        Picker("Resolution", selection: $profile.shortSide) {
            ForEach(profile.dimensions, id: \.self) { side in
                Text(side == 2160 ? "4K" : "\(side)p")
            }
        }
        Picker("Frame rate", selection: $profile.fps) {
            ForEach(profile.rates, id: \.self) { Text("\($0) fps") }
        }
        if profile.format == .gif {
            Toggle("Loop GIF", isOn: $profile.loop)
        } else {
            Picker(profile.format == .mp4 ? "Codec" : "Profile", selection: $profile.codec) {
                ForEach(profile.codecs, id: \.self) { Text($0.rawValue) }
            }
            if profile.format == .mp4 {
                Picker("Quality", selection: $profile.quality) {
                    ForEach(Profile.Quality.allCases, id: \.self) { Text($0.rawValue) }
                }
            }
        }
    }
}

private struct ShortcutsPane: View {
    var body: some View {
        PaneForm(height: 510) {
            Section("Recording") {
                ForEach(Shortcut.allCases, id: \.self) { action in
                    LabeledContent(action.name) { Recorder(id: action.rawValue) }
                }
            }
            Section("Editing") {
                ForEach(EditorAction.allCases.filter { !$0.keys.isEmpty }, id: \.self) { action in
                    LabeledContent(action.name) {
                        Text(action.keys).font(.body.monospaced()).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
