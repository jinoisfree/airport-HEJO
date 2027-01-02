import AppKit
import HejoCore
import SwiftUI

// Paseo 작업(runtime paseo)의 채팅 기록. Paseo 앱의 대화처럼 메시지 전문·접힌 생각·한 줄 도구 호출·흐름 카드를 그린다.
// 값은 status의 timeline과 job(flow, flow_note, questions)에서만 오고 앱이 만들지 않는다.

/// 도구 호출 한 줄. 같은 call_id는 마지막 상태 하나로 합친다.
struct StudioToolLine: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    var status: String?
    let child: Bool

    /// 상태 글. 모르는 값은 서버 값 그대로다.
    var statusText: String {
        switch status?.lowercased() {
        case nil, "": ""
        case "running", "pending", "executing", "in_progress", "loading": "실행 중"
        case "completed", "success", "succeeded", "done": "완료"
        case "failed", "error": "실패"
        case "canceled", "cancelled": "취소"
        case let other?: other
        }
    }

    var running: Bool { statusText == "실행 중" }
    var failed: Bool { statusText == "실패" }
}

/// 채팅 칸의 한 줄. 이웃한 도구 호출은 Paseo처럼 한 묶음이다.
enum StudioChatRow: Equatable, Identifiable, Sendable {
    case message(seq: Int, actor: String, text: String)
    case reasoning(seq: Int, text: String)
    case tools(seq: Int, [StudioToolLine])
    /// 압축·오류·알림·할 일 같은 한 줄 알림. kind는 timeline의 kind 그대로다.
    case event(seq: Int, kind: String, text: String)
    case card(seq: Int, StudioDevCard)
    /// lead 작업: 팀장 대화 메시지(actor user 또는 lead). 일반 말풍선이다.
    case lead(seq: Int, actor: String, text: String)
    /// lead 작업: 서버가 팀장에게 보낸 진행 알림 한 줄.
    case relay(StudioDevTimelineItem)
    /// lead 작업: Paseo 세션 메시지. 기본은 접힌 한 줄이고 펼치면 전문이다.
    case paseo(seq: Int, actor: String, text: String)
    /// 사용자가 Paseo 앱에서 같은 세션에 직접 보낸 지시(origin paseo, 사용자 지시 U13).
    /// 사용자가 한 말이므로 lead 작업에서도 접지 않고 "Paseo 앱에서" 라벨을 단 사용자 말풍선이다.
    case fromPaseoApp(seq: Int, text: String)
    /// 개발 흐름 플러그인이 보낸 자동 지시(origin workflow). 긴 지시문이라 접힌 한 줄이다.
    case instruction(seq: Int, text: String)
    /// 개발팀장이 hejo_devroom(order·tell)으로 Paseo 세션에 보낸 메시지(origin lead). 팀장이 무엇을 시켰는지 사용자가
    /// 바로 볼 수 있게 접지 않고 "팀장 → Paseo" 이름을 단 말풍선이다(독립 검증 지적: 팀장 지시가 눈에 띄어야 한다).
    case fromLead(seq: Int, text: String)
    /// 사용자 메시지에 붙은 사진(계약 **개발실 사진**). 그 메시지 바로 뒤에 사용자 쪽으로 붙는다.
    case photos(seq: Int, images: [StudioDevTimelineImage])

    var id: Int {
        switch self {
        case .message(let seq, _, _), .reasoning(let seq, _), .tools(let seq, _), .event(let seq, _, _), .card(let seq, _),
             .lead(let seq, _, _), .paseo(let seq, _, _), .fromPaseoApp(let seq, _), .instruction(let seq, _),
             .fromLead(let seq, _): seq
        case .relay(let item): item.seq
        case .photos(let seq, _): -seq - 1                 // 같은 메시지 줄(seq)과 겹치지 않는 자리
        }
    }

    /// 화면 갱신(자동 내림) 판단용. 마지막 줄이 자라거나 상태가 바뀌면 값이 바뀐다.
    var signature: String {
        switch self {
        case .message(let seq, _, let text), .reasoning(let seq, let text), .event(let seq, _, let text),
             .lead(let seq, _, let text), .paseo(let seq, _, let text),
             .fromPaseoApp(let seq, let text), .instruction(let seq, let text), .fromLead(let seq, let text):
            "\(seq)|\(text.count)"
        case .relay(let item): "\(item.seq)|\(item.summary.count)"
        case .tools(let seq, let lines): "\(seq)|" + lines.map { $0.id + ($0.status ?? "") }.joined(separator: ",")
        case .card(let seq, let card): "\(seq)|\(card.kind)|\(card.id)"
        case .photos(let seq, let images): "\(seq)|photos|" + images.map(\.id).joined(separator: ",")
        }
    }
}

