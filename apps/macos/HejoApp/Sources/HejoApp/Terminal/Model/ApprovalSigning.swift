import Foundation
import HejoCore

/// 안내 글에서 서명할 대상을 적은 두 줄(계약 6절 **말로 한 푸시**의 보여 주기). 화면에 그려진 글자를 승인 기록의 원문과 견준다.
/// 기록의 값은 서식으로 풀지 않는다. 풀면 화면에서 사라진 글자가 양쪽에서 함께 사라져 다른 이름이 같아 보인다.
struct PushNoticeTarget: Equatable {
    private static let commitLabel = "커밋: ", branchLabel = "대상 브랜치: "
    private let commit, branch: String

    /// 이 승인의 안내 글에서 화면에 보여야 하는 글자.
    init(of approval: StudioApproval) {
        commit = Self.commitLabel + approval.commit.prefix(7)
        branch = Self.branchLabel + approval.branch
    }

    /// 함께 보인 줄들에 그려진 글자. 두 줄이 하나씩이 아니거나 아직 덜 나타났으면 대상을 알 수 없다.
    init?(_ lines: Set<MarkdownListItem>) {
        let commits = lines.filter { Self.starts($0, with: Self.commitLabel) }
        let branches = lines.filter { Self.starts($0, with: Self.branchLabel) }
        guard commits.count == 1, branches.count == 1, let commit = commits.first?.content, let branch = branches.first?.content,
              (commit + branch).allSatisfy({ $0.alpha >= 1 }) else { return nil }
        self.commit = commit.map(\.drawn).joined()
        self.branch = branch.map(\.drawn).joined()
    }

    static func isLine(_ item: MarkdownListItem) -> Bool { starts(item, with: commitLabel) || starts(item, with: branchLabel) }

    /// 안쪽 목록은 개발의 보고에서 온 글이라 세지 않는다.
    private static func starts(_ item: MarkdownListItem, with label: String) -> Bool {
        item.depth == 0 && item.marker == .bullet && item.content.first?.text.hasPrefix(label) == true
    }
}

/// 헤드에게 말로 지시한 푸시의 자동 서명(계약 6절 **말로 한 푸시**).
/// 이 맥의 입력칸에서 보낸 글과 그때까지 커밋과 대상 브랜치가 화면에 보인 승인 기록을 **메모리에만** 두고, 서버가 그 글로 서명을 부탁하면
/// 한 번 서명해 보낸다.
@MainActor
final class ApprovalSigning {
    private struct SentText {
        let clientID: String
        /// 보낼 때까지 커밋과 대상 브랜치가 보인 승인 기록의 사본. 서버가 다시 보낸 기록은 보지 않고 이것에만 서명한다.
        let offers: [StudioApproval]
        /// 서버가 붙인 글 id. 서버가 받은 것을 알기 전에는 nil이다.
        var messageID: String?
        /// 서명하지 않은 까닭을 이미 알렸다.
        var isTold = false
    }

    static let limit = 50
    static let unseenText = "푸시 안내의 커밋과 대상 브랜치가 이 Mac 화면에 보이기 전에 보낸 글이라 푸시를 승인하지 않았어요. 안내를 확인하고 다시 말해 주세요."
    /// 이 맥이 보낸 글인데 그 승인의 커밋과 대상 브랜치가 보인 적이 없어 서명하지 않았다. 글마다 한 번만 부른다.
    var onUnseen: @MainActor () -> Void = {}
    private let signer: StudioConsentSigner
    private var texts: [SentText] = []
    /// 이 연결에서 화면에 보인 대상. 키는 그것을 적은 글의 id다.
    private var seen: [String: PushNoticeTarget] = [:]
    private var signing: [String: Task<Void, Never>] = [:]

    init(signer: StudioConsentSigner) { self.signer = signer }

    /// 끝난 직원 글에서 커밋과 대상 브랜치를 적은 두 줄이 이 맥의 화면에 함께 온전히 보였다.
    func displayed(messageID: String, target: PushNoticeTarget) { seen[messageID] = target }

    /// 입력칸에서 글을 보낸다. `notices`는 승인 번호마다 그것을 보여 준 글의 id다. 주제에 실렸어도 그 글에서 그 승인의 커밋과 대상 브랜치가
    /// 보인 적이 없으면 두지 않는다. 같은 글을 다시 보내면 처음 보낼 때의 사본을 지킨다. 서버는 처음 것을 이미 저장했을 수 있다.
    func sending(clientID: String, offers: [StudioApproval], notices: [String: String]) {
        guard !texts.contains(where: { $0.clientID == clientID }) else { return }
        let shown = offers.filter { offer in
            guard let notice = notices[offer.approvalID] else { return false }
            return seen[notice] == PushNoticeTarget(of: offer)
        }
        texts.append(SentText(clientID: clientID, offers: shown))
        if texts.count > Self.limit { texts.removeFirst() }
    }

    /// 보낸 글을 서버가 받았다(응답이나 자기 글의 이벤트로 안다).
    func accepted(clientID: String, messageID: String) {
        guard let index = texts.firstIndex(where: { $0.clientID == clientID }) else { return }
        texts[index].messageID = messageID
    }

    /// 서명 요청을 받는다. 이 맥이 보낸 글이 아니면 아무것도 하지 않고, 보낼 때까지 대상이 보이지 않은 승인이면 알리기만 하고 nil을 돌려준다.
    /// 글 하나로는 한 번만 서명한다. 실제 결과와 거절된 까닭은 대화의 안내 글로 온다.
    @discardableResult
    func handle(_ request: StudioSignRequest?, server: PluginClient?) -> Task<Void, Never>? {
        guard let request, let server, let index = texts.firstIndex(where: { $0.messageID == request.messageID }) else { return nil }
        guard let approval = texts[index].offers.first(where: { $0.approvalID == request.approvalID }) else {
            if !texts[index].isTold {
                texts[index].isTold = true
                onUnseen()
            }
            return nil
        }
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
        seen.removeAll()
        for task in signing.values { task.cancel() }
        signing.removeAll()
    }
}
