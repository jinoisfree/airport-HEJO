import SwiftUI

struct FinanceChatComposer: View {
    @Binding var text: String
    let name: String
    let busy: Bool
    let send: () -> Void
    let stop: () -> Void

    var bindings: ComposerBindings {
        ComposerBindings(
            text: $text, placeholder: "\(name)에게 질문하기", running: busy,
            canSend: !busy && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            model: "로컬", reasoning: "집계", permission: "확인",
            disabledReason: "금융 보호를 위해 첨부·다른 직원 호출·모델·추론·권한 변경·압축은 지원하지 않습니다.",
            send: send, stop: stop)
    }

    var input: ComposerTextView { bindings.basicEditor }

    var body: some View {
        SharedComposer(bindings: bindings)
    }
}
