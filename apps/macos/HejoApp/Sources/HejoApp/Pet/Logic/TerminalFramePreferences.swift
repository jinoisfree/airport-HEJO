import Foundation

/// 한 모드의 위치와 크기를 단일 값으로 보관한다. 화면에 맞추는 보정은 창을 열 때만 한다.
struct TerminalFramePreferences {
    let frame: CGRect

    static func validSize(_ size: CGSize) -> Bool {
        let range: ClosedRange<CGFloat> = 200...16384
        return size.width.isFinite && size.height.isFinite && range.contains(size.width) && range.contains(size.height)
    }

    init?(frame: CGRect) {
        guard Self.validSize(frame.size), frame.origin.x.isFinite, frame.origin.y.isFinite,
              frame.maxX > frame.origin.x, frame.maxY > frame.origin.y else { return nil }
        self.frame = frame
    }

    init?(stored: Any?) {
        guard let values = stored as? [String: NSNumber], values.count == 4,
              values.values.allSatisfy({ CFGetTypeID($0) != CFBooleanGetTypeID() }),
              let x = values["x"], let y = values["y"],
              let width = values["width"], let height = values["height"] else { return nil }
        self.init(frame: CGRect(x: x.doubleValue, y: y.doubleValue, width: width.doubleValue, height: height.doubleValue))
    }

    var dictionary: [String: Double] {
        ["x": Double(frame.origin.x), "y": Double(frame.origin.y),
         "width": Double(frame.size.width), "height": Double(frame.size.height)]
    }
}
