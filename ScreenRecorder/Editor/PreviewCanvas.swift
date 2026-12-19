import AppKit
import SwiftUI

struct PreviewCanvas: View {
    let editor: Editor
    @State private var offset = CGSize.zero
    @State private var beforeDrag = CGSize.zero
    @State private var baseScale: Double?

    var body: some View {
        GeometryReader { proxy in
            let size = editor.edit.outputSize(for: editor.source.size, shortSide: editor.playback.previewSize / editor.playback.quality)
            let width = max(2, proxy.size.width - (editor.preview ? 20 : 92))
            let height = max(2, proxy.size.height - 12)
            let factor = min(width / size.width, height / size.height) * editor.viewScale
            let output = CGSize(width: size.width * factor, height: size.height * factor)
            ZStack {
                Color.workspace
                ZStack {
                    Rectangle().fill(.black)
                    PlayerSurface(playback: editor.playback)
                    if editor.reel { ReelGuides() }
                    if let failure = editor.playback.failure {
                        ContentUnavailableView("Preview Unavailable", systemImage: "exclamationmark.triangle",
                                               description: Text(failure)).background(.black.opacity(0.7))
                    } else if !editor.playback.ready {
                        ProgressView().controlSize(.small)
                    }
                    if !editor.preview, (editor.tool != nil || editor.selectedEffect != nil), let plan = editor.playback.renderPlan {
                        Drawing(editor: editor, plan: plan, size: output)
                    } else if editor.viewScale <= 1 {
                        Color.clear.contentShape(Rectangle()).onTapGesture { editor.playback.toggle() }
                    }
                }
                .frame(width: output.width, height: output.height)
                .clipShape(.rect(cornerRadius: 4))
                .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(0.09), lineWidth: 1) }
                .shadow(color: .black.opacity(0.25), radius: 16, y: 6)
                .offset(offset)
                .gesture(DragGesture().onChanged { value in
                    let x = max(0, (output.width - width) / 2)
                    let y = max(0, (output.height - height) / 2)
                    offset = CGSize(width: min(x, max(-x, beforeDrag.width + value.translation.width)),
                                    height: min(y, max(-y, beforeDrag.height + value.translation.height)))
                }.onEnded { _ in beforeDrag = offset }, isEnabled: editor.viewScale > 1 && editor.tool == nil && editor.selectedEffect == nil)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
            .simultaneousGesture(MagnifyGesture().onChanged { gesture in
                let origin = baseScale ?? editor.viewScale
                baseScale = origin
                editor.viewScale = min(4, max(0.25, origin * gesture.magnification))
            }.onEnded { _ in baseScale = nil })
            .onChange(of: editor.viewScale) { _, scale in
                if scale <= 1 { offset = .zero; beforeDrag = .zero }
            }
            .overlay(alignment: .leading) {
                if !editor.preview {
                    ToolRail(editor: editor)
                        .scaleEffect(min(1, max(0.72, (proxy.size.height - 8) / 213)), anchor: .leading)
                        .padding(.leading, 12)
                }
            }
        }
    }
}

private struct ToolRail: View {
    let editor: Editor
    var body: some View {
        VStack(spacing: 4) {
            ForEach([Effect.Kind.zoom, .loupe, .cover, .blur, .highlight], id: \.self) { kind in
                IconButton(kind.rawValue, kind.symbol, selected: editor.tool == kind) { editor.useTool(kind) }
                    .foregroundStyle(editor.tool == kind ? Color.lilac : Color.white.opacity(0.72))
            }
            Divider().frame(width: 18)
            IconButton("Review Before Sharing", "checkmark.shield") { editor.perform(.review) }
                .foregroundStyle(editor.review.progress == nil ? Color.white.opacity(0.72) : Color.lilac)
        }
        .padding(4)
        .background(.regularMaterial, in: .rect(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(.white.opacity(0.09)) }
    }
}

private struct Drawing: View {
    let editor: Editor
    let plan: Plan
    let size: CGSize
    @State private var drag: Region?
    @State private var previewRect: CGRect?
    @State private var target: CGPoint?
    @State private var pointer: CGPoint?

