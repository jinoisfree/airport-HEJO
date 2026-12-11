// 프로젝트 목록과 가운데 영역 사이의 무빙워크. 작은 사람들이 벨트를 타고 지나간다(계산: Belt/Logic, 그림: Belt/Draw).
// 누르면 같은 자리에서 2배로 커져 가운데 영역 위에 뜬다(다른 칸의 배치는 그대로). 다시 누르기·바깥 누르기·Esc로 돌아온다.
import SwiftUI

struct MovingBeltView: View {
    let model: TerminalModel
    /// 시험이 계산 진행을 볼 수 있게 밖에서 넣을 수 있다. 앱은 넣지 않는다.
    var runtime: BeltRuntime?

    @EffectiveReduceMotion private var reduceMotion
    @Environment(\.palette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @Local private var ownRuntime = BeltRuntime()
    @Local private var zoomed = false
    @Local private var windowVisible = false
    @Local private var onScreen = false

    /// 벨트 위쪽 여백(가운데 영역 머리와 줄을 맞춘다).
    static let topInset: CGFloat = 28
    /// 위·아래 끝이 바탕색으로 사라지는 길이(벨트 길이에 대한 비율, 시안과 같다).
    static let fadeFraction: CGFloat = 0.07

    private var mode: BeltRuntime.Mode {
        if reduceMotion { return .still }
        return windowVisible && onScreen ? .running : .paused
    }

    var body: some View {
        let runtime = runtime ?? ownRuntime
        let mode = mode
        let projectID = model.selectedProjectID
        let tokens = model.beltUsage.todayTokens
        GeometryReader { proxy in
            TimelineView(.animation(minimumInterval: nil, paused: mode != .running)) { timeline in
                let key = runtime.key(at: timeline.date, projectID: projectID, tokens: tokens)
                let frame = runtime.frame(
                    at: timeline.date, key: key, columnWidth: proxy.size.width, height: proxy.size.height, zoomed: zoomed, mode: mode)
                surface(frame, height: proxy.size.height)
            }
        }
        .padding(.top, Self.topInset)
        .accessibilityHidden(true)
        .onAppear { onScreen = true }
        .onDisappear { onScreen = false; zoomed = false }
        .onChange(of: model.selectedProjectID) { _, _ in zoomed = false }
    }

    private func surface(_ frame: BeltRuntime.Frame, height: CGFloat) -> some View {
        let beltPalette = BeltPalette(ink: palette.ink, background: palette.background, isDark: colorScheme == .dark)
        let shape = RoundedRectangle(cornerRadius: 14)
        let fade = height * Self.fadeFraction
        return ZStack(alignment: .topLeading) {
            // 커지면 가운데 영역 위에 뜨므로 아래가 비치지 않게 바탕을 채운다.
            Rectangle().fill(palette.background.opacity(frame.zoom))
            Rectangle().fill(palette.ink.opacity(0.04))
            Canvas { context, size in
                BeltPainter.draw(scene: frame.scene, in: &context, size: size, scale: frame.scale, palette: beltPalette)
            }
            LinearGradient(colors: [palette.background, palette.background.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: fade)
            LinearGradient(colors: [palette.background.opacity(0), palette.background], startPoint: .top, endPoint: .bottom)
                .frame(height: fade)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .frame(width: frame.width, height: height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(palette.line, lineWidth: 1.5))
        .shadow(color: .black.opacity(0.35 * frame.zoom), radius: 12 * frame.zoom, x: 0, y: 6 * frame.zoom)
        .overlay(
            BeltControl(
                zoomed: zoomed,
                runtime: runtime ?? ownRuntime,
                onPress: { zoomed.toggle() },
                onDismiss: { zoomed = false },
                onWindowState: { visible, shown in
                    windowVisible = visible
                    if !shown { zoomed = false }
                }))
    }
}
