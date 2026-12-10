// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import HejoCore
import SwiftUI

/// 오른쪽 채팅 카드: 탑승권 머리, 메시지(허락한 일은 CLEARED 도장), 허락·질문 카드, 입력창.
struct ChatView: View {
    let model: TerminalModel
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            if let topic = model.selectedTopic {
                BoardingPass(topic: topic, project: model.selectedProject, model: model)
                MessageList(model: model, topic: topic)
                if let notice = model.notice {
                    Text(notice)
                        .font(.system(size: 12)).foregroundStyle(TerminalPalette.error)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.bottom, 6)
                }
                ComposerView(model: model, topic: topic)
            } else {
                emptyState
            }
        }
        .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(palette.cardBorder, lineWidth: 1))
        .foregroundStyle(palette.cardInk)
        .shadow(color: .black.opacity(palette.isDark ? 0.45 : 0.18), radius: 24, y: 12)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "airplane.departure").font(.system(size: 28)).foregroundStyle(palette.cardSubtle)
            Text(model.selectedProject == nil ? "프로젝트를 고르세요" : "주제를 고르거나 새 주제를 만드세요")
                .font(.system(size: 13)).foregroundStyle(palette.cardSubtle)
            if let notice = model.notice {
                Text(notice).font(.system(size: 12)).foregroundStyle(TerminalPalette.error).padding(.horizontal, 20)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: 탑승권 머리

/// 채팅 머리. 항상 전체 `flight_code`를 보여 준다(`BOARDING PASS · HJ108`).
struct BoardingPass: View {
    let topic: Topic
    let project: Project?
    let model: TerminalModel
    @Environment(\.palette) private var palette

    var body: some View {
        let position = (model.projects.items.firstIndex { $0.id == topic.projectID } ?? 0) + 1
        let gate = TerminalFormat.gateCode(position: position)
        let profile = model.pendingForSelectedTopic.first?.profile ?? topic.defaultRecipient?.profile ?? topic.agents.first
        let member = project?.members.first { $0.profile == profile }
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("BOARDING PASS · \(topic.flightCode)")
                    .font(.mono(10, .medium)).tracking(1.2).foregroundStyle(palette.cardSubtle)
                HStack(spacing: 8) {
                    Text(project?.name ?? "").lineLimit(1)
                    Text("→").foregroundStyle(palette.accent).fontWeight(.regular)
                    Text(topic.title).lineLimit(1)
                }
                .font(.system(size: 15, weight: .bold))
                HStack(spacing: 10) {
                    if let profile {
                        AvatarView(profile: profile, name: member?.displayNameOrProfile ?? profile, size: 20)
                        Text(member?.displayNameOrProfile ?? profile)
                    }
                    FlapTiles(cells: Array(topic.status.rawValue), ink: TerminalPalette.tileInk(StatusTone(topic.status)))
                }
                .font(.system(size: 12)).foregroundStyle(palette.cardSubtle).padding(.top, 4)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 2) {
                Text(gate).font(.mono(18, .bold)).foregroundStyle(palette.ticketNumber)
                Text("GATE").font(.mono(9, .medium)).tracking(0.9).foregroundStyle(palette.cardSubtle)
            }
            .frame(width: 84).frame(maxHeight: .infinity)
            .background(palette.ticketStub)
            .overlay(alignment: .leading) {
                Path { p in p.move(to: .zero); p.addLine(to: CGPoint(x: 0, y: 200)) }
                    .stroke(palette.cardInk.opacity(0.15), style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                    .frame(width: 2)
            }
        }
        .background(palette.ticket)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(palette.cardInk.opacity(0.1), lineWidth: 1))
        .overlay(alignment: .topTrailing) { punch.offset(x: -75, y: -9) }
        .overlay(alignment: .bottomTrailing) { punch.offset(x: -75, y: 9) }
        .padding(EdgeInsets(top: 12, leading: 12, bottom: 0, trailing: 12))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("탑승권 \(topic.flightCode), \(topic.title), \(topic.status.rawValue)")
    }

    private var punch: some View {
        Circle().fill(palette.cardBackground).frame(width: 16, height: 16)
            .overlay(Circle().strokeBorder(palette.cardInk.opacity(0.1), lineWidth: 1))
    }
}

// MARK: 메시지 목록

struct MessageList: View {
    let model: TerminalModel
    let topic: Topic
    @Environment(\.palette) private var palette