extension StudioWorkspaceModel {
    /// timeline → 채팅 줄. 메시지는 전문(text), 없으면 요약(summary)이다. 모르는 kind는 그리지 않는다.
    nonisolated static func paseoRows(_ timeline: [StudioDevTimelineItem]) -> [StudioChatRow] {
        chatRows(timeline, lead: false)
    }

    /// lead 작업의 합친 기록(서버가 시각순으로 준 그대로): 팀장 대화는 말풍선, relay는 흐린 한 줄,
    /// Paseo 메시지는 접힌 줄, 도구 묶음·카드(제안 카드 포함)는 Paseo 작업과 같다.
    /// 다만 Paseo 앱에서 사용자가 직접 보낸 지시(origin paseo)는 접지 않은 사용자 말풍선이다.
    nonisolated static func leadRows(_ timeline: [StudioDevTimelineItem]) -> [StudioChatRow] {
        chatRows(timeline, lead: true)
    }

    private nonisolated static func chatRows(_ timeline: [StudioDevTimelineItem], lead: Bool) -> [StudioChatRow] {
        var rows: [StudioChatRow] = []
        var calls: [String: (row: Int, line: Int)] = [:]
        for item in timeline {
            let kind = item.kind.lowercased()
            let body = item.text.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } ?? item.summary
            let blank = body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            switch kind {
            case "lead_message" where lead:
                guard !blank else { continue }
                rows.append(.lead(seq: item.seq, actor: item.actor == "user" ? "user" : "lead", text: body))
            case "relay" where lead:
                guard !item.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                rows.append(.relay(item))
            case "user_message", "assistant_message", "message":
                let photos = kind == "user_message" ? (item.images ?? []) : []
                defer { if !photos.isEmpty { rows.append(.photos(seq: item.seq, images: photos)) } }
                guard !blank else { continue }
                let actor = kind == "user_message" ? "user" : item.actor
                // 출처(origin, U13): Paseo 앱에서 사용자가 직접 한 말은 라벨 단 말풍선, 플러그인 자동 지시는 접힌 줄.
                // hejo·null은 그대로(일반 작업은 전문 말풍선, lead 작업은 접힌 Paseo 줄)다.
                if kind == "user_message", item.origin == "paseo" {
                    rows.append(.fromPaseoApp(seq: item.seq, text: body))
                } else if kind == "user_message", item.origin == "lead" {
                    rows.append(.fromLead(seq: item.seq, text: body))
                } else if kind == "user_message", item.origin == "workflow" {
                    rows.append(.instruction(seq: item.seq, text: body))
                } else {
                    rows.append(lead ? .paseo(seq: item.seq, actor: actor, text: body) : .message(seq: item.seq, actor: actor, text: body))
                }
            case "reasoning":
                guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                rows.append(.reasoning(seq: item.seq, text: body))
            case "tool_call":
                let id = item.callID ?? "seq-\(item.seq)"
                if let at = calls[id], case .tools(let seq, var lines) = rows[at.row] {
                    // 같은 호출의 새 상태는 처음 자리에서 바꾼다.
                    lines[at.line].status = item.status ?? lines[at.line].status
                    rows[at.row] = .tools(seq: seq, lines)
                    continue
                }
                let line = StudioToolLine(id: id, name: item.summary.isEmpty ? "도구" : item.summary,
                                          status: item.status, child: item.actor == "child")
                if case .tools(let seq, var lines)? = rows.last {
                    lines.append(line)
                    rows[rows.count - 1] = .tools(seq: seq, lines)
                    calls[id] = (rows.count - 1, lines.count - 1)
                } else {
                    rows.append(.tools(seq: item.seq, [line]))
                    calls[id] = (rows.count - 1, 0)
                }
            case "card":
                if let card = item.card { rows.append(.card(seq: item.seq, card)) }
            case "compaction", "error", "notification", "todo":
                rows.append(.event(seq: item.seq, kind: kind, text: eventText(kind: kind, item: item)))
            default:
                continue
            }
        }
        return rows
    }

    nonisolated static func eventText(kind: String, item: StudioDevTimelineItem) -> String {
        switch kind {
        case "compaction":
            let state = switch item.status?.lowercased() {
            case "loading"?: "진행 중"
            case "completed"?: "완료"
            case "failed"?, "error"?: "실패"
            default: ""
            }
            return state.isEmpty ? "대화 압축" : "대화 압축 · " + state
        case "todo":
            let count = item.summary.hasPrefix("todo ") ? String(item.summary.dropFirst(5)) : item.summary
            return "할 일 " + count
        default:
            return item.summary
        }
    }

    /// 고른 작업이 Paseo 작업인가. 이때 채팅은 Paseo 기록으로 그리고 격리 UI는 숨긴다.
    var paseoJob: StudioDevJob? { selectedJob.flatMap { $0.isPaseo ? $0 : nil } }

    /// Paseo 입력창 값: 공통 입력창 그대로이고, 권한 칩은 Paseo 세션 설정을 따른다는 뜻으로 고를 수 없다.
    func paseoComposerBindings(open: @escaping (StudioPickerKind) -> Void) -> ComposerBindings {
        var bindings = composerBindings(open: open)
        bindings.permission = Self.paseoPermissionLabel
        bindings.disabledReason = sendBlocker ?? photoReason(otherwise: Self.attachmentNote)
        bindings.choosePermission = nil
        return bindings
    }
}