    var body: some View {
        let stage = plan.stage(at: editor.playback.position, size: size)
        let selected = editor.selectedEffect
        let current = selected.flatMap { $0.range.contains(stage.sourceTime) ? $0 : nil }
        let kind = editor.tool ?? current?.kind
        ZStack {
            Color.clear
            if stage.layout != .full {
                if let rect = previewRect ?? current.flatMap({ $0.kind.isMask ? $0.rect(at: stage.sourceTime) : nil }) {
                    let frame = stage.outputRect(rect).intersection(stage.screen)
                    if !frame.isNull {
                        Rectangle().stroke(.white, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                            .background(previewRect == nil ? Color.clear : .lilac.opacity(0.16))
                            .frame(width: frame.width, height: frame.height).position(x: frame.midX, y: frame.midY)
                        if current?.finding == nil {
                            ForEach(Region.Handle.allCases, id: \.self) { handle in
                                Circle().fill(.white).frame(width: 7, height: 7).shadow(radius: 1)
                                    .position(handle.point(in: frame))
                            }
                        }
                    }
                }
                if let point = target ?? current.flatMap({ $0.kind.isZoom && !$0.automatic ? $0.point : nil }) {
                    let center = stage.outputPoint(point)
                    if stage.screen.contains(center) {
                        Image(systemName: "plus.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.black, .white)
                            .font(.title3).shadow(radius: 2).position(center)
                    }
                }
                if let pointer, let tool = editor.tool {
                    Text(tool.isMask ? "Drag to \(tool.rawValue.lowercased())" : "Click to add \(tool.rawValue.lowercased())")
                        .font(.callout.weight(.medium)).padding(.horizontal, 9).padding(.vertical, 5)
                        .background(.black.opacity(0.8), in: .capsule)
                        .position(x: min(size.width - 70, max(70, pointer.x + 76)), y: min(size.height - 18, pointer.y + 22))
                }
            } else {
                Text("Choose a layout with a screen to place this effect.").padding(8).background(.regularMaterial, in: .capsule)
            }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let location): pointer = location
            case .ended: pointer = nil
            }
        }
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard let kind, stage.layout != .full, stage.screen.insetBy(dx: -5, dy: -5).contains(value.startLocation) else { return }
                editor.playback.pause()
                if kind.isZoom {
                    target = stage.sourcePoint(value.location)
                } else if kind.isMask, current?.finding == nil {
                    let sourceSize = editor.source.size
                    let start = stage.sourcePoint(value.startLocation).scaled(to: sourceSize)
                    let end = stage.sourcePoint(value.location).scaled(to: sourceSize)
                    let first = drag ?? Region(size: sourceSize, frame: current?.rect.scaled(to: sourceSize))
                    if drag == nil { drag = first }
                    let action: Region.Drag = editor.tool != nil ? .create :
                        first.action(at: start, tolerance: 9 * sourceSize.width * stage.visible.width / stage.screen.width)
                    if case .create = action, (abs(start.x - end.x) < 2 || abs(start.y - end.y) < 2) { return }
                    previewRect = first.dragging(action, from: start, to: end).normalized(to: sourceSize)
                }
            }
            .onEnded { _ in
                if let tool = editor.tool, target != nil || previewRect != nil {
                    editor.add(tool, point: target, rect: previewRect)
                } else if let current {
                    editor.update(current.id) { effect in
                        if let target { effect.point = target; effect.automatic = false }
                        if let previewRect { effect.rect = previewRect }
                    }
                } else if editor.tool == nil { editor.select(nil) }
                drag = nil
                target = nil
                previewRect = nil
            })
    }
}

private struct ReelGuides: View {
    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                Color.black.opacity(0.25).frame(height: proxy.size.height * 0.12)
                HStack {
                    Spacer()
                    VStack(spacing: 14) {
                        Spacer()
                        ForEach(["heart", "bubble.right", "paperplane", "ellipsis"], id: \.self) { Image(systemName: $0) }
                    }
                    .frame(width: max(24, proxy.size.width * 0.13))
                    .padding(.bottom, 10).background(.black.opacity(0.24))
                }
                HStack {
                    VStack(alignment: .leading, spacing: 7) {
                        Capsule().frame(width: proxy.size.width * 0.35, height: 5)
                        Capsule().frame(width: proxy.size.width * 0.62, height: 5)
                    }.padding(.leading, 12)
                    Spacer()
                }
                .frame(height: proxy.size.height * 0.2).background(.black.opacity(0.26))
            }
            .foregroundStyle(.white.opacity(0.85))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

nonisolated extension CGPoint {
    func scaled(to size: CGSize) -> CGPoint { CGPoint(x: x * size.width, y: y * size.height) }
}
