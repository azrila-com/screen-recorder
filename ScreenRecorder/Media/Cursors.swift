import AppKit
import CoreImage

extension CursorArt {
    @MainActor static let system: CursorArt = {
        let cursors: [Pointer.Shape: NSCursor] = [
            .arrow: .arrow, .text: .iBeam, .hand: .pointingHand, .grab: .closedHand, .cross: .crosshair,
            .horizontal: .columnResize, .vertical: .rowResize
        ]
        return CursorArt(glyphs: cursors.compactMapValues { cursor in
            let image = cursor.image
            var rect = CGRect(origin: .zero, size: image.size)
            guard let bitmap = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
            let tip = CGPoint(x: cursor.hotSpot.x * Double(bitmap.width) / image.size.width,
                              y: (1 - cursor.hotSpot.y / image.size.height) * Double(bitmap.height))
            return Glyph(image: CIImage(cgImage: bitmap), tip: tip)
        })
    }()
}
