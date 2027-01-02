import AppKit
import HejoCore
import SwiftUI

/// 글이 최근 영역에서 지난 기록으로 옮겨가도 펼친 상태를 유지한다. 작업이 바뀌면 함께 버린다.
@MainActor @Observable final class StudioFlightDisclosure {
    private var open: Set<Int> = []

    func binding(_ id: Int) -> Binding<Bool> {
        Binding(get: { self.open.contains(id) }, set: { expanded in
            if expanded { self.open.insert(id) }
            else { self.open.remove(id) }
        })
    }
}

/// DEV PASS 뒷면 주 탭. 질문과 권한 요청은 기존 입력창 위에 그대로 있다.
struct StudioFlightLog: View {
    let workspace: StudioWorkspaceModel
    let job: StudioDevJob
    let link: DevLink?
    let rows: [StudioFlightEntry]
    let loaded: Bool
    let failure: String?
    @Environment(\.flightDisplay) private var flight
    @Environment(\.palette) private var palette
    @Local private var navigation = StudioHistoryNavigation()

    private var display: StudioFlightDisplay {
        flight ?? StudioFlightDisplay(job: job, link: link, loaded: loaded, failed: failure != nil,
                                      timeline: workspace.timeline)
    }

    var body: some View {
        let display = self.display
        return VStack(alignment: .leading, spacing: 0) {
            header(display)
            GeometryReader { viewport in
                StudioHistoryScroll(rows: rows, row: \.row, paged: true, growth: growth,
                                    pageLimit: 60, spacing: 0, navigation: navigation,
                                    position: workspace.readingPositions.position(generation: workspace.generation,
                                        job: job.jobID, tab: nil)) { slice in
                    VStack(alignment: .leading, spacing: 0) {
                        if rows.isEmpty && loaded && failure == nil {
                            Text("아직 일지에 글이 없어요.").foregroundStyle(palette.cardSubtle)
                        }
                        entries(slice, height: viewport.size.height, status: display.status)
                        if let changes = workspace.changes, !changes.files.isEmpty || !changes.commits.isEmpty {
                            StudioFlightChanges(changes: changes)
                        }
                    }
                    .coordinateSpace(name: "flight-content")
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var growth: String {
        guard let last = rows.last else { return "" }
        return "\(rows.count)|\(last.row.signature)|\(last.group.last?.id ?? last.id)"
    }

    private func entries(_ slice: ArraySlice<StudioFlightEntry>, height: CGFloat, status: StudioFlightStatus) -> some View {
        let waiting = StudioFlightEntry.waitingIDs(in: slice, requests: status.action == .questions ? job.questions : [])
        return ForEach(slice) { entry in
            StudioFlightRow(entry: entry, latest: entry.id == rows.last?.id, waiting: waiting.contains(entry.id),
                            workspace: workspace, job: job, report: status.report,
                            viewportHeight: height, expanded: workspace.flightDisclosure.binding(entry.id))
        }
    }

    private func header(_ display: StudioFlightDisplay) -> some View {
        let status = display.status
        let nowColor = color(for: status)
        return VStack(alignment: .leading, spacing: 9) {
            action(status.action).font(.callout).foregroundStyle(palette.cardSubtle)
            HStack(spacing: 6) {
                Circle().fill(nowColor).frame(width: 7, height: 7).accessibilityHidden(true)
                Text("지금").foregroundStyle(nowColor)
                Text(verbatim: status.now).lineLimit(status.held ? 2 : 1).help(status.now)
            }
            .font(.callout.bold()).accessibilityElement(children: .combine)
            .accessibilityIdentifier("studio.flow.status")
            if let note = job.flowNote, !note.isEmpty {
                Text(verbatim: note).font(.caption).lineLimit(1).help(note)
                    .accessibilityIdentifier("studio.flow.note")
            }
            StudioModelEvidenceView(evidence: workspace.currentModelEvidence)
            HStack(spacing: 3) {
                ForEach(DevStage.allCases.indices, id: \.self) { index in
                    let step = DevStage.allCases[index]
                    let current = display.steps[index] == .now
                    let done = display.steps[index] == .done
                    let unknown = display.steps[index] == .unknown
                    let name = DevPassPresentation.stageName(step)
                    if index > 0 {
                        let connected = (done || current) && display.steps[index - 1] == .done
                        Rectangle().fill(connected ? palette.ok : palette.cardBorder).frame(height: 1)
                    }
                    Text((done ? "✓ " : "") + name)
                        .font(current ? .caption.bold() : .caption)
                        .foregroundStyle(current ? nowColor : done ? palette.ok : palette.cardSubtle)
                        .underline(current).fixedSize()
                        .overlay(alignment: .bottom) {
                            if unknown {
                                FlightUnknownLine().stroke(palette.cardSubtle, style: FlightUnknownLine.dash)
                                    .frame(height: 2).offset(y: 2)
                            }
                        }
                        .accessibilityLabel(display.stepLabel(index))
                        .help(display.stepLabel(index))
                }
            }
            HStack {
                Text("비행 일지").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                if navigation.away {
                    Button("최근으로", systemImage: "arrow.down") { navigation.target = .latest }
                        .accessibilityIdentifier("studio.flight.latest")
                }
            }.frame(minHeight: 24)
        }
        .padding(14)
    }

    private func color(for status: StudioFlightStatus) -> Color {
        guard let board = status.board else { return palette.cardSubtle }
        return DevPassPresentation.tint(board, isDark: palette.isDark)
    }

    @ViewBuilder private func action(_ action: StudioFlightStatus.Action) -> some View {
        switch action {
        case .unavailable:
            if let failure {
                StudioFlightReadFailure(workspace: workspace, message: failure, showingHistory: !rows.isEmpty)
            } else {
                Text("내가 할 일을 확인하고 있어요")
            }
        case .checking:
            Text("할 일을 새로 확인하는 중이에요").foregroundStyle(palette.accent)
        case .none:
            Label("내가 할 일은 없어요", systemImage: "checkmark")
        case .questions:
            let questions = job.questions.filter { $0.kind == "question" }.count
            let label = questions == 0 ? "허락 여부를 골라주세요" :
                questions == job.questions.count ? "질문에 답해주세요" : "질문과 허락 요청을 확인해주세요"
            Label("입력창 위 카드에서 " + label, systemImage: "arrow.down.circle.fill")
                .foregroundStyle(palette.accent)
        case .tab(let tab):
            Button { Task { await workspace.selectTab(tab.id) } } label: {
                Text(verbatim: "\(tab.title) · 대기 카드 \(tab.pending)개 보기").lineLimit(1).truncationMode(.middle)
            }
        case .decision(let attention):
            let title = StudioLeadNames.attention(attention) ?? "확인 필요"
            switch StudioFlightAction.route(attention: attention, items: workspace.timeline) {
            case .card(let id):
                Button(title + " · 카드 보기") {
                    navigation.target = .row(id)
                }
            case .push: Text("푸시 승인 대기 · 위쪽 Push에서 확인하세요")
            case .missing:
                Button(title + " · 카드 다시 읽기") { Task { await workspace.refreshStatus() } }
            case nil: EmptyView()
            }
        }
    }
}

private struct StudioFlightChanges: View {
    let changes: StudioDevChanges
    var body: some View {
        Divider()
        DisclosureGroup("변경 파일 \(changes.files.count)개 · 커밋 \(changes.commits.count)개") {
            Text(verbatim: (changes.files + changes.commits).joined(separator: "\n"))
                .font(.caption.monospaced()).textSelection(.enabled)
        }.padding(.vertical, 8)
    }
}

private struct StudioFlightRow: View {
    let entry: StudioFlightEntry
    let latest: Bool
    let waiting: Bool
    let workspace: StudioWorkspaceModel
    let job: StudioDevJob
    @Environment(\.palette) private var palette
    let report: StudioReportContext
    let viewportHeight: CGFloat
    @Binding var expanded: Bool
    @Local private var top: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if entry.startsDay, let date = entry.date {
                Text(date, format: .dateTime.year().month().day())
                    .font(.caption.bold()).foregroundStyle(palette.cardSubtle)
                    .padding(.bottom, 10).accessibilityAddTraits(.isHeader)
            }
            if let notice = entry.notice {
                notices(notice)
            } else {
                messageRow
            }
        }
        .background {
            switch entry.row {
            case .lead, .fromLead, .fromPaseoApp: EmptyView()
            default: StudioHistoryMarker(id: entry.id)
            }
        }
        .background {
            if latest {
                GeometryReader { area in
                    Color.clear.onChange(of: area.frame(in: .named("flight-content")).minY, initial: true) {
                        _, value in top = value
                    }
                }
            }
        }
    }

    private var messageRow: some View {
        let marker = waiting ? palette.accent : palette.ok
        let marked = latest || waiting
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 9) {
                Group {
                    if let date = entry.date {
                        Text(date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute())
                    } else { Color.clear.frame(height: 1) }
                }
                .font(.caption.monospacedDigit()).foregroundStyle(palette.cardSubtle)
                .frame(width: 44)
                Rectangle().fill(latest ? Color.clear : palette.cardBorder)
                    .frame(width: 1).padding(.top, 7)
                    .overlay(alignment: .top) {
                        Circle().fill(marked ? marker : palette.cardBackground)
                            .overlay(Circle().stroke(marked ? marker : palette.cardSubtle))
                            .frame(width: 8, height: 8).padding(.top, 4)
                    }.accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(verbatim: entry.label).font(.callout.bold())
                        if marked {
                            Text(waiting ? "답 기다림" : "최근").font(.caption.bold()).foregroundStyle(marker)
                        }
                    }.accessibilityElement(children: .combine)
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 16)
            }.fixedSize(horizontal: false, vertical: true)
            // 카드는 시간 열까지 전부 쓴다.
            if case .card = entry.row { original.padding(.bottom, 14) }
        }
    }

    private func time(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute())
    }

    private var groupTitle: String {
        let label = "자동 알림 \(entry.group.count)건"
        guard let start = entry.group.first?.date, let end = entry.group.last?.date else { return label }
        return label + " · " + time(start) + "~" + time(end)
    }

    @ViewBuilder private func notices(_ text: String) -> some View {
        if entry.group.isEmpty {
            noticeLine(text, date: entry.date, recent: latest)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Button { expanded.toggle() } label: {
                    Label(groupTitle, systemImage: expanded ? "chevron.down" : "chevron.right")
                        .font(.callout).foregroundStyle(latest ? palette.cardInk : palette.cardSubtle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(groupTitle + (expanded ? " 접기" : " 펼치기"))
                if expanded {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(entry.group) { note in
                            noticeLine(note.text, date: note.date, recent: latest && note.id == entry.group.last?.id)
                        }
                    }
                }
            }.padding(.bottom, 12)
        }
    }

    private func noticeLine(_ text: String, date: Date?, recent: Bool) -> some View {
        HStack(spacing: 9) {
            Text(date.map(time) ?? "").font(.caption.monospacedDigit()).frame(width: 44)
            Circle().fill(recent ? palette.ok : palette.cardBorder).frame(width: 7, height: 7)
            Text(verbatim: text).font(.callout).lineLimit(1).help(text).textSelection(.enabled)
        }
        .foregroundStyle(palette.cardSubtle)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: (recent ? "최근 " : "") + "자동 알림 " + (date.map(time) ?? "") + " " + text))
        .padding(.bottom, 10)
    }

    @ViewBuilder private var original: some View {
        if case .card(_, let card) = entry.row, card.kind == "report" {
            StudioReportCard(report: StudioFlowReport(data: card.data), context: report)
        } else {
            StudioPaseoRows(workspace: workspace, job: job, rows: [entry.row]).nestedHistoryContent()
        }
    }

    @ViewBuilder private var content: some View {
        switch entry.row {
        case .lead(_, _, let text), .fromLead(_, let text), .fromPaseoApp(_, let text):
            message(text)
        case .card: EmptyView()
        case .tools(_, let lines):
            DisclosureGroup("호출 \(lines.count)개", isExpanded: $expanded) {
                original
            }
        default: original
        }
    }

    private func message(_ text: String) -> some View {
        let body = entry.displayText(text)
        let long = StudioFlightEntry.needsFold(body)
        let room = max(0, viewportHeight - top - 90)
        let lines = latest ? max(6, min(16, Int(room / 19))) : 6
        return VStack(alignment: .leading, spacing: 5) {
            if long && !expanded {
                Text(verbatim: StudioFlightEntry.preview(body, limit: lines * 30)).lineLimit(lines).textSelection(.enabled)
            } else {
                FormattedMessageText(source: body, style: MessageTextStyle(), onMention: { _ in }, onFlight: { _ in })
                    .background(StudioHistoryMarker(id: entry.id))
            }
            if long {
                Button(expanded ? "접기" : "전문 펼치기", systemImage: expanded ? "chevron.up" : "chevron.down") {
                    expanded.toggle()
                }
                    .buttonStyle(.bordered).controlSize(.small).font(.caption.bold())
                    // 접힌 본문은 폭에 따라 줄 수가 달라져도 같은 펼치기 단추를 기준으로 읽는다.
                    .background { if !expanded { StudioHistoryMarker(id: entry.id) } }
                    .accessibilityIdentifier("studio.flight.expand.\(entry.id)")
            }
        }
        .contextMenu {
            Button("복사") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        }
    }
}


/// 선택된 작업이 없을 때에도 목록 재조회를 제공한다. 실패 문구는 스크롤 영역 밖에 둔다.
struct StudioFlightReadFailure: View {
    let workspace: StudioWorkspaceModel
    let message: String
    var showingHistory = false

    var body: some View {
        HStack {
            Text(showingHistory ? message + " 이전 기록을 표시해요." : message)
                .fixedSize(horizontal: false, vertical: true)
            Button("다시 읽기") {
                Task {
                    if workspace.selectedJob == nil { await workspace.reload() }
                    else { await workspace.refreshStatus() }
                }
            }
            .fixedSize()
            .accessibilityIdentifier("studio.flight.retry")
        }
    }
}
