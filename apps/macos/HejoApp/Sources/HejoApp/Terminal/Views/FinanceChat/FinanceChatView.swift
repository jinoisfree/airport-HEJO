import SwiftUI

struct FinanceChatMessage: Identifiable {
    let id: String
    let fromUser: Bool
    let text: String
    let month: String

    init?(_ row: [String: String]) {
        guard let id = row["id"], !id.isEmpty,
              let role = row["role"], role == "user" || role == "assistant",
              let text = row["text"], !text.isEmpty, let month = row["month"] else { return nil }
        self.id = id
        self.fromUser = role == "user"
        self.text = text
        self.month = month
    }
}

struct FinanceChatView: View {
    let model: FinanceModel
    @Bindable var chat: FinanceChatModel
    let hire: AgentHireModel?
    @Environment(\.palette) private var palette

    private var assigned: Bool {
        !chat.profile.isEmpty && chat.agents.contains { $0["profile"] == chat.profile }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if assigned { AvatarView(profile: chat.profile, name: chat.name, size: 28) }
                FinanceAgentPicker(chat: chat, hire: hire)
                Spacer(minLength: 4)
            }.padding(12)
            Divider()
            conversation
            Divider()
            controls.padding(12)
        }
        .foregroundStyle(palette.cardInk)
        .background(palette.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(palette.cardBorder))
        .padding(.vertical, 10)
        .padding(.trailing, 10)
        .onChange(of: model.month) { chat.discardReviews() }
        .onDisappear { chat.discardReviews() }
        .sheet(item: Binding(get: { chat.entry }, set: { if $0 == nil { chat.discardReviews() } })) { request in
            entryReview(request)
        }
        .sheet(item: Binding(get: { chat.preview }, set: { if $0 == nil { chat.discardReviews() } })) { review in
            FinanceAnalysisReview(request: review, name: chat.name, cancel: chat.cancelPreview) {
                Task { await chat.approve(id: review.id, month: model.month) }
            }
        }
    }

    private func entryReview(_ request: FinanceChatModel.EntryRequest) -> some View {
        let proposal = request.proposal
        return VStack(alignment: .leading, spacing: 12) {
            Text("지출을 기록할까요?").font(.title2.bold())
            LabeledContent("금액", value: "\(proposal.amount.formatted())원 (KRW)")
            LabeledContent("날짜", value: proposal.date)
            LabeledContent("거래 구분", value: "지출")
            LabeledContent("거래처", value: proposal.merchant)
            LabeledContent("분류", value: proposal.category)
            Text("확인을 누르면 가계부에 저장됩니다. 외부로 전송하지 않습니다.")
                .font(.callout).foregroundStyle(palette.dim)
            HStack {
                Spacer()
                Button("취소") { chat.discardReviews() }.keyboardShortcut(.cancelAction)
                Button("확인") {
                    Task {
                        if await chat.confirmEntry(id: request.id, month: model.month) {
                            await model.run()
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(chat.busy || model.busy)
                .accessibilityIdentifier("finance.entry.confirm")
            }
        }.padding(20).frame(width: 390)
    }

    private var conversation: some View {
        let messages = chat.messages.compactMap(FinanceChatMessage.init)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    FinanceMoaView(model: model)
                    ForEach(messages) { message in
                        let shape = UnevenRoundedRectangle(
                            topLeadingRadius: 15, bottomLeadingRadius: message.fromUser ? 15 : 4,
                            bottomTrailingRadius: message.fromUser ? 4 : 15, topTrailingRadius: 15)
                        VStack(alignment: .leading, spacing: 5) {
                            if !message.fromUser {
                                HStack(spacing: 6) {
                                    AvatarView(profile: chat.profile, name: chat.name, size: 22)
                                    Text("\(chat.name) · \(message.month)")
                                        .font(.caption.bold()).foregroundStyle(palette.cardSubtle)
                                }
                            }
                            Text(verbatim: message.text).textSelection(.enabled)
                                .font(.system(size: 14)).lineSpacing(4)
                                .foregroundStyle(message.fromUser ? palette.userBubbleInk : palette.cardInk)
                                .padding(.horizontal, 12).padding(.vertical, 9)
                                .background(message.fromUser ? palette.userBubble : palette.agentBubble, in: shape)
                                .overlay { if !message.fromUser { shape.strokeBorder(palette.agentBubbleBorder) } }
                                .accessibilityLabel("\(message.fromUser ? "나" : chat.name) · \(message.month) \(message.text)")
                        }
                        .padding(message.fromUser ? .leading : .trailing, 30)
                        .frame(maxWidth: .infinity, alignment: message.fromUser ? .trailing : .leading)
                    }
                    if let insight = chat.insight {
                        VStack(alignment: .leading, spacing: 5) {
                            Label("기기 내 AI · 대화에 저장되지 않음", systemImage: "sparkles")
                                .font(.caption.bold()).foregroundStyle(palette.dim)
                            Text(verbatim: insight).textSelection(.enabled)
                        }
                    }
                    Color.clear.frame(height: 1).id("chat-end")
                }.padding(14)
            }
            .onChange(of: messages.last?.id, initial: true) { _, id in
                if id != nil { proxy.scrollTo("chat-end", anchor: .bottom) }
            }
            .onChange(of: chat.insight) { _, insight in
                if insight != nil { proxy.scrollTo("chat-end", anchor: .bottom) }
            }
        }
    }

    private var externalStatus: String {
        guard let caps = chat.capabilities else { return "외부 모델 확인 불가 · 로컬 집계 사용" }
        let target = [caps.provider, caps.model].filter { !$0.isEmpty }.joined(separator: " / ")
        let reason = switch caps.reason {
        case "ready": "전송 전 동의 필요"
        case "unset": "모델 미설정"
        case "unsupported": "지원하지 않는 모델"
        case "missing_key": "인증 키 없음"
        case "unassigned": "담당자 미지정"
        default: "외부 분석 사용 불가"
        }
        return target.isEmpty ? reason : "\(target) · \(reason)"
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let error = chat.error {
                Text(error).foregroundStyle(.red)
            } else if let notice = chat.notice {
                Text(notice).font(.caption)
            } else if !assigned && !chat.busy {
                Text("위에서 금융 담당자를 선택하세요.")
            }
            if assigned || chat.error != nil {
                HStack {
                    Text(externalStatus).font(.caption).foregroundStyle(palette.dim)
                    Spacer()
                    Button("새로고침", systemImage: "arrow.clockwise") { Task { await chat.refresh() } }
                        .labelStyle(.iconOnly).disabled(chat.busy)
                }
            }
            if assigned {
                HStack {
                    Button("외부 AI 전송 미리보기…") { Task { await chat.prepare(month: model.month) } }
                        .disabled(chat.busy || chat.completed || chat.entryIntent || chat.capabilities?.ready != true ||
                                  chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Spacer()
                    Button("동의 철회") { Task { await chat.revoke() } }
                        .disabled(chat.busy && !chat.sending)
                        .help("진행 중인 답변 저장을 막습니다. 이미 보낸 자료는 회수할 수 없습니다.")
                }.controlSize(.small)
            }
            HStack {
                Button("남은 예산") { chat.draft = "남은 예산 알려줘" }
                Button("커피 기록") { chat.draft = "커피 4,500원 기록해 줘" }
                Button("다음 결제") { chat.draft = "다음 결제는 언제야?" }
            }.controlSize(.small).disabled(!assigned || chat.completed || chat.busy || !chat.draft.isEmpty)
            HStack {
                Label("\(model.month) · 로컬", systemImage: "lock")
                Toggle("기기 내 AI", isOn: $chat.onDevice).toggleStyle(.switch)
                    .disabled(chat.busy || chat.completed)
                    .help("이 Mac에서 다음 답변을 요약합니다. 요약은 대화에 저장하지 않습니다.")
                Spacer(minLength: 0)
                Button(chat.completed ? "다시 열기" : "완료 처리",
                       systemImage: chat.completed ? "arrow.uturn.backward" : "checkmark.circle") {
                    Task { await chat.toggleCompletion() }
                }
                .disabled(chat.selectedTopic == nil || (chat.busy && !chat.sending))
                .accessibilityIdentifier("finance.topic.completion")
            }.font(.caption).controlSize(.small)
            FinanceChatComposer(text: $chat.draft, name: chat.name, busy: chat.sending,
                                send: { Task { await chat.send(month: model.month) } },
                                stop: { Task { await chat.stop() } })
                .id(chat.selectedTopic?.id)
                .disabled(!assigned || chat.completed || (chat.busy && !chat.sending))
        }
    }
}