    var body: some View {
        let state = model.messages
        let members = model.crew
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    topFooter(state)
                    ForEach(state.items) { message in
                        MessageRow(message: message, members: members, gate: gateCode)
                            .id(message.id)
                            .onAppear { model.messageRowAppeared(message.id) }
                    }
                    ForEach(model.pendingForSelectedTopic) { item in
                        PendingCard(item: item, members: members, model: model).id("pending-" + item.id)
                    }
                    bottomState(state)
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 20).padding(.vertical, 12)
            }
            .defaultScrollAnchor(.bottom)
            // 위로 이어 받아 목록 앞에 항목이 붙어도 보던 자리를 지킨다.
            .onChange(of: state.items.first?.id) { old, _ in
                if let old { proxy.scrollTo(old, anchor: .top) }
            }
            .onChange(of: state.items.last?.id) { _, _ in
                withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: model.pendingForSelectedTopic.count) { _, _ in
                withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .id(topic.id)
        }
    }

    private var gateCode: String {
        TerminalFormat.gateCode(position: (model.projects.items.firstIndex { $0.id == topic.projectID } ?? 0) + 1)
    }

    /// 위쪽(과거) 불러오기 상태: 실패하면 이미 보인 메시지를 두고 그 자리에 재시도.
    @ViewBuilder private func topFooter(_ state: ListState<Message>) -> some View {
        if let failure = state.failure, failure.direction != .below {
            RetryRow(message: "대화를 불러오지 못했어요 · \(failure.error.description)", action: model.retryMessages)
        } else if state.phase == .loadingAbove || state.phase == .loadingInitial {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private func bottomState(_ state: ListState<Message>) -> some View {
        if state.items.isEmpty && state.hasLoadedInitialPage && state.failure == nil {
            Text("아직 대화가 없어요. 아래에서 첫 메시지를 보내 보세요.")
                .font(.system(size: 12)).foregroundStyle(palette.cardSubtle).frame(maxWidth: .infinity).padding(.top, 24)
        }
    }
}

struct MessageRow: View {
    let message: Message
    let members: [Member]
    let gate: String
    @Environment(\.palette) private var palette

    private let bubbleWidth: CGFloat = 300

    var body: some View {
        switch message.authorKind {
        case .user: userRow
        case .agent: agentRow
        }
    }

    private var userRow: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(message.text)
                .font(.system(size: 13)).foregroundStyle(palette.userBubbleInk)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(
                    UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14, bottomTrailingRadius: 4, topTrailingRadius: 14)
                        .fill(palette.userBubble))
                .frame(maxWidth: bubbleWidth, alignment: .trailing)
            if let receipt = RecipientResolver.receiptText(recipients: message.recipients, members: members) {
                Text(receipt).font(.system(size: 11)).foregroundStyle(palette.cardSubtle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var agentRow: some View {
        let profile = message.authorProfile ?? ""
        let name = members.first { $0.profile == profile }?.displayNameOrProfile ?? profile
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                AvatarView(profile: profile, name: name, size: 18)
                Text(name + (TerminalFormat.clock(iso: message.createdAt).map { " · " + $0 } ?? ""))
            }
            .font(.system(size: 11)).foregroundStyle(palette.cardSubtle)

            VStack(alignment: .leading, spacing: 4) {
                Text(message.text + (message.state == .streaming ? " ▍" : ""))
                    .font(.system(size: 13))
                    .textSelection(.enabled)
                if let line = stateLine { Text(line).font(.system(size: 11)).foregroundStyle(stateColor) }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(
                UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 4, bottomTrailingRadius: 14, topTrailingRadius: 14)
                    .fill(palette.agentBubble))
            .overlay(
                UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 4, bottomTrailingRadius: 14, topTrailingRadius: 14)
                    .strokeBorder(palette.agentBubbleBorder, lineWidth: 1))
            .overlay(alignment: .topTrailing) {
                if message.cleared {
                    ClearedStamp(gate: gate, dateText: TerminalFormat.stampDate(iso: message.completedAt ?? message.createdAt))
                        .offset(x: 26, y: -34)
                }
            }
            .frame(maxWidth: bubbleWidth, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, message.cleared ? 24 : 0)
    }

    private var stateLine: String? {
        switch message.state {
        case .completed: return nil
        case .streaming: return "작성 중…"
        case .failed: return "답하지 못했어요" + (message.error.map { " · " + $0.message } ?? "")
        case .cancelled: return "중단됨"
        }
    }

    private var stateColor: Color {
        message.state == .failed ? TerminalPalette.error : palette.cardSubtle
    }
}

// MARK: 허락·질문 카드

struct PendingCard: View {
    let item: Pending
    let members: [Member]
    let model: TerminalModel
    @Environment(\.palette) private var palette
    @Local private var busy = false
    @Local private var answers: [String: String] = [:]

