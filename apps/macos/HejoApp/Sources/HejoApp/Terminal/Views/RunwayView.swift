// 아래 활주로 칸: 활주로 장면(탑승·정비·일의 단계·이륙)과 왼쪽 위 `TODAY` 이륙 수.
import SwiftUI

/// 아래 활주로. 장면은 모델이 들고 있는 `RunwayStage`를 시계로 돌려 그리고, `TODAY`는 오늘 이륙 수다.
struct RunwayView: View {
    let model: TerminalModel
    @Environment(\.palette) private var palette

    /// 접근성 이름.
    static func accessibilityLabel(todayCount: Int) -> String { "활주로. 오늘 이륙 \(todayCount)" }

    var body: some View {
        GeometryReader { proxy in
            let layout = RunwayLayout(width: proxy.size.width)
            ZStack(alignment: .topLeading) {
                RunwaySceneView(stage: model.runway)
                today(layout)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .roomBox(radius: 14)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Self.accessibilityLabel(todayCount: model.takeoff.todayCount))
    }

    private func today(_ layout: RunwayLayout) -> some View {
        let scale = layout.scale
        return HStack(spacing: 8 * scale) {
            Text("TODAY").font(.mono(10 * scale, .medium)).tracking(1.2 * scale).foregroundStyle(palette.dim)
            FlapTiles(
                cells: Array(String(format: "%02d", model.takeoff.todayCount)), ink: TerminalPalette.boardAmber,
                size: CGSize(width: 12 * scale, height: 20 * scale), fontSize: 11 * scale)
        }
        .padding(.leading, layout.todayOrigin.x).padding(.top, layout.todayOrigin.y)
    }
}
