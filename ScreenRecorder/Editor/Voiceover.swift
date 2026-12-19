import AppKit
import AVFoundation
import CoreMedia
import SwiftUI

struct VoiceoverSheet: View {
    private enum Phase { case idle, preparing, recording, listening, saving }

    let editor: Editor
    let start: Tick
    @State private var playback = Playback(muted: true)
    @State private var phase = Phase.idle
    @State private var task: Task<Void, Never>?
    @State private var recorder: AVAudioRecorder?
    @State private var audition: AVAudioPlayer?
    @State private var take: URL?
    @State private var elapsed: Tick = 0
    @State private var level: Float = 0
    @State private var issue: String?
    @State private var denied = false
    @State private var microphone = "System microphone"

    private var remaining: Tick { editor.timeline.duration - start }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("Record Voiceover").font(.title3.weight(.semibold))
                Spacer()
                Text((start + elapsed).label).monospacedDigit().foregroundStyle(.secondary)
            }
            PlayerSurface(playback: playback).frame(width: 512, height: 288)
                .background(.black, in: .rect(cornerRadius: 10)).clipShape(.rect(cornerRadius: 10))
            HStack {
                Label(microphone, systemImage: "mic")
                    .lineLimit(1)
                Spacer()
                Meter(level: level).frame(width: 135)
            }
            if let message = issue ?? playback.failure {
                Text(message).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                if denied { Button("Open System Settings") { privacy("Microphone") } }
            } else {
                Text("Video plays muted from the playhead. Listen to your take before adding it to the project.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Cancel") { editor.sheet = nil }.keyboardShortcut(.cancelAction).disabled(phase == .saving)
                Spacer()
                if phase == .recording || phase == .listening {
                    Button("Stop", systemImage: "stop.fill") {
                        if phase == .recording { recorder?.stop() }
                        else { audition?.stop() }
                    }
                    .keyboardShortcut(.defaultAction)
                } else if phase == .idle {
                    if let take {
                        Button("Listen", systemImage: "play.fill") { begin(take) }
                    }
                    Button(take == nil ? "Record" : "Try Again", systemImage: "record.circle") { begin(nil) }
                        .disabled(!playback.ready || remaining < .seconds(0.2))
                    if let take {
                        Button("Use Take") { save(take) }.keyboardShortcut(.defaultAction)
                    }
                } else {
                    ProgressView().controlSize(.small)
                    Text(phase == .saving ? "Saving…" : "Preparing…")
                }
            }
            .controlSize(.large)
        }
        .padding(20)
        .frame(width: 552)
        .interactiveDismissDisabled(phase != .idle)
        .onAppear {
            microphone = AVCaptureDevice.default(for: .audio)?.localizedName ?? microphone
            playback.load(editor.document, at: start)
            if remaining < .seconds(0.2) { issue = "Move the playhead back to leave time for a voiceover." }
        }
        .onDisappear {
            task?.cancel()
            recorder?.stop()
            audition?.stop()
            playback.stop()
            if let take { try? FileManager.default.removeItem(at: take) }
        }
    }

    private func begin(_ input: URL?) {
        issue = nil
        denied = false
        phase = .preparing
        elapsed = 0
        task = Task {
            defer {
                phase = .idle
                level = 0
                playback.pause()
                playback.seek(start)
                recorder = nil
                audition = nil
            }
            do {
                if input == nil, !(await AVCaptureDevice.requestAccess(for: .audio)) {
                    denied = true
                    throw Issue("Allow microphone access to record a voiceover.")
                }
                try Task.checkCancellation()
                guard playback.player.status == .readyToPlay, playback.player.rate == 0,
                      await playback.player.preroll(atRate: 1) else { throw Issue("Could not prepare the preview. Try again.") }
                try Task.checkCancellation()
                if let input { try await listen(input) }
                else { try await record() }
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }

    private func record() async throws {
        let url = URL.temporaryDirectory.appending(component: "Voiceover \(UUID().uuidString).m4a")
        defer { if take != url { try? FileManager.default.removeItem(at: url) } }
        let audio = try AVAudioRecorder(url: url, settings: Profile.aac(channels: 1))
        audio.isMeteringEnabled = true
        guard audio.prepareToRecord() else { throw Issue("Check the microphone and available disk space.") }
        defer { audio.stop() }
        let launch = Tick.host + .seconds(0.3)
        guard audio.record(atTime: audio.deviceCurrentTime + (launch - Tick.host).seconds, forDuration: remaining.seconds)
        else { throw Issue("The system microphone could not start.") }
        recorder = audio
        playback.player.setRate(1, time: start.time, atHostTime: launch.time)
        try await Task.sleep(for: .milliseconds(300))
        phase = .recording
        while audio.isRecording {
            audio.updateMeters()
            level = min(1, max(0, 1 + audio.averagePower(forChannel: 0) / 50))
            elapsed = .seconds(audio.currentTime)
            try await Task.sleep(for: .milliseconds(40))
        }
        let file = try AVAudioPlayer(contentsOf: url)
        guard file.duration >= 0.15 else { throw Issue("Record a slightly longer take.") }
        if let take { try? FileManager.default.removeItem(at: take) }
        take = url
        elapsed = .seconds(file.duration)
    }

    private func listen(_ input: URL) async throws {
        let audio = try AVAudioPlayer(contentsOf: input)
        audio.prepareToPlay()
        let launch = Tick.host + .seconds(0.15)
        guard audio.play(atTime: audio.deviceCurrentTime + (launch - Tick.host).seconds) else {
            throw Issue("This take could not be played.")
        }
        audition = audio
        playback.player.setRate(1, time: start.time, atHostTime: launch.time)
        try await Task.sleep(for: .milliseconds(150))
        phase = .listening
        while audio.isPlaying {
            elapsed = .seconds(audio.currentTime)
            try await Task.sleep(for: .milliseconds(40))
        }
    }

    private func save(_ take: URL) {
        phase = .saving
        task = Task {
            defer { phase = .idle }
            do {
                let file = try await Library.shared.add(take, to: editor.document.url, named: "Voiceover")
                let clips = editor.timeline.clips(from: start)
                editor.change { edit in
                    edit.mix.narrationFile = file
                    edit.mix.narrationStart = clips[0].start
                    edit.mix.narrationClips = clips
                    edit.mix.narration = 1
                }
                editor.sheet = nil
            } catch { issue = error.localizedDescription }
        }
    }
}
