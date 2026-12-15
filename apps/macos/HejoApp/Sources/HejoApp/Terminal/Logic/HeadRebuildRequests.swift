// 헤드 기억 다시 만들기의 `request_id`(계약 6절 **헤드 기억**, `POST /head/memory/rebuild`). 작업 head-control-room.
// 같은 `request_id`·같은 본문은 서버가 같은 작업을 다시 돌려준다. 그래서 결과를 모르는 실패(연결 끊김·서버 오류) 뒤
// 같은 범위로 다시 누르면 같은 번호를 다시 보내 작업이 두 번 생기지 않게 한다. 서버가 분명히 답했으면(성공·거절) 번호를 버린다.
import Foundation
import HejoCore

/// 범위별로 아직 결과를 모르는 다시 만들기 요청 번호를 든다(앱 메모리만).
struct HeadRebuildRequests {
    private var pending: [String: String] = [:]

    /// 이 범위로 보낼 번호: 결과를 모르는 지난 요청이 있으면 그 번호, 없으면 `make()`로 새로 만든다.
    mutating func requestID(for scope: HeadRebuildScope, make: () -> String) -> String {
        let key = Self.key(scope)
        if let kept = pending[key] { return kept }
        let fresh = make()
        pending[key] = fresh
        return fresh
    }

    /// 요청이 끝났다. 결과를 알면(성공이든 서버의 분명한 거절이든) 번호를 버리고, 모르면 다음 누름을 위해 남긴다.
    mutating func finish(_ scope: HeadRebuildScope, outcomeKnown: Bool) {
        if outcomeKnown { pending[Self.key(scope)] = nil }
    }

    /// 실패가 '서버가 요청을 받아 처리했는지 모름'인가: 연결 실패·취소·전송 오류·서버 쪽 오류(5xx 계열).
    static func outcomeUnknown(_ error: Error) -> Bool {
        guard let error = error as? HejoError else { return true }
        switch error {
        case .connectionFailed, .hermesUnavailable, .hermesError, .databaseUnavailable, .internalError: return true
        case .http(let status, _): return status >= 500
        default: return false
        }
    }

    /// 설정 화면 오류(`SettingsAPIError`): 서버의 분명한 답(충돌·없음·값 오류·확인 필요)이 아니면 결과를 모른다.
    static func outcomeUnknown(_ error: SettingsAPIError) -> Bool {
        if case .failed = error { return true }
        return false
    }

    private static func key(_ scope: HeadRebuildScope) -> String {
        switch scope {
        case .all: "all"
        case .outdated: "outdated"
        case .topic(let id): "topic:" + id
        }
    }
}
