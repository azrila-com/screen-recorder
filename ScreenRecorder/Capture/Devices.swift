import AVFoundation
import CoreGraphics
import CoreMedia
import CoreMediaIO
import CoreVideo
import Foundation
import Observation

nonisolated struct Device: Identifiable, Sendable, Equatable, Codable {
    enum Kind: String, CaseIterable, Sendable {
        case camera = "Camera", microphone = "Microphone", device = "Device"
        var role: Track.Role {
            switch self {
            case .camera: .camera
            case .microphone: .microphone
            case .device: .screen
            }
        }

        var type: AVMediaType { self == .microphone ? .audio : .video }
        var privacy: String { self == .microphone ? "Microphone" : "Camera" }
    }
    let id: String
    let name: String

    @concurrent static func choices(_ kind: Kind) async -> [Device] {
        if kind == .device {
            var property = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
                                                     mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                                     mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
            var enabled: UInt32 = 1
            let result = CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &property, 0, nil,
                                                   UInt32(MemoryLayout.size(ofValue: enabled)), &enabled)
            guard result == noErr else { return [] }
        }
        let types: [AVCaptureDevice.DeviceType] = switch kind {
        case .camera: [.builtInWideAngleCamera, .external, .continuityCamera, .deskViewCamera]
        case .microphone: [.microphone, .external]
        case .device: [.external]
        }
        let media: AVMediaType = kind == .device ? .muxed : kind.type
        let available = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: media, position: .unspecified)
        return available.devices.filter { device in
            device.isConnected && (kind != .camera || !device.hasMediaType(.muxed))
        }.map { Device(id: $0.uniqueID, name: $0.localizedName) }
    }
}

nonisolated final class Feed: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    let device: Device
    let kind: Device.Kind
    private let queue: DispatchQueue
    private let report: @Sendable (CGSize, Float) -> Void
    private weak var take: Take?
    private var lastLevel: Tick = 0
    private var size: CGSize = .zero

    init(_ device: Device, kind: Device.Kind, queue: DispatchQueue, report: @escaping @Sendable (CGSize, Float) -> Void) {
        self.device = device
        self.kind = kind
        self.queue = queue
        self.report = report
    }

    func start(limit: Int) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    guard let source = AVCaptureDevice(uniqueID: device.id), source.isConnected else {
                        throw Issue("“\(device.name)” is disconnected. Reconnect it or choose another input.")
                    }
                    let input = try AVCaptureDeviceInput(device: source)
                    guard session.canAddInput(input) else { throw Issue("“\(device.name)” is in use or unavailable.") }
                    session.addInput(input)
                    if kind == .microphone {
                        let output = AVCaptureAudioDataOutput()
                        guard session.canAddOutput(output) else { throw Issue("Cannot read this microphone.") }
                        session.addOutput(output)
                        output.setSampleBufferDelegate(self, queue: queue)
                    } else {
                        if kind == .camera {
                            let options: [(Int, AVCaptureSession.Preset)] = [
                                (2160, .hd4K3840x2160), (1080, .hd1920x1080), (720, .hd1280x720), (480, .vga640x480)
                            ]
                            if let preset = options.first(where: { $0.0 <= limit && session.canSetSessionPreset($0.1) }) {
                                session.sessionPreset = preset.1
                            }
                        }
                        let output = AVCaptureVideoDataOutput()
                        output.alwaysDiscardsLateVideoFrames = true
                        guard session.canAddOutput(output) else { throw Issue("Cannot read video from “\(device.name)”.") }
                        session.addOutput(output)
                        if output.availableVideoPixelFormatTypes.contains(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) {
                            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
                        }
                        output.setSampleBufferDelegate(self, queue: queue)
                    }
                    session.startRunning()
                    guard session.isRunning else { throw Issue("“\(device.name)” didn’t start. Check the connection and access in System Settings.") }
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func record(_ take: Take?) {
        queue.async { [self] in self.take = take }
    }

    func stop() {
        queue.async { [self] in
            take = nil
            if session.isRunning { session.stopRunning() }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if kind == .microphone {
            let now = Tick.host
            if take == nil, now - lastLevel >= .seconds(0.08) {
                lastLevel = now
                let power = connection.audioChannels.map(\.averagePowerLevel).max() ?? -100
                report(.zero, min(1, max(0, (power + 60) / 60)))
            }
        } else if let buffer = sampleBuffer.imageBuffer {
            let frameSize = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
            if size != frameSize {
                size = frameSize
                report(size, 0)
            }
        }
        take?.consume(sampleBuffer, role: kind.role, clock: session.synchronizationClock)
    }
}

@Observable final class Inputs {
    let queue = DispatchQueue(label: "com.azrila.screenrecorder.samples", qos: .userInitiated)
    private(set) var choices: [Device.Kind: [Device]] = [:]
    private(set) var feeds: [Device.Kind: Feed] = [:]
    private(set) var sizes: [Device.Kind: CGSize] = [:]
    private(set) var pending: [Device.Kind: Device] = [:]
    private(set) var level: Float = 0
    private(set) var errors: [Device.Kind: String] = [:]
    var includeDevice = false
    @ObservationIgnored var onLoss: ((Device.Kind, String) -> Void)?
    @ObservationIgnored private var discovery: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init() {
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            let token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
            observers.append(token)
        }
    }

    func refresh() {
        discovery?.cancel()
        discovery = Task {
            for kind in Device.Kind.allCases where kind != .device || includeDevice {
                let available = await Device.choices(kind)
                guard !Task.isCancelled else { return }
                if choices[kind] != available { choices[kind] = available }
                if let feed = feeds[kind], !available.contains(where: { $0.id == feed.device.id }) {
                    clear(kind)
                    let message = "“\(feed.device.name)” disconnected."
                    errors[kind] = message
                    onLoss?(kind, message)
                }
            }
        }
    }

    func select(_ device: Device?, for kind: Device.Kind, limit: Int = 1080) {
        clear(kind)
        guard let device else { return }
        pending[kind] = device
        Task { [self] in
            let granted = await AVCaptureDevice.requestAccess(for: kind.type)
            guard pending[kind] == device else { return }
            guard granted else {
                pending[kind] = nil
                errors[kind] = "Allow \(kind.privacy) access in System Settings or record without this input."
                return
            }
            let feed = Feed(device, kind: kind, queue: queue) { [weak self] size, level in
                Task { @MainActor in
                    guard let self, self.feeds[kind]?.device == device || self.pending[kind] == device else { return }
                    if kind == .microphone { self.level = level } else { self.sizes[kind] = size }
                }
            }
            do {
                try await feed.start(limit: limit)
                guard pending[kind] == device else { return feed.stop() }
                pending[kind] = nil
                feeds[kind] = feed
            } catch {
                guard pending[kind] == device else { return }
                pending[kind] = nil
                errors[kind] = error.localizedDescription
            }
        }
    }

    func clear(_ kind: Device.Kind) {
        if pending[kind] != nil { pending[kind] = nil }
        if let feed = feeds[kind] {
            feeds[kind] = nil
            feed.stop()
        }
        if sizes[kind] != nil { sizes[kind] = nil }
        if errors[kind] != nil { errors[kind] = nil }
        if kind == .microphone && level != 0 { level = 0 }
    }

    func stop() {
        discovery?.cancel()
        for kind in Device.Kind.allCases { clear(kind) }
    }
}
