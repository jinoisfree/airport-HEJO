import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 호출에서 확인한 창 그림의 픽셀 좌표. 프로세스와 창 번호를 함께 확인한다.
struct Target: Decodable {
    let pid: pid_t
    let window_id: CGWindowID
    let width, height: Int
    let x, y: Double
    let from_x, from_y: Double?
}

/// CG 창 목록 순서는 앞에서 뒤로, 창과 표시 장치 모두 왼쪽 위 기준 포인트다.
struct Window: Equatable {
    let pid: pid_t
    let id: CGWindowID
    let frame: CGRect
    let layer: Int
}

/// 심한 순서로 둔다. 확인하지 못한 것은 비밀 입력과 다르게 알린다.
enum Exposure: Int, Comparable {
    case clear, unknown, sensitive

    static func < (left: Self, right: Self) -> Bool { left.rawValue < right.rawValue }

    /// true는 비밀 입력, false는 아님, null은 확인하지 못함.
    var json: Any {
        if self == .unknown { return NSNull() }
        return self == .sensitive
    }
}

struct Screen: Equatable {
    let display: CGDirectDisplayID
    let frame: CGRect
    let focus: pid_t
    let windows: [Window]
    var exposure = Exposure.clear

    var pixels: (width: Int, height: Int) {
        let scale = min(1, 960 / max(frame.width, frame.height))
        return (Int((frame.width * scale).rounded()), Int((frame.height * scale).rounded()))
    }

    func pointer(for target: Target) -> [String: Double]? {
        guard target.pid > 0, target.window_id > 0, target.width > 0, target.height > 0,
              let index = windows.firstIndex(where: { $0.id == target.window_id }),
              windows[index].pid == target.pid, windows[index].layer == 0 else { return nil }
        let rect = windows[index].frame
        let width = Double(target.width), height = Double(target.height)
        // 창 비율과 그림 비율의 차이는 픽셀 반올림 범위에서만 허용한다.
        guard !rect.isEmpty, frame.contains(rect),
              abs(rect.width * height - rect.height * width) <= (rect.width + rect.height) / 2,
              !windows[..<index].contains(where: { !$0.frame.intersection(rect).isEmpty }) else { return nil }
        func normalized(_ x: Double, _ y: Double) -> (Double, Double)? {
            guard (0..<width).contains(x), (0..<height).contains(y) else { return nil }
            return ((rect.minX - frame.minX + x / width * rect.width) / frame.width,
                    (rect.minY - frame.minY + y / height * rect.height) / frame.height)
        }
        guard let (x, y) = normalized(target.x, target.y) else { return nil }
        var result = ["x": x, "y": y]
        if target.from_x != nil || target.from_y != nil {
            guard let startX = target.from_x, let startY = target.from_y,
                  let (fromX, fromY) = normalized(startX, startY) else { return nil }
            result["from_x"] = fromX
            result["from_y"] = fromY
        }
        return result
    }
}

private func nonBlack(_ image: CGImage) -> Bool {
    // 시스템이 검게 돌려준 한 장과 실제 검은 바탕은 구분할 수 없다.
    guard let sample = CGContext(data: nil, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 64,
                                 space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
          let bytes = sample.data else { return false }
    sample.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 36))
    return UnsafeRawBufferPointer(start: bytes, count: 64 * 36).contains { $0 > 2 }
}

private func jpeg(_ image: CGImage) -> String? {
    guard nonBlack(image),
          let bytes = CFDataCreateMutable(nil, 0),
          let writer = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.62] as CFDictionary)
    guard CGImageDestinationFinalize(writer), CFDataGetLength(bytes) <= 384 * 1024 else { return nil }
    return (bytes as Data).base64EncodedString()
}

private func blocked(_ exposure: Exposure) -> Data? {
    let output: [String: Any] = ["frame": NSNull(), "pointer": NSNull(),
                                 "sensitive": max(exposure, .unknown).json, "blocked": true]
    return try? JSONSerialization.data(withJSONObject: output, options: .sortedKeys)
}

@MainActor
func preview(
    request: Data, inspect: @MainActor () -> Screen?, capture: @MainActor (Screen) async throws -> CGImage
) async -> Data? {
    guard request.count <= 1024,
          let object = try? JSONSerialization.jsonObject(with: request) as? [String: Any] else { return nil }
    if object.count == 1, let probe = object["probe"] as? NSNumber,
       CFGetTypeID(probe) == CFBooleanGetTypeID(), probe.boolValue {
        return try? JSONSerialization.data(withJSONObject: ["sensitive": (inspect()?.exposure ?? .unknown).json])
    }
    let target: Target?
    if object.isEmpty {
        target = nil
    } else {
        let fields: Set<String> = ["pid", "window_id", "width", "height", "x", "y"]
        let keys = Set(object.keys)
        guard keys == fields || keys == fields.union(["from_x", "from_y"]),
              let parsed = try? JSONDecoder().decode(Target.self, from: request),
              (parsed.from_x != nil) == keys.contains("from_x"),
              (parsed.from_y != nil) == keys.contains("from_y") else { return nil }
        target = parsed
    }
    guard let before = inspect() else { return blocked(.unknown) }
    guard let image = try? await capture(before),
          image.width == before.pixels.width, image.height == before.pixels.height,
          let frame = jpeg(image), let after = inspect() else { return blocked(before.exposure) }
    let exposure = max(before.exposure, after.exposure)
    guard before.display == after.display, before.frame == after.frame else { return blocked(exposure) }
    // 잠금·보호 입력은 본인만 볼 수 있다. 전환 도중에는 위치도 추정하지 않는다.
    let pointer = before == after ? target.flatMap(before.pointer) : nil
    let output: [String: Any] = [
        "frame": frame, "pointer": pointer as Any? ?? NSNull(),
        "sensitive": exposure.json, "blocked": false,
    ]
    return try? JSONSerialization.data(withJSONObject: output, options: .withoutEscapingSlashes)
}
