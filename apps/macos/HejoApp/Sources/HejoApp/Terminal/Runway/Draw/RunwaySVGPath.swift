// 시안의 SVG 경로 글(M·L·H·V·Q·C·A·Z와 소문자)을 SwiftUI `Path`로 옮긴다. 시안의 모양을 글자 그대로 쓰기 위한 것이다.
// 고정된 글은 한 번만 읽어 두고(`cached`), 값이 바뀌는 모양은 `Path` 함수로 직접 만든다.
import Foundation
import SwiftUI

enum RunwaySVGPath {
    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        var paths: [String: Path] = [:]
    }

    private static let cache = Cache()

    /// 고정된 경로 글을 한 번만 읽는다.
    static func cached(_ data: String) -> Path {
        cache.lock.lock()
        if let path = cache.paths[data] {
            cache.lock.unlock()
            return path
        }
        cache.lock.unlock()
        let path = parse(data)
        cache.lock.lock()
        cache.paths[data] = path
        cache.lock.unlock()
        return path
    }

    /// 경로 글을 읽는다.
    static func parse(_ data: String) -> Path {
        var scanner = Scanner(Array(data.utf8))
        var path = Path()
        var current = CGPoint.zero
        var start = CGPoint.zero
        var command: UInt8 = 0
        while true {
            scanner.skipSeparators()
            guard let byte = scanner.peek() else { break }
            if Scanner.isCommand(byte) {
                command = byte
                scanner.index += 1
            } else if command == 0 {
                break
            }
            let relative = command >= 97
            let base = relative ? current : .zero
            switch command | 0x20 {
            case 109:  // m
                guard let x = scanner.number(), let y = scanner.number() else { return path }
                current = CGPoint(x: base.x + x, y: base.y + y)
                start = current
                path.move(to: current)
                command = relative ? 108 : 76  // 뒤따르는 짝은 선
            case 108:  // l
                guard let x = scanner.number(), let y = scanner.number() else { return path }
                current = CGPoint(x: base.x + x, y: base.y + y)
                path.addLine(to: current)
            case 104:  // h
                guard let x = scanner.number() else { return path }
                current = CGPoint(x: (relative ? current.x : 0) + x, y: current.y)
                path.addLine(to: current)
            case 118:  // v
                guard let y = scanner.number() else { return path }
                current = CGPoint(x: current.x, y: (relative ? current.y : 0) + y)
                path.addLine(to: current)
            case 113:  // q
                guard let cx = scanner.number(), let cy = scanner.number(), let x = scanner.number(), let y = scanner.number()
                else { return path }
                let control = CGPoint(x: base.x + cx, y: base.y + cy)
                current = CGPoint(x: base.x + x, y: base.y + y)
                path.addQuadCurve(to: current, control: control)
            case 99:  // c
                guard let c1x = scanner.number(), let c1y = scanner.number(), let c2x = scanner.number(),
                    let c2y = scanner.number(), let x = scanner.number(), let y = scanner.number()
                else { return path }
                current = CGPoint(x: base.x + x, y: base.y + y)
                path.addCurve(
                    to: current, control1: CGPoint(x: base.x + c1x, y: base.y + c1y),
                    control2: CGPoint(x: base.x + c2x, y: base.y + c2y))
            case 97:  // a
                guard let rx = scanner.number(), let ry = scanner.number(), let angle = scanner.number(),
                    let large = scanner.flag(), let sweep = scanner.flag(), let x = scanner.number(), let y = scanner.number()
                else { return path }
                let end = CGPoint(x: base.x + x, y: base.y + y)
                addArc(&path, from: current, to: end, rx: rx, ry: ry, rotation: angle, large: large, sweep: sweep)
                current = end
            case 122:  // z
                path.closeSubpath()
                current = start
                command = 0
            default:
                return path
            }
        }
        return path
    }

    /// SVG 호(끝점 표기)를 3차 곡선 몇 개로 옮긴다.
    static func addArc(
        _ path: inout Path, from p0: CGPoint, to p1: CGPoint, rx rxIn: CGFloat, ry ryIn: CGFloat, rotation: CGFloat,
        large: Bool, sweep: Bool
    ) {
        var rx = abs(rxIn), ry = abs(ryIn)
        guard rx > 0, ry > 0, p0 != p1 else {
            path.addLine(to: p1)
            return
        }
        let phi = rotation * .pi / 180
        let cosPhi = cos(phi), sinPhi = sin(phi)
        let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
        let x1 = cosPhi * dx + sinPhi * dy
        let y1 = -sinPhi * dx + cosPhi * dy
        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 {
            rx *= sqrt(lambda)
            ry *= sqrt(lambda)
        }
        let num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let den = rx * rx * y1 * y1 + ry * ry * x1 * x1
        var coef = den == 0 ? 0 : sqrt(max(0, num / den))
        if large == sweep { coef = -coef }
        let cx1 = coef * rx * y1 / ry
        let cy1 = -coef * ry * x1 / rx
        let cx = cosPhi * cx1 - sinPhi * cy1 + (p0.x + p1.x) / 2
        let cy = sinPhi * cx1 + cosPhi * cy1 + (p0.y + p1.y) / 2
        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let a = atan2(ux * vy - uy * vx, ux * vx + uy * vy)
            return a
        }
        let theta1 = angle(1, 0, (x1 - cx1) / rx, (y1 - cy1) / ry)
        var delta = angle((x1 - cx1) / rx, (y1 - cy1) / ry, (-x1 - cx1) / rx, (-y1 - cy1) / ry)
        if !sweep && delta > 0 { delta -= 2 * .pi }
        if sweep && delta < 0 { delta += 2 * .pi }
        let segments = max(1, Int(ceil(abs(delta) / (.pi / 2))))
        let step = delta / CGFloat(segments)
        let k = 4 / 3 * tan(step / 4)
        func point(_ t: CGFloat) -> CGPoint {
            let x = rx * cos(t), y = ry * sin(t)
            return CGPoint(x: cx + cosPhi * x - sinPhi * y, y: cy + sinPhi * x + cosPhi * y)
        }
        func derivative(_ t: CGFloat) -> CGPoint {
            let x = -rx * sin(t), y = ry * cos(t)
            return CGPoint(x: cosPhi * x - sinPhi * y, y: sinPhi * x + cosPhi * y)
        }
        var t = theta1
        for index in 0..<segments {
            let t2 = t + step
            let a = point(t), b = index == segments - 1 ? p1 : point(t2)
            let da = derivative(t), db = derivative(t2)
            path.addCurve(
                to: b, control1: CGPoint(x: a.x + k * da.x, y: a.y + k * da.y),
                control2: CGPoint(x: b.x - k * db.x, y: b.y - k * db.y))
            t = t2
        }
    }

    private struct Scanner {
        let bytes: [UInt8]
        var index = 0

        init(_ bytes: [UInt8]) { self.bytes = bytes }

        static func isCommand(_ byte: UInt8) -> Bool {
            switch byte {
            case 77, 109, 76, 108, 72, 104, 86, 118, 81, 113, 67, 99, 65, 97, 90, 122: return true
            default: return false
            }
        }

        func peek() -> UInt8? { index < bytes.count ? bytes[index] : nil }

        mutating func skipSeparators() {
            while index < bytes.count, bytes[index] == 32 || bytes[index] == 44 || bytes[index] == 10 || bytes[index] == 9 {
                index += 1
            }
        }

        mutating func flag() -> Bool? {
            skipSeparators()
            guard let byte = peek(), byte == 48 || byte == 49 else { return nil }
            index += 1
            return byte == 49
        }

        mutating func number() -> CGFloat? {
            skipSeparators()
            let begin = index
            if index < bytes.count, bytes[index] == 45 || bytes[index] == 43 { index += 1 }
            var seenDot = false
            var seenDigit = false
            while index < bytes.count {
                let byte = bytes[index]
                if byte >= 48 && byte <= 57 {
                    seenDigit = true
                    index += 1
                } else if byte == 46 && !seenDot {
                    seenDot = true
                    index += 1
                } else if (byte == 101 || byte == 69) && seenDigit {
                    index += 1
                    if index < bytes.count, bytes[index] == 45 || bytes[index] == 43 { index += 1 }
                } else {
                    break
                }
            }
            guard seenDigit, let text = String(bytes: bytes[begin..<index], encoding: .ascii), let value = Double(text)
            else { return nil }
            return CGFloat(value)
        }
    }
}

// MARK: 자주 쓰는 모양

extension Path {
    /// 시안의 `<rect rx>`. 둥근 정도는 가로·세로 절반을 넘지 않는다(SVG와 같게).
    static func runwayRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, r: CGFloat = 0) -> Path {
        let width = max(0, w), height = max(0, h)
        let radius = min(r, width / 2, height / 2)
        let rect = CGRect(x: x, y: y, width: width, height: height)
        if radius <= 0 { return Path(rect) }
        return Path(roundedRect: rect, cornerSize: CGSize(width: radius, height: radius), style: .circular)
    }

    /// 시안의 `<circle>`.
    static func runwayCircle(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
    }

    /// 시안의 `<ellipse>`.
    static func runwayEllipse(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: cx - rx, y: cy - ry, width: 2 * rx, height: 2 * ry))
    }

    /// 두 점을 잇는 선.
    static func runwayLine(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: x1, y: y1))
        path.addLine(to: CGPoint(x: x2, y: y2))
        return path
    }
}