/// Paseo 작업 입력창. 모양은 공통 `SharedComposer`, 모델·추론 목록은 `StudioPickerList` 그대로다.
/// lead 작업은 권한 칩 자리가 받는 쪽(팀장·Paseo) 칩이 된다.
struct StudioPaseoComposer: View {
    let workspace: StudioWorkspaceModel
    @Local private var picker: StudioPickerKind? = nil
    @Local private var choosingRecipient = false

    var body: some View {
        let bindings = workspace.leadJob == nil
            ? workspace.paseoComposerBindings { picker = $0 }
            : workspace.leadComposerBindings(open: { picker = $0 }, chooseRecipient: { choosingRecipient = true })
        SharedComposer(bindings: bindings)
            .popover(item: $picker, arrowEdge: .top) { kind in
                StudioPickerList(workspace: workspace, kind: kind) { picker = nil }
            }
            .background {
                Color.clear.popover(isPresented: $choosingRecipient, arrowEdge: .top) {
                    StudioRecipientList(workspace: workspace) { choosingRecipient = false }
                }
            }
    }
}

/// 받는 쪽 고르기. Paseo는 이 작업에 세션이 있을 때만 고를 수 있다.
struct StudioRecipientList: View {
    let workspace: StudioWorkspaceModel
    let done: () -> Void

    var body: some View {
        StudioPickerPanel(title: "받는 쪽") {
            ForEach(StudioWorkspaceModel.recipientOptions, id: \.id) { option in
                let blocker = workspace.recipientBlocker(option.id)
                let selected = workspace.selectedRecipient == option.id
                Button {
                    workspace.chooseRecipient(option.id)
                    done()
                } label: {
                    HStack {
                        Text(verbatim: option.label).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 12)
                        if blocker != nil { Image(systemName: "lock.fill").accessibilityHidden(true) }
                        if selected { Image(systemName: "checkmark").font(.system(size: 16, weight: .bold)) }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, minHeight: StudioPickerLayout.rowHeight, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .studioChoice(selected: selected)
                .disabled(blocker != nil)
                .help(blocker ?? option.help)
                .accessibilityIdentifier("studio.recipient." + option.id)
            }
        }
    }
}

/// 채팅 머리 아래의 흐름 상태와 해당 작업에서 확인한 모델·잔여 한도.
struct StudioPaseoFlowHeader: View {
    let job: StudioDevJob
    var evidence = StudioModelEvidence()
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let flow = job.flow { StudioFlowStatusLine(flow: flow, push: job.pushProgress) }
            if let note = job.flowNote, !note.isEmpty {
                Label { Text(verbatim: note).lineLimit(1).truncationMode(.tail) } icon: { Image(systemName: "info.circle") }
                    .font(.caption).foregroundStyle(palette.cardSubtle)
                    .help(note)
                    .accessibilityIdentifier("studio.flow.note")
            }
            StudioModelEvidenceView(evidence: evidence)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 8)
    }
}

/// 세션이 답을 기다리는 질문·권한 요청. 입력창 바로 위에 쌓인다.
struct StudioPaseoQuestions: View {
    let workspace: StudioWorkspaceModel
    let job: StudioDevJob

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(job.questions) { request in
                StudioQuestionCardView(request: request, actions: workspace)
            }
        }
        .accessibilityIdentifier("studio.questions")
    }
}

