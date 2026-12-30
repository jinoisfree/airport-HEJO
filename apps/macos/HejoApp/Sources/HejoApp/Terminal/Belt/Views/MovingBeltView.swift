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
    @Local private var progress = 0.0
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
        let target = zoomed
        let movingWidth = mode == .running && progress != (target ? 1 : 0)
        let colors = BeltPalette(ink: palette.ink, background: palette.background, isDark: colorScheme == .dark)
        GeometryReader { proxy in
            let size = proxy.size
            let next: (Date) -> BeltRuntime.Frame = { date in
                let key = runtime.key(at: date, projectID: projectID, tokens: tokens)
                return runtime.frame(at: date, key: key, columnWidth: size.width, height: size.height, zoomed: target, mode: mode)
            }
            // 폭·그림자·누름 영역이 변하는 확대 전환 동안만 배치를 갱신한다.
            TimelineView(.animation(paused: !movingWidth)) { _ in
                let frame = next(Date())
                surface(frame, height: size.height) {
                    if mode == .running && !movingWidth {
                        SceneCanvas { date, _ in Self.canvas(next(date), colors: colors) }
                    } else {
                        Self.canvas(frame, colors: colors)
                    }
                }
                .onChange(of: frame.zoom, initial: true) { _, zoom in progress = zoom }
            }
        }
        .padding(.top, Self.topInset)
        .accessibilityHidden(true)
        .onAppear { onScreen = true }
        .onDisappear { onScreen = false; zoomed = false }
        .onChange(of: model.selectedProjectID) { _, _ in zoomed = false }
    }

    private static func canvas(_ frame: BeltRuntime.Frame, colors: BeltPalette) -> Canvas<EmptyView> {
        Canvas { context, size in
            BeltPainter.draw(scene: frame.scene, in: &context, size: size, scale: frame.scale, palette: colors)
        }
    }

    private func surface(_ frame: BeltRuntime.Frame, height: CGFloat, @ViewBuilder people: () -> some View) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14)
        let fade = height * Self.fadeFraction
        return ZStack(alignment: .topLeading) {
            // 커지면 가운데 영역 위에 뜨므로 아래가 비치지 않게 바탕을 채운다.
            Rectangle().fill(palette.background.opacity(frame.zoom))
            Rectangle().fill(palette.ink.opacity(0.04))
            people()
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
