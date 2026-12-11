// 활주로 그림의 진입점. 시안(runway-mock.html)과 같은 그림을 장면 값만 읽어 그린다.
// 먼저 그릴 것 목록을 만들고(경로 만들기, `drawList`), 그 목록을 `Canvas`에 옮긴다.
// 칸 바탕과 위쪽 `TODAY` 글자는 화면이 맡는다(`background(night:)`가 시안의 바탕색).
import SwiftUI

/// 활주로 장면을 SwiftUI `Canvas`에 그린다.
enum RunwayPainter {
    /// 장면 전체를 그린다. `night`이면 저녁(다크 모드: 전조등·창 불빛), 아니면 낮.
    /// 좌표는 시안의 점 단위(높이 128)이고, 칸 높이가 다르면 같은 비율로 키우거나 줄인다.
    static func draw(scene: RunwayScene, in context: inout GraphicsContext, size: CGSize, night: Bool) {
        let ops = drawList(scene: scene, night: night)
        let k = size.height > 0 ? size.height / RunwayMetrics.height : 1
        if abs(k - 1) > 0.0001 { context.scaleBy(x: k, y: k) }
        RunwayOpRenderer.render(ops, in: &context)
    }

    /// 그릴 것 목록(경로 만들기). 화면 없이 돌 수 있다.
    static func drawList(scene: RunwayScene, night: Bool, parts: RunwayDrawParts = .all) -> [RunwayOp] {
        var recorder = RunwayRecorder()
        RunwaySceneArt.record(scene, night: night, parts: parts, into: &recorder)
        return recorder.ops
    }

    /// 목록을 그대로 그린다(시험·비교 그림용).
    static func render(_ ops: [RunwayOp], in context: inout GraphicsContext) {
        RunwayOpRenderer.render(ops, in: &context)
    }

    /// 시안의 칸 바탕색(저녁 #101B2B, 낮 #EEF2F7).
    static func background(night: Bool) -> Color {
        RunwayColor(night ? 0x101B2B : 0xEEF2F7).color
    }
}
