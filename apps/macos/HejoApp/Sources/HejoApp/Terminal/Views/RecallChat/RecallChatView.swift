import HejoCore
import SwiftUI

enum RecallChatPhase: Equatable {
    case pending(String), clarify, analyze, review([RecallSource]), busy, failure(String)
    case result(RecallSource, summary: RecallImportSummary? = nil)

    var uploadWarning: String? {
        switch self {
        case .pending, .clarify, .analyze:
            "‘일반 첨부로 올리기’를 누르면 원본 파일이 서버에 업로드돼요. 서버에 사본이 남고 내용이 모델에 전송될 수 있어요."
        case .review, .busy, .result, .failure:
            nil
        }
    }

    var notice: String? {
        switch self {
        case .result(let source, let summary):
            RecallImportNotice.success(source, summary: summary)
        case .failure(let message):
            message
        default:
            nil
        }
    }

    var choices: [RecallSource] {
        guard case .review(let sources) = self else { return [] }
        return sources.filter { $0.kind == "claude_app" && $0.state != "blocked" }
    }
}

struct RecallChatView: View {
    let phase: RecallChatPhase
    let cancel: () -> Void
    let regular: () -> Void
    let remember: () -> Void
    let approve: (RecallSource) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch phase {
            case .pending(let filename):
                Text(verbatim: filename).bold().lineLimit(1).truncationMode(.middle)
                Text("파일을 어떻게 쓸지 입력해 보내세요. 예를 들어 ‘기억해 줘’ 또는 ‘분석해 줘’라고 적어 보세요.")
            case .clarify:
                Text("이 파일을 대화 기억에 추가할까요, 일반 첨부로 올릴까요?")
            case .analyze:
                Text("분석하려면 파일을 일반 첨부로 올려 주세요.")
            case .review:
                RecallChatReview(sources: phase.choices, approve: approve, cancel: cancel)
            case .busy:
                HStack {
                    ProgressView("처리 중이에요").controlSize(.small)
                    Button("중지", action: cancel)
                }
            case .result, .failure:
                HStack {
                    if let notice = phase.notice { Text(verbatim: notice) }
                    Button("닫기", action: cancel)
                }
            }
            if let warning = phase.uploadWarning {
                Text(verbatim: warning).font(.caption)
                HStack {
                    if phase != .analyze { Button("기억 설정 확인", action: remember) }
                    Button("일반 첨부로 올리기", action: regular)
                    Button("취소", action: cancel)
                }
            }
        }
        .font(.callout)
        .controlSize(.small)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .roomBox()
        .privacySensitive()
    }
}

private struct RecallChatReview: View {
    let sources: [RecallSource]
    let approve: (RecallSource) -> Void
    let cancel: () -> Void
    @Local private var selection = ""

    var body: some View {
        let selected = sources.count == 1 ? sources.first : sources.first { $0.id == selection }
        if sources.isEmpty {
            Text("관제실에서 Claude 앱 출처를 먼저 연결하세요.")
        } else if sources.count > 1 {
            Picker("Claude 앱 출처", selection: $selection) {
                Text("선택하세요").tag("")
                ForEach(sources) { source in
                    Text("\(source.id) · \(source.device)").tag(source.id)
                }
            }
        } else if let selected {
            Text("Claude 앱 출처 · \(selected.id) · \(selected.device)")
        }
        if let selected {
            Text("서버 SSD에 대화 사본과 검색 색인을 만듭니다.")
            Text("헤드 모델에 검색 내용 전송 \(selected.model ? "허용" : "꺼짐") · 백업 \(selected.backup ? "허용" : "꺼짐")")
            Text("직접 참여한 완전한 대화만 있는지 확인하세요. 자동화 전용 대화가 섞였거나 참여 여부가 불분명하면 취소하세요.")
        }
        HStack {
            if let selected {
                Button("직접 참여 확인 및 전송 승인") { approve(selected) }
            }
            Button("취소", action: cancel)
        }
    }
}
