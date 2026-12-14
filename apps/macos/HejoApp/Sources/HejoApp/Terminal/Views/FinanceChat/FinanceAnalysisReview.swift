import Foundation
import HejoCore
import SwiftUI

struct FinanceAnalysisRequest: Identifiable {
    let id: String
    let revision: String
    let month: String
    let text: String
    let target: FinanceChatCapabilities
    let digest: String
    let payload: FinanceAnalysisPayload

    init?(id: String, revision: String, month: String, text: String,
          target: FinanceChatCapabilities, row: FinanceChatPreview) {
        guard target.ready, row.profile == target.profile, row.provider == target.provider,
              row.model == target.model, let payload = FinanceAnalysisPayload(row.payload) else { return nil }
        self.id = id
        self.revision = revision
        self.month = month
        self.text = text
        self.target = target
        digest = row.digest
        self.payload = payload
    }
}

struct FinanceAnalysisReview: View {
    let request: FinanceAnalysisRequest
    let name: String
    let cancel: () -> Void
    let approve: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("외부 AI에 보낼 자료 확인").font(.title2.bold())
            Text(verbatim: "\(name) · \(request.target.provider) / \(request.target.model)")
                .font(.headline).textSelection(.enabled)
            Text("기존 구독과 별개인 전용 API를 사용해 요금이 발생할 수 있습니다.")
            Text("질문과 대화 기록은 제외합니다. 최대 3개월·거래 60건까지 보내며, 분류와 가맹점 이름은 허용 목록에 있는 것만 포함합니다.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(request.payload.summary).font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(request.payload.periods) { period in
                        Text(verbatim: period.id).font(.headline)
                        if period.items.isEmpty {
                            Text("해당 월에 보낼 내역이 없습니다.").foregroundStyle(.secondary)
                        }
                        ForEach(period.items.indices, id: \.self) { index in
                            let item = period.items[index]
                            HStack(alignment: .firstTextBaseline) {
                                Text(verbatim: item.label)
                                Spacer()
                                Text(verbatim: item.amount).monospacedDigit().layoutPriority(1)
                            }
                        }
                        Divider()
                    }
                    DisclosureGroup("전송 자료 전체 보기 (JSON)") {
                        Text(verbatim: request.payload.json)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.padding(12)
            }
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            Text("이번 요청에만 동의합니다. 철회해도 이미 보낸 자료는 회수할 수 없습니다.")
            HStack {
                Spacer()
                Button("취소", action: cancel).keyboardShortcut(.cancelAction)
                Button("동의하고 한 번 전송", action: approve).buttonStyle(.borderedProminent)
            }
        }.padding(20).frame(width: 520, height: 500)
    }
}
