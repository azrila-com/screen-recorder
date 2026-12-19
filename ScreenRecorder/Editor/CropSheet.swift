import AppKit
import SwiftUI

struct CropSheet: View {
    let editor: Editor
    @State private var region: Region
    @State private var drag: Region?
    @State private var frame: NSImage?
    @State private var issue: String?

    init(editor: Editor) {
        self.editor = editor
        let source = editor.source
        let size = CGSize(width: source.size.width / source.scale, height: source.size.height / source.scale)
        _region = State(initialValue: Region(size: size, frame: editor.edit.crop.scaled(to: size)))
    }

    var body: some View {
        VStack(spacing: 17) {
            HStack {
                Text("Crop Source").font(.title3.weight(.semibold))
                Spacer()
                Text(region.frame.pixels(scale: editor.source.scale).size.dimensions + " px")
                    .foregroundStyle(.secondary).monospacedDigit()
            }
            GeometryReader { proxy in
                let source = region.bounds.size
                let bounds = CGRect(origin: .zero, size: proxy.size).fitted(ratio: source.width / source.height)
                let rect = region.frame.normalized(to: source).scaled(to: bounds.size)
                let factor = source.width / bounds.width
                ZStack {
                    Color.black
                    if let frame {
                        Image(nsImage: frame).resizable()
                    } else if let issue {
                        Text(issue).padding()
                    } else { ProgressView() }
                    Path { path in
                        path.addRect(CGRect(origin: .zero, size: bounds.size))
                        path.addRect(rect)
                    }
                    .fill(.black.opacity(0.62), style: FillStyle(eoFill: true))
                    Rectangle().stroke(.white, lineWidth: 1.5)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                    ForEach(region.handles, id: \.self) { handle in
                        Circle().fill(.white).frame(width: 9, height: 9).shadow(radius: 2)
                            .position(handle.point(in: rect))
                    }
                }
                .frame(width: bounds.width, height: bounds.height)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        let start = CGPoint(x: value.startLocation.x * factor, y: value.startLocation.y * factor)
                        let end = CGPoint(x: value.location.x * factor, y: value.location.y * factor)
                        let original = drag ?? region
                        if drag == nil { drag = original }
                        let action = original.action(at: start, tolerance: 11 * factor)
                        region.frame = original.dragging(action, from: start, to: end)
                    }.onEnded { _ in drag = nil })
                .position(x: bounds.midX, y: bounds.midY)
            }
            .frame(height: 330)
            .padding(8)
            .background(Color.workspace, in: .rect(cornerRadius: 10))
            RegionFields(region: $region)
            Divider()
            HStack {
                Button("Reset") { region = Region(size: region.bounds.size) }
                Spacer()
                Button("Discard Changes") { editor.sheet = nil }.keyboardShortcut(.cancelAction)
                Button("Confirm Changes") {
                    let crop = region.frame.normalized(to: region.bounds.size).within(.unit)
                    editor.change { $0.crop = crop }
                    editor.sheet = nil
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 680)
        .task {
            var copy = editor.document
            copy.project.edit.crop = .unit
            copy.project.edit.look = Look(padding: 0, radius: 0, shadow: 0, cursorVisible: false, cameraLayout: .hidden)
            copy.project.edit.effects.removeAll { !$0.kind.isMask }
            do {
                let data = try await Export.frame(copy, at: editor.playback.position, shortSide: 720, cursors: .system)
                frame = NSImage(data: data)
            } catch { issue = error.localizedDescription }
        }
    }
}
