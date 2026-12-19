import CoreGraphics
import Foundation

nonisolated struct Region: Equatable, Sendable {
    enum Handle: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight, left, right, top, bottom

        var horizontal: Int {
            switch self {
            case .topLeft, .left, .bottomLeft: -1
            case .topRight, .right, .bottomRight: 1
            case .top, .bottom: 0
            }
        }

        var vertical: Int {
            switch self {
            case .topLeft, .top, .topRight: -1
            case .bottomLeft, .bottom, .bottomRight: 1
            case .left, .right: 0
            }
        }

        func point(in frame: CGRect) -> CGPoint {
            CGPoint(x: frame.midX + CGFloat(horizontal) * frame.width / 2,
                    y: frame.midY + CGFloat(vertical) * frame.height / 2)
        }
    }

    enum Drag {
        case create, move, resize(Handle)
    }

    let bounds: CGRect
    var frame: CGRect
    var ratio: Double?
    var handles: [Handle] { Handle.allCases.filter { ratio == nil || $0.horizontal * $0.vertical != 0 } }

    init(size: CGSize, frame: CGRect? = nil, ratio: Double? = nil) {
        bounds = CGRect(origin: .zero, size: size)
        self.frame = (frame ?? bounds).within(bounds)
        self.ratio = ratio
        if let ratio { lock(ratio) }
    }

    mutating func lock(_ ratio: Double?) {
        self.ratio = ratio
        if let ratio { frame = frame.fitted(ratio: ratio).roundedInward }
    }

    mutating func resize(width: Double? = nil, height: Double? = nil) {
        var w = min(bounds.width, max(2, width ?? frame.width))
        var h = min(bounds.height, max(2, height ?? frame.height))
        if let ratio {
            if height != nil { w = min(bounds.width, h * ratio) }
            h = min(bounds.height, w / ratio)
            w = h * ratio
        }
        frame = CGRect(x: frame.minX, y: frame.minY, width: max(2, w.rounded()), height: max(2, h.rounded())).within(bounds)
    }

    mutating func move(x: Double? = nil, y: Double? = nil) {
        frame = CGRect(x: x ?? frame.minX, y: y ?? frame.minY, width: frame.width, height: frame.height).within(bounds)
    }

    func action(at point: CGPoint, tolerance: Double) -> Drag {
        if let handle = handles.first(where: { $0.point(in: frame).distance(to: point) <= tolerance }) {
            return .resize(handle)
        }
        return frame.contains(point) ? .move : .create
    }

    func dragging(_ drag: Drag, from start: CGPoint, to end: CGPoint) -> CGRect {
        let dx = (end.x - start.x).rounded()
        let dy = (end.y - start.y).rounded()
        var a: CGPoint
        var b: CGPoint

        switch drag {
        case .move: return frame.offsetBy(dx: dx, dy: dy).within(bounds)
        case .create:
            a = CGPoint(x: start.x.rounded(), y: start.y.rounded())
            b = CGPoint(x: end.x.rounded(), y: end.y.rounded())
        case .resize(let handle):
            a = CGPoint(x: handle.horizontal > 0 ? frame.minX : frame.maxX, y: handle.vertical > 0 ? frame.minY : frame.maxY)
            b = CGPoint(x: handle.horizontal > 0 ? frame.maxX + dx : frame.minX + dx,
                        y: handle.vertical > 0 ? frame.maxY + dy : frame.minY + dy)
            if handle.horizontal == 0 { b.x = frame.minX }
            if handle.vertical == 0 { b.y = frame.minY }
        }

        b.x = max(0, min(bounds.width, b.x))
        b.y = max(0, min(bounds.height, b.y))
        var width = abs(b.x - a.x)
        var height = abs(b.y - a.y)
        if let ratio {
            let limitX = b.x < a.x ? a.x : bounds.maxX - a.x
            let limitY = b.y < a.y ? a.y : bounds.maxY - a.y
            width = min(limitX, limitY * ratio, max(width, height * ratio))
            height = width / ratio
        }
        guard width >= 2, height >= 2 else { return frame }
        return CGRect(x: b.x < a.x ? a.x - width.rounded() : a.x,
                      y: b.y < a.y ? a.y - height.rounded() : a.y,
                      width: width.rounded(), height: height.rounded()).within(bounds)
    }
}

nonisolated extension CGRect {
    var roundedInward: CGRect {
        CGRect(x: ceil(minX), y: ceil(minY), width: max(2, floor(maxX) - ceil(minX)), height: max(2, floor(maxY) - ceil(minY)))
    }

    func pixels(scale: CGFloat) -> CGRect {
        let left = (minX * scale).rounded()
        let top = (minY * scale).rounded()
        let right = (maxX * scale).rounded()
        let bottom = (maxY * scale).rounded()
        return CGRect(x: left, y: top, width: floor((right - left) / 2) * 2, height: floor((bottom - top) / 2) * 2)
    }
}

nonisolated extension CGSize {
    var dimensions: String { "\(Int(width.rounded())) × \(Int(height.rounded()))" }
}
