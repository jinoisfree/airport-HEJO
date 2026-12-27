import SwiftUI

/// 메뉴를 연 행의 동작을 확인 창 하나에 고정한다. 취소하거나 실행하면 다시 쓸 수 없다.
@MainActor
final class TopicDeleteConfirmation {
    let message: String
    private var action: (() -> Void)?

    init(_ target: TopicDeletionTarget, note: String? = nil) {
        let originals = target.secret
            ? "Hermes에 있는 대화 기록까지 지웁니다. Hermes가 꺼져 있으면 다시 연결될 때 지웁니다. AI 모델 회사에 남는 기록은 지울 수 없습니다."
            : "Hermes·Paseo 원본과 작업 폴더는 그대로 남습니다."
        message = """
        \(target.detail) · \(target.title)

        이 주제의 HEJO 대화와 첨부 파일, 연결된 AI 개발실 작업 기록을 영구 삭제합니다. 삭제 후에는 복구할 수 없습니다.

        \(originals)
        """ + (note.map { "\n\n" + $0 } ?? "")
        action = target.confirm
    }

    func cancel() { action = nil }

    func confirm() {
        let submit = action
        action = nil
        submit?()
    }
}

struct TopicDeleteMenuItem: View {
    let target: TopicDeletionTarget?
    @Binding var pending: TopicDeleteConfirmation?

    var body: some View {
        if let target {
            Button("주제 삭제…", role: .destructive) {
                guard pending == nil else { return }
                guard let note = target.note else {
                    pending = TopicDeleteConfirmation(target)
                    return
                }
                Task {
                    let text = await note()
                    if pending == nil { pending = TopicDeleteConfirmation(target, note: text) }
                }
            }
        }
    }
}

extension View {
    /// 스크롤 중 행이 사라져도 확인 대상을 바꾸지 않도록 목록 자체에 붙인다.
    func topicDeleteAlert(_ pending: Binding<TopicDeleteConfirmation?>) -> some View {
        alert("이 주제를 삭제할까요?", isPresented: Binding(
            get: { pending.wrappedValue != nil },
            set: { if !$0 { pending.wrappedValue = nil } }
        ), presenting: pending.wrappedValue) { request in
            Button("취소", role: .cancel) { request.cancel() }
                .keyboardShortcut(.defaultAction)
            Button("삭제", role: .destructive) { request.confirm() }
        } message: { request in
            Text(verbatim: request.message)
        }
    }
}
