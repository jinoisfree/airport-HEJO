import Foundation
import Observation

/// 일반 채팅의 "개발실에 맡기기"가 개발실로 넘기는 초안 한 건(아이디어 10, 사용자 결정 U12).
/// 다른 직원에게 도구를 주지 않는다. 사용자가 누른 직원 글을 인용해 개발실 새 작업의 첫 요청 초안으로만 쓴다.
@MainActor @Observable
final class StudioDevRoomInbox {
    struct Draft: Equatable {
        let dbEpoch: String
        let text: String
    }

    /// 아직 개발실이 가져가지 않은 초안.
    private(set) var draft: Draft?

    /// 직원 글을 인용한 초안을 둔다. 같은 초안이 이미 있으면 바꾸지 않는다.
    func put(quote: String, from name: String, dbEpoch: String) {
        let body = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        let quoted = body.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n")
        let text = "\(name)의 대화에서 나온 요청이에요. 필요한 도구나 스킬을 만들어 주세요.\n\n" + String(quoted.prefix(8000))
        draft = Draft(dbEpoch: dbEpoch, text: text)
    }

    func clear() { draft = nil }
}