/// Paseo 기록의 줄들. 스크롤·자동 내림은 `StudioTimelineView`가 맡는다.
struct StudioPaseoRows: View {
    let workspace: StudioWorkspaceModel
    let job: StudioDevJob
    let rows: [StudioChatRow]

    var body: some View {
        ForEach(rows) { row in
            Group {
                switch row {
                case .message(_, let actor, let text): StudioPaseoMessage(actor: actor, text: text)
                case .reasoning(_, let text): StudioPaseoReasoning(text: text)
                case .tools(_, let lines): StudioPaseoTools(lines: lines)
                case .event(_, let kind, let text): StudioPaseoEvent(kind: kind, text: text)
                case .card(_, let card): StudioFlowCardView(card: card, job: job, actions: workspace)
                case .lead(_, let actor, let text):
                    StudioPaseoMessage(actor: actor, text: text, name: actor == "user" ? nil : job.lead?.displayName ?? "개발팀장")
                case .relay(let item): StudioRelayLine(item: item)
                case .paseo(_, let actor, let text): StudioPaseoFolded(actor: actor, text: text)
                case .fromPaseoApp(_, let text): StudioPaseoMessage(actor: "user", text: text, source: StudioPaseoMessage.paseoAppLabel)
                case .instruction(_, let text):
                    StudioPaseoFolded(actor: "user", text: text, title: StudioPaseoFolded.instructionHeading,
                                      identifier: "studio.paseo.instruction")
                case .fromLead(_, let text):
                    StudioPaseoMessage(actor: "lead", text: text,
                                       name: (job.lead?.displayName ?? "개발팀장") + StudioPaseoMessage.leadToPaseoSuffix)
                case .photos(_, let images): StudioTimelinePhotos(workspace: workspace, job: job, images: images)
                }
            }
            .background(StudioHistoryMarker(id: row.id))
        }
    }
}

/// 메시지 전문. 일반 채팅과 같은 서식 렌더러(FormattedMessageText)로 그린다.
struct StudioPaseoMessage: View {
    let actor: String
    let text: String
    /// 말풍선 위에 붙이는 보낸 이 이름(팀장 대화). 없으면 붙이지 않는다.
    var name: String? = nil
    /// 사용자 말풍선 위에 붙이는 출처 라벨(Paseo 앱에서 직접 보낸 지시). 없으면 붙이지 않는다.
    var source: String? = nil
    @Environment(\.palette) private var palette

    static let paseoAppLabel = "Paseo 앱에서"
    /// 팀장이 Paseo 세션에 보낸 메시지의 이름 뒤에 붙인다("개발팀장 → Paseo").
    static let leadToPaseoSuffix = " → Paseo"
    /// VoiceOver가 읽는 출처. 말풍선 앞에서 읽힌다.
    static let paseoAppAccessibility = "Paseo 앱에서 보낸 메시지"

    var body: some View {
        let mine = actor == "user"
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: 15, bottomLeadingRadius: mine ? 15 : 4,
            bottomTrailingRadius: mine ? 4 : 15, topTrailingRadius: 15)
        VStack(alignment: mine ? .trailing : .leading, spacing: 4) {
            if actor == "child" {
                Text("하위 작업").font(.caption.bold()).foregroundStyle(palette.cardSubtle)
            } else if let name, !mine {
                Text(verbatim: name).font(.caption.bold()).foregroundStyle(palette.cardSubtle)
            } else if let source, mine {
                Text(verbatim: source)
                    .font(.caption.bold()).foregroundStyle(palette.cardSubtle)
                    .accessibilityLabel(Text(verbatim: source == Self.paseoAppLabel ? Self.paseoAppAccessibility : source))
                    .accessibilityIdentifier("studio.paseo.source")
            }
            ShrinkWrapLayout {
                FormattedMessageText(source: text, style: MessageTextStyle(scheme: mine && !palette.isDark ? .dark : nil),
                                     onMention: { _ in }, onFlight: { _ in })
            }
            .foregroundStyle(mine ? palette.userBubbleInk : palette.cardInk)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(mine ? palette.userBubble : palette.agentBubble, in: shape)
            .overlay { if !mine { shape.strokeBorder(palette.agentBubbleBorder) } }
            .contextMenu {
                Button("복사") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
            }
        }
        .padding(mine ? .leading : .trailing, 30)
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }
}

