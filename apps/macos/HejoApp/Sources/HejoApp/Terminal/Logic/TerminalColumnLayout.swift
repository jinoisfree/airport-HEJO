// HEJO v1 10단계 추가 3(갈래 D). 터미널 화면의 가로 분배: 왼쪽 GATES·무빙워크 | 가운데 | 연결선(손잡이) | 채팅.
// 순수 계산이라 뷰·창 없이 시험한다. 창 크기가 바뀌면 채팅 너비는 유지하고 가운데가 늘고 준다.
// 가운데가 최소에 닿으면 채팅이 최소(448)까지 준다. 채팅 너비 선호값은 UserDefaults에 저장한다.
import CoreGraphics
import Foundation

enum TerminalColumnLayout {
    // MARK: 고정 칸(시안 v23)

    /// 탐색 레일의 버튼과 양쪽 여백, 다음 열까지의 간격.
    static let railButtonSize: CGFloat = 36
    static let railPadding: CGFloat = 10
    static let railGap: CGFloat = 8
    static let leftInset: CGFloat = railButtonSize + 2 * railPadding + railGap
    static let gatesWidth: CGFloat = 216
    /// GATES·무빙워크·가운데 사이 간격(둘).
    static let columnGap: CGFloat = 8
    static let movingWalkWidth: CGFloat = 28
    /// 가운데 열과 채팅 사이 연결선 자리(= 손잡이 너비).
    static let connectorWidth: CGFloat = 32
    /// 화면 오른쪽 여백.
    static let rightInset: CGFloat = 24

    /// 가운데 영역 왼쪽의 너비 합: 탐색 레일과 간격 + GATES + 간격 + 무빙워크 + 간격.
    static var leftOfCenter: CGFloat { leftInset + gatesWidth + columnGap + movingWalkWidth + columnGap }
    /// 가운데·채팅을 뺀 고정 너비 합: `leftOfCenter` + 연결선 + 오른쪽 여백.
    static var fixedWidth: CGFloat { leftOfCenter + connectorWidth + rightInset }

    // MARK: 가변 칸

    /// 채팅 최소 너비(지금 값). 기본 너비이기도 하다.
    static let chatMinimum: CGFloat = 448
    static let defaultChatWidth: CGFloat = chatMinimum

    /// 가운데 영역(카드)의 최소 너비 = 내용이 깨지지 않는 너비. 출발 안내판 열·머리 줄·직원 줄·'＋ 새 주제' 버튼이 잘리거나
    /// 겹치거나 줄바꿈으로 무너지지 않는 가장 작은 값을 ViewProbe로 재어 정했다(`CenterMinimumWidthTests`가 다시 재어 확인한다).
    static let centerMinimum: CGFloat = CenterMetrics.minimumWidth

    /// 처음 열 때 창 너비(`TerminalWindowController.preferredSize`와 같은 값). 이 창의 가운데·활주로 너비가 활주로의 기준 너비다.
    static let referenceWindowWidth: CGFloat = 1280

    /// 손잡이 증가·감소(접근성·키보드) 한 번의 변화량.
    static let adjustStep: CGFloat = 24

    /// 창 최소 너비(= 창 내용 최소 너비).
    static var minimumWindowWidth: CGFloat { fixedWidth + centerMinimum + chatMinimum }

    // MARK: 분배

    struct Columns: Equatable {
        /// 채팅 카드 너비.
        var chat: CGFloat
        /// 가운데 영역(카드) 너비.
        var center: CGFloat
        /// 아래 활주로 너비(GATES·무빙워크·가운데를 가로지른다).
        var runway: CGFloat { TerminalColumnLayout.gatesWidth + TerminalColumnLayout.columnGap * 2 + TerminalColumnLayout.movingWalkWidth + center }
    }

    /// 이 창 너비에서 채팅이 가질 수 있는 가장 큰 너비(가운데가 최소가 될 때까지). 창이 최소보다 좁아도 채팅 최소 밑으로 가지 않는다.
    static func maximumChat(windowWidth: CGFloat) -> CGFloat {
        max(chatMinimum, windowWidth - fixedWidth - centerMinimum)
    }

    /// 채팅 너비를 `448…최대`로 자른다.
    static func clampChat(_ width: CGFloat, windowWidth: CGFloat) -> CGFloat {
        min(max(width, chatMinimum), maximumChat(windowWidth: windowWidth))
    }

    /// 창 너비와 채팅 너비 선호값(`nil` = 기본)으로 나눈 두 열. 선호값은 그대로 두고 이 창에서 낼 수 있는 값으로만 자른다
    /// (창을 다시 넓히면 선호값이 돌아온다).
    static func columns(windowWidth: CGFloat, chatPreference: CGFloat?) -> Columns {
        let chat = clampChat(chatPreference ?? defaultChatWidth, windowWidth: windowWidth)
        return Columns(chat: chat, center: max(centerMinimum, windowWidth - fixedWidth - chat))
    }

    /// 끌기: 손잡이를 오른쪽으로 `translation`만큼 끌면 채팅은 그만큼 줄고 가운데가 는다(맞바뀜).
    static func dragged(startChat: CGFloat, translation: CGFloat, windowWidth: CGFloat) -> CGFloat {
        clampChat(startChat - translation, windowWidth: windowWidth)
    }

    /// 증가·감소(접근성): `steps`가 +1이면 채팅이 `adjustStep`만큼 는다.
    static func nudged(chat: CGFloat, steps: Int, windowWidth: CGFloat) -> CGFloat {
        clampChat(chat + CGFloat(steps) * adjustStep, windowWidth: windowWidth)
    }
}

/// 채팅 너비 선호값 저장(UserDefaults). 기본값이면 지워서 다음에도 기본을 따른다. 인증 정보는 두지 않는다.
struct TerminalLayoutPreferences: @unchecked Sendable {
    static let chatWidthKey = "hejo.terminal.chatWidth"
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// 저장된 채팅 너비(없거나 쓸 수 없는 값이면 `nil`).
    var chatWidth: CGFloat? {
        get {
            guard let value = defaults.object(forKey: Self.chatWidthKey) as? Double, value.isFinite, value >= TerminalColumnLayout.chatMinimum else { return nil }
            return CGFloat(value)
        }
        nonmutating set {
            if let newValue { defaults.set(Double(newValue), forKey: Self.chatWidthKey) } else { defaults.removeObject(forKey: Self.chatWidthKey) }
        }
    }
}
