// HEJO v1 10단계 추가 3(갈래 D). 활주로 요소의 자리를 활주로의 실제 너비로 계산한다(순수 함수).
// 기준 너비 = 기본 창(1280)·기본 채팅(448)의 활주로 너비. 길이·간격은 너비에 비례하고, 비행기·글자는 배율(0.75–1.25)로 키운다.
import CoreGraphics

struct RunwayLayout: Equatable {
    /// 활주로 상자 높이(고정).
    static let height: CGFloat = 128
    /// 기준 너비: 기본 창의 활주로 너비(= GATES·무빙워크·가운데).
    static var baseWidth: CGFloat {
        TerminalColumnLayout.Columns(
            chat: TerminalColumnLayout.defaultChatWidth,
            center: TerminalColumnLayout.referenceWindowWidth - TerminalColumnLayout.fixedWidth - TerminalColumnLayout.defaultChatWidth
        ).runway
    }
    static let minimumScale: CGFloat = 0.75
    static let maximumScale: CGFloat = 1.25

    /// 이 활주로의 실제 너비.
    let width: CGFloat

    /// 너비 ÷ 기준 너비(자르지 않은 값). 길이·간격에 쓴다.
    var ratio: CGFloat { width / Self.baseWidth }
    /// 비행기·글자 배율: `ratio`를 0.75–1.25로 자른다.
    var scale: CGFloat { min(Self.maximumScale, max(Self.minimumScale, ratio)) }

    var bounds: CGRect { CGRect(x: 0, y: 0, width: width, height: Self.height) }

    /// 왼쪽 위 `TODAY` 줄의 시작.
    var todayOrigin: CGPoint { CGPoint(x: 16, y: 14) }

    /// 유도로 선(왼쪽 끝 120, 길이 360을 기준 너비 비율로).
    var taxiway: CGRect { CGRect(x: 120 * ratio, y: 38, width: 360 * ratio, height: 2) }

    /// 대기 비행기 둘(그림+편명)의 틀. 아래쪽이 유도로 선에 닿는다.
    var holdingPlanes: [CGRect] {
        let planeWidth = (66 + 8 + 48) * scale
        let planeHeight = 21 * scale
        return [150, 350].map { CGRect(x: $0 * ratio, y: 39 - planeHeight, width: planeWidth, height: planeHeight) }
    }

    /// 유도로 끝 세로 점선 표시.
    var marker: CGRect { CGRect(x: 330 * ratio, y: 26, width: 3, height: 24) }

    /// 활주로 바닥(왼쪽 16, 위 86, 높이 30).
    var strip: CGRect { CGRect(x: 16, y: 86, width: max(0, width - 32), height: 30) }

    /// 중앙선(활주로 바닥 안 y 15, 44부터 오른쪽 끝 76 앞까지).
    var centerline: ClosedRange<CGFloat> { 44...max(44, width - 76) }

    /// `09`·`27` 번호 자리(회전하기 전 틀).
    var leftNumber: CGRect { CGRect(x: 16 + 12, y: 86 + 6, width: 14, height: 16) }
    var rightNumber: CGRect { CGRect(x: 16 + width - 32 - 30, y: 86 + 6, width: 14, height: 16) }

    /// 눈금(가장자리 등) 칸 수: 양쪽 끝 24를 비우고 24pt 안팎 간격으로 채운다. 너비가 늘면 늘고 준다.
    var lightCount: Int { max(2, Int(((width - 51) / 24).rounded(.down)) + 1) }

    /// 눈금 x 좌표(처음 24, 마지막 `width - 27`, 사이는 고르게).
    var lightXs: [CGFloat] {
        let count = lightCount
        let span = max(0, width - 51)
        return (0..<count).map { 24 + span * CGFloat($0) / CGFloat(count - 1) }
    }
    /// 눈금 줄 둘의 y(활주로 바닥 위·아래).
    static let lightRows: [CGFloat] = [86 - 5, 86 + 33]

    /// 이륙 비행기가 처음 놓이는 틀(150×48을 배율만큼 키우고 지면에 닿는 점 y를 고정한다).
    var takeoffStart: CGRect {
        let height = 48 * scale
        // 기준 틀(150×48, y 58)의 지면 점(위에서 78%)을 그대로 두고 키운다.
        return CGRect(x: 12, y: 58 + 0.78 * 48 * (1 - scale), width: 150 * scale, height: height)
    }
    /// 이륙이 끝까지 달리는 거리: 비행기 오른쪽 끝이 활주로 오른쪽 끝에 닿을 때까지.
    var takeoffDistance: CGFloat { max(0, width - takeoffStart.maxX) }
    /// 이륙을 다 달린 뒤의 비행기 틀(들어 올려지기 전, 가로만).
    var takeoffEnd: CGRect { takeoffStart.offsetBy(dx: takeoffDistance, dy: 0) }
}