/// 생각(reasoning). 기본은 접힌 흐린 한 줄이고 누르면 펼친다.
struct StudioPaseoReasoning: View {
    let text: String
    @Local private var expanded = false
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
                    Text("생각").font(.caption.bold())
                    if !expanded {
                        Text(verbatim: firstLine).font(.caption).lineLimit(1).truncationMode(.tail)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(expanded ? "생각 접기" : "생각 펼치기")
            if expanded {
                Text(verbatim: text).font(.caption).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 14)
            }
        }
        .foregroundStyle(palette.dim)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var firstLine: String {
        text.split(whereSeparator: \.isNewline).first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
    }
}

/// lead 작업의 Paseo 세션 메시지. 기본은 "Paseo" 접힌 한 줄이고 누르면 전문을 펼친다.
struct StudioPaseoFolded: View {
    let actor: String
    let text: String
    /// 머리 글 대신 쓸 제목(개발 흐름 자동 지시). 없으면 actor로 정한다.
    var title: String? = nil
    var identifier: String = "studio.paseo.folded"
    @Local private var expanded = false
    @Environment(\.palette) private var palette

    static func heading(_ actor: String) -> String {
        switch actor {
        case "user": "Paseo · 요청"
        case "child": "Paseo · 하위 작업"
        default: "Paseo"
        }
    }

    /// 개발 흐름 플러그인의 자동 지시(origin workflow) 머리 글.
    static let instructionHeading = "개발 흐름 자동 지시"

    /// VoiceOver 글. 자동 지시는 출처가 읽히게 제목을 쓴다.
    static func accessibility(title: String?, expanded: Bool) -> String {
        let subject = title ?? "Paseo 메시지"
        return subject + (expanded ? " 접기" : " 펼치기")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
                    Text(verbatim: title ?? Self.heading(actor)).font(.caption.bold())
                    if !expanded {
                        Text(verbatim: firstLine).font(.caption).lineLimit(1).truncationMode(.tail)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Self.accessibility(title: title, expanded: expanded))
            .accessibilityIdentifier(identifier)
            if expanded {
                FormattedMessageText(source: text, style: MessageTextStyle(scheme: nil), onMention: { _ in }, onFlight: { _ in })
                    .foregroundStyle(palette.cardInk)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.agentBubble.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .foregroundStyle(palette.cardSubtle)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var firstLine: String {
        text.split(whereSeparator: \.isNewline).first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
    }
}

/// 이웃한 도구 호출 묶음. 한 줄에 이름과 상태만 보이고, 많으면 앞쪽을 접는다.
struct StudioPaseoTools: View {
    static let visible = 4
    let lines: [StudioToolLine]
    @Local private var expanded = false
    @Environment(\.palette) private var palette

    var body: some View {
        let hidden = expanded ? 0 : max(0, lines.count - Self.visible)
        VStack(alignment: .leading, spacing: 3) {
            if hidden > 0 {
                Button("도구 호출 \(hidden)개 더 보기") { expanded = true }
                    .buttonStyle(.plain).font(.caption).foregroundStyle(palette.dim)
            }
            ForEach(lines.suffix(lines.count - hidden)) { line in
                HStack(spacing: 6) {
                    icon(line).frame(width: 12)
                    Text(verbatim: (line.child ? "하위 작업 · " : "") + line.name)
                        .font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                    if !line.statusText.isEmpty {
                        Text(verbatim: line.statusText).font(.caption).foregroundStyle(line.failed ? Color.red : palette.dim)
                    }
                }
                .foregroundStyle(palette.cardSubtle)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.agentBubble.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private func icon(_ line: StudioToolLine) -> some View {
        if line.running {
            ProgressView().controlSize(.mini)
        } else if line.failed {
            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.red)
        } else if line.statusText == "완료" {
            Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
        } else {
            Image(systemName: "wrench.and.screwdriver").font(.system(size: 9))
        }
    }
}

/// 압축·오류·알림·할 일 한 줄.
struct StudioPaseoEvent: View {
    let kind: String
    let text: String
    @Environment(\.palette) private var palette

    var body: some View {
        Label {
            Text(verbatim: text).lineLimit(2)
        } icon: {
            Image(systemName: symbol)
        }
        .font(.caption)
        .foregroundStyle(kind == "error" ? Color.red : palette.dim)
        .frame(maxWidth: .infinity, alignment: kind == "compaction" ? .center : .leading)
    }

    private var symbol: String {
        switch kind {
        case "compaction": "arrow.down.right.and.arrow.up.left"
        case "error": "exclamationmark.triangle"
        case "todo": "checklist"
        default: "bell"
        }
    }
}
