import CoreGraphics
import CoreImage
import Foundation

nonisolated final class Renderer: @unchecked Sendable {
    let plan: Plan
    let size: CGSize
    let cursors: CursorArt
    private let image: CIImage?
    private let labels = NSCache<NSString, CIImage>()
    private let bases = NSCache<NSString, CIImage>()

    private var bounds: CGRect { CGRect(origin: .zero, size: size) }
    private var unit: Double { min(size.width, size.height) / 1080 }
    private var look: Look { plan.edit.look }

    init(plan: Plan, size: CGSize, cursors: CursorArt, image: CIImage?) {
        self.plan = plan
        self.size = size
        self.cursors = cursors
        self.image = image
        labels.countLimit = 12
        bases.countLimit = 2
    }

    func frame(screen: CIImage, camera: CIImage?, at time: Tick) throws -> CIImage {
        let stage = plan.stage(at: time, size: size)
        let destination = stage.screen.flipped(in: size.height)
        var frame = base(for: stage)
        if stage.layout != .full {
            var layer = protected(screen, in: stage)
            let visible = stage.visible.scaled(to: screen.extent.size).flipped(in: screen.extent.height)
            layer = layer.cropped(to: visible).placed(in: destination)
            layer = pointer(over: layer, in: stage)
            if let glass = stage.loupe {
                layer = loupe(glass, over: layer, in: stage)
            }
            let shape = CIImage.rounded(destination, radius: look.radius * unit)
            frame = layer.cropped(to: destination).clipped(to: shape, background: frame)
        }

        if let camera, let target = stage.camera {
            let rect = target.flipped(in: size.height)
            let radius: Double = switch stage.layout {
            case .overlay: rect.width * look.cameraRoundness / 2
            case .split: look.radius * unit
            default: 0
            }
            let layer = look.cameraMirror ? camera.transformed(by: CGAffineTransform(scaleX: -1, y: 1)) : camera
            frame = layer.placed(in: rect).clipped(to: .rounded(rect, radius: radius), background: frame)
        }

        if let caption = stage.caption, !caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let height = size.height * look.captionSize
            frame = try label(caption, height: height, top: look.captionTop, over: frame)
        }
        if let keys = stage.shortcut {
            frame = try label(keys, height: min(size.width, size.height) * look.shortcutSize,
                              top: !look.captionTop, over: frame)
        }
        return frame.cropped(to: bounds)
    }

    private func base(for stage: Stage) -> CIImage {
        let key = "\(stage.layout.rawValue)\(stage.screen)" as NSString
        if let cached = bases.object(forKey: key) { return cached }
        var base = Layers.backdrop(look, bounds: bounds, image: image)
        if stage.layout == .full { return base }
        let rect = stage.screen.flipped(in: size.height)
        let width = look.border * unit
        let outside = rect.insetBy(dx: -width, dy: -width)
        let radius = look.radius * unit + width
        if look.shadow > 0 {
            let shadow = CIImage.rounded(outside.offsetBy(dx: 0, dy: -14 * unit), radius: radius,
                                         color: CIColor(red: 0, green: 0, blue: 0, alpha: look.shadow))
                .applyingGaussianBlur(sigma: 28 * unit)
            base = shadow.composited(over: base)
        }
        if width > 0 {
            let border = CIImage.rounded(outside, radius: radius, color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.55))
            base = border.composited(over: base)
        }
        if let rendered = Layers.context.createCGImage(base, from: bounds, format: .RGBA8, colorSpace: Layers.space) {
            base = CIImage(cgImage: rendered)
            bases.setObject(base, forKey: key)
        }
        return base
    }

    private func protected(_ source: CIImage, in stage: Stage) -> CIImage {
        var result = source
        var covers: [CIImage] = []
        for mask in stage.effects where mask.kind == .cover {
            let rect = mask.rect(at: stage.sourceTime).scaled(to: source.extent.size).flipped(in: source.extent.height).integral
            let cover = CIImage.solid(mask.color.ci, in: rect)
            covers.append(cover)
            result = cover.composited(over: result)
        }
        for mask in stage.effects where mask.kind == .blur || mask.kind == .highlight {
            let rect = mask.rect(at: stage.sourceTime).scaled(to: source.extent.size).flipped(in: source.extent.height).integral
            if mask.kind == .blur {
                let patch = result.clampedToExtent().applyingGaussianBlur(sigma: max(4, 64 * mask.strength)).cropped(to: rect)
                result = patch.composited(over: result)
            } else {
                let dim = CIImage.solid(CIColor(red: 0, green: 0, blue: 0, alpha: mask.strength), in: source.extent)
                result = result.cropped(to: rect).composited(over: dim.composited(over: result))
            }
        }
        if stage.effects.contains(where: { $0.kind == .blur }) {
            for cover in covers { result = cover.composited(over: result) }
        }
        return result
    }

    private func pointer(over image: CIImage, in stage: Stage) -> CIImage {
        let time = stage.sourceTime
        let clip = stage.span.clip
        var result = image

        if look.ripple, let click = plan.events.lastClick(at: time, clip: clip) {
            let point = stage.outputPoint(click.point)
            let progress = (time - click.time).seconds / 0.45
            let side = (24 + 70 * progress) * unit
            let rect = CGRect(x: point.x - side / 2, y: size.height - point.y - side / 2, width: side, height: side)
            let color = look.clickColor
            let ring = Layers.border(rect, thickness: 3 * unit, color: CIColor(red: color.red, green: color.green,
                                                                              blue: color.blue, alpha: 1 - progress))
            result = ring.composited(over: result)
        }

        guard plan.hasCursor, look.cursorVisible, !clip.hideCursor,
              let pointer = plan.events.pointer(at: time, clip: clip, motion: look.cursorMotion) else { return result }
        let location = stage.outputPoint(pointer.point)
        var glyph = cursors.image(for: pointer, size: look.cursorSize * unit,
                                  at: CGPoint(x: location.x, y: size.height - location.y), dot: look.cursorDot)
        if look.cursorIdle > 0 {
            let alpha = max(0, min(1, 1 - ((time - pointer.time).seconds - look.cursorIdle) * 5))
            if alpha == 0 { return result }
            if alpha < 1 {
                glyph = glyph.applyingFilter("CIColorMatrix", parameters: [
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha)
                ])
            }
        }
        return glyph.composited(over: result)
    }

    private func loupe(_ block: Effect, over image: CIImage, in stage: Stage) -> CIImage {
        let point = stage.outputPoint(block.point)
        let side = block.diameter * min(stage.screen.width, stage.screen.height)
        let rect = CGRect(x: point.x - side / 2, y: size.height - point.y - side / 2, width: side, height: side)
        let scale = block.level
        let zoom = image.transformed(by: CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                                           tx: (1 - scale) * rect.midX, ty: (1 - scale) * rect.midY))
        let inner = zoom.cropped(to: rect).clipped(to: .rounded(rect, radius: side / 2), background: image)
        let rim = Layers.border(rect, thickness: 3 * unit, color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.8))
        return rim.composited(over: inner)
    }

    private func label(_ text: String, height: Double, top: Bool, over image: CIImage) throws -> CIImage {
        let key = "\(height)-\(text)" as NSString
        let title: CIImage
        if let cached = labels.object(forKey: key) {
            title = cached
        } else if let rendered = Layers.label(text, fontSize: height, bounds: size) {
            labels.setObject(rendered, forKey: key)
            title = rendered
        } else {
            throw Issue("A caption does not fit. Try splitting it into shorter phrases.")
        }
        let y = top ? size.height * 0.94 - title.extent.height : size.height * 0.06
        return title.transformed(by: CGAffineTransform(translationX: (bounds.midX - title.extent.midX).rounded(), y: y.rounded()))
            .composited(over: image)
    }
}
