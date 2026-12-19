import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import Foundation

nonisolated extension RGB {
    var ci: CIColor { CIColor(red: red, green: green, blue: blue) }
}

nonisolated extension CIImage {
    static func solid(_ color: CIColor, in rect: CGRect) -> CIImage {
        CIImage(color: color).cropped(to: rect)
    }

    static func rounded(_ rect: CGRect, radius: Double, color: CIColor = .white) -> CIImage {
        guard radius > 0 else { return solid(color, in: rect) }
        let filter = CIFilter.roundedRectangleGenerator()
        filter.extent = rect
        filter.radius = Float(min(radius, min(rect.width, rect.height) / 2))
        filter.color = color
        return filter.outputImage?.cropped(to: rect) ?? solid(color, in: rect)
    }

    func clipped(to mask: CIImage, background: CIImage = .empty()) -> CIImage {
        applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputMaskImageKey: mask, kCIInputBackgroundImageKey: background,
        ])
    }

    func placed(in rect: CGRect) -> CIImage {
        let scale = max(rect.width / extent.width, rect.height / extent.height)
        return transformed(by: CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                                 tx: rect.midX - extent.midX * scale, ty: rect.midY - extent.midY * scale))
            .cropped(to: rect)
    }

    func atOrigin() -> CIImage {
        transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
    }

    func oriented(_ transform: CGAffineTransform) -> CIImage {
        guard !transform.isIdentity else { return self }
        let flip = CGAffineTransform(scaleX: 1, y: -1)
        return transformed(by: flip.concatenating(transform).concatenating(flip)).atOrigin()
    }
}

nonisolated enum Layers {
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    static let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: space,
                                            .workingFormat: CIFormat.RGBA8, .name: "Screen Recorder"])

    static func backdrop(_ look: Look, bounds: CGRect, image: CIImage?) -> CIImage {
        switch look.background {
        case .color:
            return .solid(look.startColor.ci, in: bounds)
        case .gradient:
            let filter = CIFilter.linearGradient()
            let angle = look.angle * .pi / 180
            let dx = cos(angle) * bounds.width * 0.7071
            let dy = sin(angle) * bounds.height * 0.7071
            filter.point0 = CGPoint(x: bounds.midX - dx, y: bounds.midY + dy)
            filter.point1 = CGPoint(x: bounds.midX + dx, y: bounds.midY - dy)
            filter.color0 = look.startColor.ci
            filter.color1 = look.endColor.ci
            return filter.outputImage?.cropped(to: bounds) ?? .solid(look.startColor.ci, in: bounds)
        case .image:
            guard let image else { return .solid(.black, in: bounds) }
            let fitted = image.placed(in: bounds)
            guard look.blur > 0 else { return fitted }
            return fitted.clampedToExtent().applyingGaussianBlur(sigma: look.blur * min(bounds.width, bounds.height) / 1080)
                .cropped(to: bounds)
        }
    }

    static func border(_ rect: CGRect, thickness: Double, color: CIColor) -> CIImage {
        let filter = CIFilter.roundedRectangleStrokeGenerator()
        filter.extent = rect.insetBy(dx: thickness / 2, dy: thickness / 2)
        filter.width = Float(thickness)
        filter.radius = Float((rect.width - thickness) / 2)
        filter.color = color
        return filter.outputImage?.cropped(to: rect) ?? .empty()
    }

    static func label(_ text: String, fontSize: Double, bounds: CGSize) -> CIImage? {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .empty() }
        let range = CFRange(location: 0, length: 0)
        let style = withUnsafePointer(to: CTTextAlignment.center) { alignment in
            var setting = CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: alignment)
            return CTParagraphStyleCreate(&setting, 1)
        }
        let inset = fontSize * 0.3
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateUIFontForLanguage(.emphasizedSystem, fontSize, nil)!,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): style,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let setter = CTFramesetterCreateWithAttributedString(string)
        let spaceForText = CGSize(width: max(1, bounds.width * 0.9 - 4 * inset), height: bounds.height * 0.4)
        var fit = CFRange()
        let size = CTFramesetterSuggestFrameSizeWithConstraints(setter, range, nil, spaceForText, &fit)
        guard fit.length == string.length else {
            guard fontSize > 4 else { return nil }
            return label(text, fontSize: fontSize * 0.85, bounds: bounds)
        }
        let width = ceil(size.width + 4 * inset)
        let height = ceil(size.height + 2 * inset)
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        guard let canvas = CGContext(data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8, bytesPerRow: 0,
                                     space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let path = CGPath(roundedRect: rect, cornerWidth: inset, cornerHeight: inset, transform: nil)
        canvas.addPath(path)
        canvas.setFillColor(CGColor(gray: 0, alpha: 0.82))
        canvas.fillPath()
        let area = CGPath(rect: rect.insetBy(dx: inset * 2 - 1, dy: inset - 1), transform: nil)
        let frame = CTFramesetterCreateFrame(setter, range, area, nil)
        guard CTFrameGetVisibleStringRange(frame).length == string.length else { return nil }
        CTFrameDraw(frame, canvas)
        return canvas.makeImage().map { CIImage(cgImage: $0) }
    }
}

nonisolated struct CursorArt: Sendable {
    struct Glyph: Sendable {
        let image: CIImage
        let tip: CGPoint
    }
    let glyphs: [Pointer.Shape: Glyph]

    func image(for pointer: Pointer, size: Double, at point: CGPoint, dot: Bool) -> CIImage {
        guard !dot, let glyph = glyphs[pointer.shape] ?? glyphs[.arrow] else {
            let side = size * 0.62
            let rect = CGRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side)
            return CIImage.rounded(rect.insetBy(dx: side * 0.08, dy: side * 0.08), radius: side / 2,
                                   color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.6))
                .composited(over: .rounded(rect, radius: side / 2, color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.8)))
        }
        let scale = size / glyph.image.extent.height
        let offset = CGPoint(x: glyph.tip.x * scale, y: glyph.tip.y * scale)
        return glyph.image.transformed(by: CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                                             tx: point.x - offset.x, ty: point.y - offset.y))
    }
}
