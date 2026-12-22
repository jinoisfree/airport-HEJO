/// 설정 화면까지 내려온 ESC가 할 일. 포커스가 있는 입력칸·시트·팝오버가 먼저 받고, 아무도 처리하지 않은 ESC만 여기에 온다.
enum SettingsEscape: Equatable, Sendable {
    /// 설정은 관여하지 않는다. 화면을 막은 카드의 취소 같은 원래 동작으로 보낸다.
    case passOn
    /// 입력칸이 이미 처리했다. 설정을 그대로 둔다.
    case keep
    /// 설정 위에 뜬 것(시트·확인 창·팝오버·정리 시간 미리 보기)만 닫는다.
    case dismissPresented
    case clearSearch
    case closeSettings

    struct Context: Equatable, Sendable {
        /// 설정이 화면에 보인다.
        var visible = true
        /// 질문·확인 카드가 화면을 막고 있다.
        var blocked = false
        /// 입력칸이 이 ESC를 썼다(한글 조합 취소). 누르고 있어 반복된 ESC도 앞의 누름이 이미 처리한 것으로 본다.
        var inputHandled = false
        /// 설정 위에 뜬 것이 있다.
        var presented = false
        /// 설정 검색칸에 커서가 있다.
        var searching = false
        var query = ""
    }

    static func decide(_ context: Context) -> SettingsEscape {
        guard context.visible, !context.blocked else { return .passOn }
        if context.inputHandled { return .keep }
        if context.presented { return .dismissPresented }
        if context.searching, !context.query.isEmpty { return .clearSearch }
        return .closeSettings
    }
}
