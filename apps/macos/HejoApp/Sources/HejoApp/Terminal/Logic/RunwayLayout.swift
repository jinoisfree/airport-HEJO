// 활주로 칸의 화면 쪽 자리(순수 계산). 장면 안의 자리(기체·계단·버스·화성 등)는 장면 계산(`RunwayEngine`)이 정하고,
// 여기서는 칸 높이, `TODAY` 줄의 자리·배율, 무빙워크 끝의 가로 자리만 계산한다.
import CoreGraphics

struct RunwayLayout: Equatable {
    /// 활주로 상자 높이(고정, 장면 기준 높이와 같다).
    static let height: CGFloat = RunwayMetrics.height
    /// 기준 너비: 기본 창의 활주로 너비(= GATES·무빙워크·가운데).
    static var baseWidth: CGFloat {
        TerminalColumnLayout.Columns(
            chat: TerminalColumnLayout.defaultChatWidth,
            center: TerminalColumnLayout.referenceWindowWidth - TerminalColumnLayout.fixedWidth - TerminalColumnLayout.defaultChatWidth
        ).runway
    }
    static let minimumScale: CGFloat = 0.75
    static let maximumScale: CGFloat = 1.25

    /// 무빙워크가 끝나는 자리의 가로 위치(활주로 칸 왼쪽에서): GATES + 간격 + 무빙워크 폭의 절반.
    /// 활주로 칸은 GATES 왼쪽 끝에서 시작하므로 칸 너비와 무관하다(기준 216 + 8 + 14 = 238).
    static var walkEndX: CGFloat {
        TerminalColumnLayout.gatesWidth + TerminalColumnLayout.columnGap + TerminalColumnLayout.movingWalkWidth / 2
    }

    /// 이 활주로의 실제 너비.
    let width: CGFloat

    /// 너비 ÷ 기준 너비(자르지 않은 값).
    var ratio: CGFloat { width / Self.baseWidth }
    /// `TODAY` 글자 배율: `ratio`를 0.75–1.25로 자른다.
    var scale: CGFloat { min(Self.maximumScale, max(Self.minimumScale, ratio)) }

    var bounds: CGRect { CGRect(x: 0, y: 0, width: width, height: Self.height) }

    /// 왼쪽 위 `TODAY` 줄의 시작.
    var todayOrigin: CGPoint { CGPoint(x: 16, y: 14) }
}