    var body: some View {
        let name = members.first { $0.profile == item.profile }?.displayNameOrProfile ?? item.profile
        VStack(alignment: .leading, spacing: 6) {
            switch item {
            case .approval(let approval): approvalBody(approval, name: name)
            case .question(let question): questionBody(question, name: name)
            }
        }
        .padding(12)
        .background(palette.agentBubble, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(hex: 0xF2A900), lineWidth: 1.5))
        .frame(maxWidth: 360, alignment: .leading)
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.mono(10, .semibold)).tracking(1).foregroundStyle(palette.ticketNumber)
    }

    @ViewBuilder private func approvalBody(_ approval: ApprovalPending, name: String) -> some View {
        label("CLEARANCE REQUEST · \(name)")
        Text(approval.description.isEmpty ? "명령을 실행해도 될까요?" : approval.description).font(.system(size: 13, weight: .bold))
        Text(approval.command)
            .font(.mono(12)).textSelection(.enabled)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.isDark ? Color(hex: 0x1B1D22) : Color(hex: 0xF2F2F3), in: RoundedRectangle(cornerRadius: 6))
        HStack(spacing: 6) {
            ForEach(approval.choices, id: \.self) { choice in
                Button { send(choice) } label: {
                    Text(title(choice)).font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 10).frame(height: 28)
                        .foregroundStyle(choice == .allowOnce ? TerminalPalette.amberInk : (choice == .deny ? TerminalPalette.error : palette.cardInk))
                        .background(choice == .allowOnce ? Color(hex: 0xF2A900) : palette.cardBackground, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(choice == .allowOnce ? .clear : palette.cardInk.opacity(0.14), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(busy)
            }
        }
    }

    private func title(_ choice: ApprovalChoice) -> String {
        switch choice {
        case .allowOnce: return "한 번 허락"
        case .allowAlwaysTopic: return "이 주제에서 항상"
        case .deny: return "거절"
        }
    }

    private func send(_ choice: ApprovalChoice) {
        busy = true
        Task { await model.respond(to: item, choice: choice); busy = false }
    }

    @ViewBuilder private func questionBody(_ question: QuestionPending, name: String) -> some View {
        label("PAGING · \(name)의 질문")
        ForEach(question.questions, id: \.qid) { entry in
            VStack(alignment: .leading, spacing: 6) {
                Text(entry.question).font(.system(size: 13, weight: .semibold))
                if let choices = entry.choices, !choices.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(choices, id: \.self) { choice in
                            let selected = isSelected(entry, choice)
                            Button { toggle(entry, choice) } label: {
                                Text(choice).font(.system(size: 12))
                                    .padding(.horizontal, 10).frame(height: 26)
                                    .foregroundStyle(selected ? TerminalPalette.amberInk : palette.cardInk)
                                    .background(selected ? Color(hex: 0xF2A900) : palette.cardBackground, in: RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(palette.cardInk.opacity(0.14), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } else {
                    TextField("답", text: Binding(get: { answers[entry.qid] ?? "" }, set: { answers[entry.qid] = $0 }))
                        .textFieldStyle(.roundedBorder).font(.system(size: 12))
                }
            }
        }
        Button { submitAnswers(question) } label: {
            Text("답하기").font(.system(size: 12, weight: .medium)).padding(.horizontal, 12).frame(height: 28)
                .foregroundStyle(TerminalPalette.amberInk).background(Color(hex: 0xF2A900), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain).disabled(busy)
    }

    private func isSelected(_ entry: PendingQuestion, _ choice: String) -> Bool {
        (answers[entry.qid] ?? "").components(separatedBy: ", ").contains(choice)
    }

    /// 여러 개 고르기(`multi_select`)는 ", "로 이어 한 문자열로 보낸다(형식은 계약의 [미확인] 항목).
    private func toggle(_ entry: PendingQuestion, _ choice: String) {
        var current = (answers[entry.qid] ?? "").components(separatedBy: ", ").filter { !$0.isEmpty }
        if entry.multiSelect {
            if let index = current.firstIndex(of: choice) { current.remove(at: index) } else { current.append(choice) }
        } else {
            current = [choice]
        }
        answers[entry.qid] = current.joined(separator: ", ")
    }

    private func submitAnswers(_ question: QuestionPending) {
        let payload: [String: String?] = Dictionary(uniqueKeysWithValues: question.questions.map { entry in
            let value = answers[entry.qid] ?? ""
            return (entry.qid, value.isEmpty ? nil : value)
        })
        busy = true
        Task { await model.respond(to: item, answers: payload); busy = false }
    }
}
