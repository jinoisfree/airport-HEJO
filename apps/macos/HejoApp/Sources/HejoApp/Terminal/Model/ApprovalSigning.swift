import Foundation
import HejoCore

/// 헤드에게 말로 지시한 푸시의 자동 서명(계약 6절 **말로 한 푸시**).
/// 이 맥의 입력칸에서 보낸 글과 그때 화면에 있던 승인 기록을 **메모리에만** 두고, 서버가 그 글로 서명을 부탁하면 한 번 서명해 보낸다.
@MainActor
final class ApprovalSigning {
    private struct SentText {
        let clientID: String
        /// 보낼 때 화면에 있던 승인 기록의 사본. 서버가 다시 보낸 기록은 보지 않고 이것에만 서명한다.
        let offers: [StudioApproval]
        /// 서버가 붙인 글 id. 서버가 받은 것을 알기 전에는 nil이다.
        var messageID: String?
    }

    static let limit = 50
    private let signer: StudioConsentSigner
    private var texts: [SentText] = []
    private var signing: [String: Task<Void, Never>] = [:]

    init(signer: StudioConsentSigner) { self.signer = signer }

    /// 입력칸에서 글을 보낸다. 같은 글을 다시 보내면 처음 보낼 때의 사본을 지킨다. 서버는 처음 것을 이미 저장했을 수 있다.
    func sending(clientID: String, offers: [StudioApproval]) {
        guard !texts.contains(where: { $0.clientID == clientID }) else { return }
        texts.append(SentText(clientID: clientID, offers: offers))
        if texts.count > Self.limit { texts.removeFirst() }
    }

    /// 보낸 글을 서버가 받았다(응답이나 자기 글의 이벤트로 안다).
    func accepted(clientID: String, messageID: String) {
        guard let index = texts.firstIndex(where: { $0.clientID == clientID }) else { return }
        texts[index].messageID = messageID
    }

    /// 서명 요청을 받는다. 이 맥이 보낸 글이 아니거나 보낼 때 없던 승인이면 아무것도 하지 않고 nil을 돌려준다.
    /// 글 하나로는 한 번만 서명한다. 실제 결과와 거절된 까닭은 대화의 안내 글로 온다.
    @discardableResult
    func handle(_ request: StudioSignRequest?, server: PluginClient?) -> Task<Void, Never>? {
        guard let request, let server,
              let index = texts.firstIndex(where: { $0.messageID == request.messageID }),
              let approval = texts[index].offers.first(where: { $0.approvalID == request.approvalID }) else { return nil }
        texts.remove(at: index)
        let client = ServerPushReviewClient(server: server, signer: signer), messageID = request.messageID
        let task = Task { [weak self] in
            _ = try? await client.approve(approval, messageID: messageID)
            self?.signing[messageID] = nil
        }
        signing[messageID] = task
        return task
    }

    /// 연결이 바뀌거나 로그아웃했다. 아직 보내지 않은 서명도 보내지 않는다.
    func reset() {
        texts.removeAll()
        for task in signing.values { task.cancel() }
        signing.removeAll()
    }
}
