import Foundation

/// DEPARTURES 선택 모드(C7)의 글자: 아래 막대와 일괄 처리 결과 안내.
enum TopicBulkText {
    static let startMenuTitle = "여러 개 선택…"
    static let archiveTitle = "보관"
    static let cancelTitle = "취소"
    static let moveTitle = "옮기기"
    static let pinTitle = "고정"
    static let unpinTitle = "고정 해제"
    static let deleteTitle = "삭제"
    static let deleteConfirmTitle = "주제 영구 삭제"
    /// 여러 주제를 한꺼번에 지우는 확인 글(선택 삭제·프로젝트 삭제) 끝에 붙인다.
    static let secretDeleteNote = "시크릿 대화는 Hermes 기록까지 지워요."

    static func deleteConfirmMessage(_ count: Int) -> String {
        "고른 주제 \(count)개와 그 대화·첨부를 완전히 지워요. 되돌릴 수 없어요. 나중에 다시 볼 수도 있다면 보관을 쓰세요. \(secretDeleteNote)"
    }

    static func count(_ checked: Int) -> String {
        checked == 0 ? "주제를 골라 주세요" : "\(checked)개 선택됨"
    }

    static func allTitle(allChecked: Bool) -> String {
        allChecked ? "선택 해제" : "전체 선택"
    }

    /// 일괄 처리 결과. 모두 됐으면 처리한 개수만, 아니면 남긴 까닭을 붙인다.
    static func result(verb: String, done: Int, busy: Int, failed: Int, failure: String?) -> String? {
        var parts: [String] = []
        if done > 0 { parts.append("\(done)개를 \(verb)했어요.") }
        if busy > 0 { parts.append("진행 중인 \(busy)개는 \(verb)하지 않고 남겼어요.") }
        if failed > 0 { parts.append("\(failed)개는 \(verb)하지 못했어요" + (failure.map { " · \($0)" } ?? ".")) }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}
