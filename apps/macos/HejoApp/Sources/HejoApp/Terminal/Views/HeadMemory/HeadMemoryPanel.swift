// 관제 기록부(헤드 기억 화면). 시안 head-agent-ui-v4 ③: 머리(TWR·보기 전환·설명·미리 보기·다시 만들기), 상태 띠,
// 3단(거르기 / 검색·목록 / 상세), 아래 띠(이번 앱 실행의 정리 시간 기록·되돌리기). 제목은 설정 탭의 틀이 그린다.
import HejoCore
import SwiftUI

/// 관제 기록부. 설정 > 업무 관리 > 관제 기록부 탭(`HeadMemoryTabView`) 안에 놓인다. 닫기는 설정을 닫는 것이다.
struct HeadMemoryPanel: View {
    let terminal: TerminalModel
    @Environment(\.palette) private var palette
    @Local private var model: HeadMemoryModel?
    enum Page { case hejo, claude, learning }
    /// 기록부 대신 보이는 안내.
    enum Guide { case disconnected, unassigned }
    @Local private var page = Page.hejo
    @Local private var showingRecall = false
    @Local private var deleting: Memory?
    @Local private var reverting: HeadConsolidationLog.Run?

    init(terminal: TerminalModel) {
        self.terminal = terminal
    }

    private var serverKey: String { terminal.pluginClient?.memoryServerKey ?? "" }
    private var currentHead: Head? { model?.head ?? terminal.head }
    private var unassigned: Bool { currentHead.map { !$0.isAssigned } ?? false }
    private var connected: Bool { terminal.phase.isConnected && terminal.pluginClient != nil }

    /// 연결이 끊겨도 설정은 남으므로 모든 보기에서 연결을 먼저 본다. 헤드 미지정 안내는 HEJO 기억 보기에만 쓴다(나머지 보기는 스스로 안내한다).
    static func guide(connected: Bool, unassigned: Bool, page: Page) -> Guide? {
        if !connected { return .disconnected }
        return unassigned && page == .hejo ? .unassigned : nil
    }

    /// 세 단의 폭(단 사이 선 1pt 둘 제외). 폭이 모자라면 가운데 목록이 줄어든다.
    static func columnWidths(total: CGFloat) -> (filter: CGFloat, list: CGFloat, detail: CGFloat) {
        let filter: CGFloat = total < 820 ? 150 : 190
        let detail = min(400, max(300, total * 0.38))
        return (filter, max(0, total - filter - detail - 2), detail)
    }

    /// 설정 탭 안에서 기록부 둘레의 좌우 여백.
    static let sideInset: CGFloat = 16

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(palette.line2).frame(height: 1)
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .roomBox(radius: 16)
        .overlay { if page == .hejo { previewOverlay } }
        .padding(.horizontal, Self.sideInset)
        .padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(palette.ink)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("headMemory.panel")
        .task(id: serverKey) {
            guard let client = terminal.pluginClient else {
                model = nil
                return
            }
            let fresh = HeadMemoryModel(service: client, head: terminal.head)
            fresh.onHeadChanged = { [terminal] in Task { await terminal.refreshHead() } }
            model = fresh
            await fresh.start()
        }
        // 설정에서 헤드를 바꾸고 돌아오면 다시 읽는다.
        .onChange(of: terminal.head?.profile) { _, profile in
            guard let model, model.head?.profile != profile else { return }
            Task { await model.start() }
        }
        .alert(
            "이 기억을 지울까요?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { memory in
            Button("지우기", role: .destructive) {
                guard let model else { return }
                Task { await model.delete(memory.id) }
            }
            Button("취소", role: .cancel) {}
        } message: { memory in
            Text("'\(memory.line)'\n지운 기억은 다시 만들어지지 않아요.")
        }
        .alert(
            "정리 시간 실행을 되돌릴까요?",
            isPresented: Binding(get: { reverting != nil }, set: { if !$0 { reverting = nil } }),
            presenting: reverting
        ) { run in
            Button("되돌리기", role: .destructive) {
                guard let model else { return }
                Task { await model.revert(run.runID) }
            }
            Button("취소", role: .cancel) {}
        } message: { run in
            Text("\(HeadMemoryText.time(run.ranAt)) 실행(\(HeadMemoryText.countsLine(run.counts)))으로 바뀐 항목을 그 전으로 돌려요.")
        }
    }

    // MARK: 머리

    private var subtitle: String {
        switch page {
        case .hejo: "헤드가 대화에서 정리한 기억 · 원본은 대화, 언제든 다시 만들 수 있어요"
        case .claude: showingRecall ? "승인한 대화 · 원본은 유지됩니다" : "읽기 전용 · Claude에서 고칠 수 있어요"
        case .learning: "기억 활용 · 답 평가 · 익힌 요령"
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            FlapTiles(cells: Array("TWR"), ink: TerminalPalette.boardAmber, size: CGSize(width: 14, height: 22), fontSize: 12)
            Picker("관제 기록부 보기", selection: $page) {
                Text("HEJO").tag(Page.hejo)
                Text("클로드").tag(Page.claude)
                Text("활용과 평가").tag(Page.learning)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
            .accessibilityIdentifier("headMemory.source")
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(palette.dim)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(-1)
            Spacer(minLength: 8)
            if let model, connected, !unassigned, page == .hejo {
                Button { Task { await model.previewConsolidation() } } label: {
                    HeadMemoryButtonLabel(title: "정리 시간 미리 보기")
                }
                .buttonStyle(.hejo)
                .disabled(model.busy)
                .accessibilityIdentifier("headMemory.preview")
                rebuildMenu(model)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func rebuildMenu(_ model: HeadMemoryModel) -> some View {
        Menu {
            Button("전체 다시 만들기") { Task { await model.rebuild(.all) } }
            Button("구버전 항목만 다시 만들기") { Task { await model.rebuild(.outdated) } }
            if let topicID = model.rebuildTopicID {
                Button("고른 기억의 주제 다시 만들기") { Task { await model.rebuild(.topic(topicID)) } }
            } else {
                Button("고른 기억의 주제 다시 만들기") {}.disabled(true)
            }
            Divider()
            Text("내가 확인한 기억은 그대로 남아요")
        } label: {
            Text("다시 만들기").font(.system(size: 12))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(palette.ink.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(palette.line, lineWidth: 1))
        .disabled(model.busy)
        .accessibilityIdentifier("headMemory.rebuild")
    }

    // MARK: 본문

    @ViewBuilder private var content: some View {
        let guide = Self.guide(connected: connected, unassigned: unassigned, page: page)
        if guide == .disconnected {
            placeholder(
                icon: "bolt.horizontal.circle", title: "Hermes에 연결한 뒤 볼 수 있어요",
                detail: "연결되면 헤드가 정리한 기억을 여기서 찾고 고칠 수 있어요.", id: "headMemory.disconnected")
        } else if page == .learning, let client = terminal.pluginClient {
            HeadLearningPanel(service: client, unassigned: unassigned, members: StaffNames.knownMembers(terminal))
                .id(serverKey)
                .id(terminal.head?.profile)
        } else if page == .claude, let client = terminal.pluginClient {
            Picker("클로드 자료", selection: $showingRecall) {
                Text("기억 폴더").tag(false)
                Text("승인한 대화 · Paseo 포함").tag(true)
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .padding(.top, 12)
            if showingRecall {
                ScrollView {
                    RecallView(call: client.recall) { terminal.navigation.openSettings(.controlRoom) }
                        .padding(18)
                }
                .id(serverKey)
            } else {
                ClaudeMemoryView(service: client) { terminal.navigation.openSettings(.controlRoom) }
                    .id(serverKey)
            }
        } else if guide == .unassigned {
            unassignedView
        } else if let model {
            statusBand(model)
            messages(model)
            columns(model)
            Rectangle().fill(palette.line2).frame(height: 1)
            runsBand(model)
        } else {
            Spacer()
        }
    }

    private var unassignedView: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 28))
                .foregroundStyle(palette.dim)
            Text("헤드가 지정되지 않았어요").font(.system(size: 15, weight: .semibold))
            Text("설정 > 관제실에서 헤드를 지정하면 HEJO 대화의 요약·결정·남은 일이 여기에 쌓여요.")
                .font(.system(size: 12))
                .foregroundStyle(palette.dim)
                .multilineTextAlignment(.center)
            Button { terminal.navigation.openSettings(.controlRoom) } label: {
                HeadMemoryButtonLabel(title: "관제실 설정 열기", prominent: true)
            }
            .buttonStyle(.hejo)
            .accessibilityIdentifier("headMemory.openSettings")
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("headMemory.unassigned")
    }

    private func placeholder(icon: String, title: String, detail: String, id: String) -> some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: icon).font(.system(size: 28)).foregroundStyle(palette.dim)
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(detail).font(.system(size: 12)).foregroundStyle(palette.dim)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id)
    }

    // MARK: 상태 띠

    private func statusBand(_ model: HeadMemoryModel) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if let head = currentHead {
                    let memory = head.memory
                    HeadMemoryStatChip(
                        label: "정리", value: HeadMemoryText.health(memory),
                        dot: memory.paused || memory.failed > 0 ? TerminalPalette.error : memory.queued > 0 ? palette.accent : palette.ok)
                    HeadMemoryStatChip(label: "대기", value: "\(memory.queued)")
                    HeadMemoryStatChip(label: "실패", value: "\(memory.failed)")
                    HeadMemoryStatChip(label: "마지막 자동 정리", value: HeadMemoryText.time(memory.lastSummaryAt))
                    HeadMemoryStatChip(label: "마지막 정리 시간", value: HeadMemoryText.time(memory.lastConsolidatedAt))
                    HeadMemoryStatChip(label: "정리 방식 세대", value: "\(memory.gen)")
                    HeadMemoryStatChip(label: "정리 담당", value: head.memoryProfile.isEmpty ? ControlRoomSettingsText.automaticMemory : head.memoryProfile)
                    if memory.paused {
                        HeadMemoryStatChip(label: "일시 정지", value: HeadMemoryText.pauseReason(memory.pauseReason), warning: true)
                    }
                }
                if let job = model.lastJob {
                    HeadMemoryStatChip(label: "다시 만들기", value: HeadMemoryText.jobState(job.state))
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        }
        .overlay(alignment: .bottom) { Rectangle().fill(palette.line2).frame(height: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("headMemory.statusBand")
    }

    @ViewBuilder private func messages(_ model: HeadMemoryModel) -> some View {
        if let error = model.error {
            HeadMemoryMessage(text: error, isError: true) { model.error = nil }
                .accessibilityIdentifier("headMemory.error")
        } else if let notice = model.notice {
            HeadMemoryMessage(text: notice, isError: false) { model.notice = nil }
                .accessibilityIdentifier("headMemory.notice")
        }
    }

    // MARK: 3단

    private func columns(_ model: HeadMemoryModel) -> some View {
        GeometryReader { proxy in
            let widths = Self.columnWidths(total: proxy.size.width)
            HStack(spacing: 0) {
                HeadMemoryFilterColumn(model: model)
                    .frame(width: widths.filter)
                Rectangle().fill(palette.line2).frame(width: 1)
                HeadMemoryListColumn(model: model, projectName: projectName)
                    .frame(maxWidth: .infinity)
                Rectangle().fill(palette.line2).frame(width: 1)
                HeadMemoryDetailColumn(
                    model: model, projectName: projectName, openTopic: openTopic,
                    requestDelete: { deleting = $0 })
                    .frame(width: widths.detail)
            }
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: 아래 띠

    private func runsBand(_ model: HeadMemoryModel) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                Text("정리 시간 기록").font(.mono(10, .medium)).tracking(1.4).foregroundStyle(palette.dim)
                if model.runs.isEmpty {
                    Text("이번 앱 실행에서 돌린 정리 시간이 없어요. 미리 보기에서 실행하면 여기 남고 되돌릴 수 있어요.")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.dim)
                }
                ForEach(model.runs) { run in
                    runChip(run, busy: model.busy)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("headMemory.runs")
    }

    private func runChip(_ run: HeadConsolidationLog.Run, busy: Bool) -> some View {
        HStack(spacing: 10) {
            Text(HeadMemoryText.time(run.ranAt)).font(.mono(12))
            Text(HeadMemoryText.countsLine(run.counts)).font(.system(size: 11)).foregroundStyle(palette.dim)
            switch run.state {
            case .done:
                Button { reverting = run } label: { HeadMemoryButtonLabel(title: "되돌리기") }
                    .buttonStyle(.hejo)
                    .disabled(busy)
                    .accessibilityIdentifier("headMemory.revert.\(run.runID)")
            case .reverted(let count):
                Text("되돌림 \(count)").font(.system(size: 11)).foregroundStyle(palette.dim)
            case .expired:
                Text("되돌릴 수 없음").font(.system(size: 11)).foregroundStyle(palette.dim)
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, run.state == .done ? 2 : 12)
        .frame(height: 32)
        .overlay(Capsule().strokeBorder(palette.line2, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("headMemory.run.\(run.runID)")
    }

    // MARK: 미리 보기

    @ViewBuilder private var previewOverlay: some View {
        if let model, let report = model.preview {
            ZStack {
                Color.black.opacity(0.35)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .onTapGesture { model.dismissPreview() }
                HeadMemoryPreviewCard(report: report, busy: model.busy) {
                    model.dismissPreview()
                } run: {
                    Task { await model.runConsolidation() }
                }
                .frame(maxWidth: 560, maxHeight: 460)
                .padding(24)
            }
        }
    }

    // MARK: 이동·이름

    /// 출처 주제로 간다. 이동 분기는 `TerminalModel.openTopic(id:)` 한 곳이 맡는다(관제실 주제면 관제실, 아니면 그 프로젝트의 주제).
    private func openTopic(_ topicID: String) {
        Task { await terminal.openTopic(id: topicID, failure: "출처 대화를 열지 못했어요") }
    }

    private func projectName(_ id: String?) -> String? {
        guard let id else { return nil }
        if id == terminal.headProject?.id || id == terminal.head?.projectID { return "관제실" }
        if let finance = terminal.financeProject, finance.id == id { return finance.name }
        return terminal.projects.items.first { $0.id == id }?.name
    }
}

// MARK: 작은 조각

/// 시안 `.btn` 모양의 버튼 글자(테두리·옅은 바탕). `prominent`는 호박색 바탕, `destructive`는 빨간 글자.
struct HeadMemoryButtonLabel: View {
    @Environment(\.palette) private var palette
    let title: String
    var systemImage: String?
    var prominent = false
    var destructive = false

    var body: some View {
        HStack(spacing: 6) {
            if let systemImage { Image(systemName: systemImage).font(.system(size: 10, weight: .semibold)) }
            Text(title)
        }
        .font(.system(size: 12, weight: prominent ? .semibold : .regular))
        .foregroundStyle(prominent ? TerminalPalette.amberInk : destructive ? TerminalPalette.error : palette.ink)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(prominent ? palette.accent : palette.ink.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(prominent ? Color.clear : palette.line, lineWidth: 1))
        .lineLimit(1)
        .fixedSize()
    }
}

/// 상태 띠의 칸 하나(`이름 값`).
struct HeadMemoryStatChip: View {
    @Environment(\.palette) private var palette
    let label: String
    let value: String
    var dot: Color?
    var warning = false

    var body: some View {
        HStack(spacing: 5) {
            if let dot { Circle().fill(dot).frame(width: 6, height: 6) }
            Text(label).foregroundStyle(palette.dim)
            Text(value).font(.mono(12, .semibold)).foregroundStyle(warning ? palette.accent : palette.ink)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 10)
        .frame(height: 24)
        .overlay(Capsule().strokeBorder(warning ? palette.accent.opacity(0.5) : palette.line2, lineWidth: 1))
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// 오류·알림 한 줄(닫기 단추).
struct HeadMemoryMessage: View {
    @Environment(\.palette) private var palette
    let text: String
    let isError: Bool
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
            Text(text).frame(maxWidth: .infinity, alignment: .leading)
            Button(action: dismiss) { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }
                .buttonStyle(.hejo)
                .accessibilityLabel("안내 닫기")
        }
        .font(.system(size: 12))
        .foregroundStyle(isError ? TerminalPalette.error : palette.ok)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background((isError ? TerminalPalette.error : palette.ok).opacity(0.08))
        .accessibilityElement(children: .contain)
    }
}

/// 정리 시간 미리 보기 결과(아무것도 바뀌지 않은 보고)와 [지금 실행].
struct HeadMemoryPreviewCard: View {
    @Environment(\.palette) private var palette
    let report: ConsolidationReport
    let busy: Bool
    let close: () -> Void
    let run: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("정리 시간 미리 보기").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(.hejo)
                    .accessibilityLabel("미리 보기 닫기")
                    .accessibilityIdentifier("headMemory.previewClose")
            }
            Text(report.changes.isEmpty
                 ? "지금 정리 시간을 돌려도 바뀔 항목이 없어요. 아직 아무것도 바뀌지 않았어요."
                 : "아직 아무것도 바뀌지 않았어요. 지금 실행하면 아래 \(report.changes.count)건이 바뀌어요(\(HeadMemoryText.countsLine(HeadMemoryText.actionCounts(report.changes)))).")
                .font(.system(size: 12))
                .foregroundStyle(palette.dim)
                .fixedSize(horizontal: false, vertical: true)
            if !report.changes.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(report.changes.enumerated()), id: \.offset) { _, change in
                            HStack(spacing: 8) {
                                Text(HeadMemoryText.action(change.action))
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(palette.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                                HeadMemoryKindTag(kind: change.kind)
                                Text(change.line).font(.system(size: 12.5)).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
            }
            HStack {
                Text("실행한 정리 시간은 아래 띠에서 되돌릴 수 있어요. 내가 확인한 기억은 바뀌지 않아요.")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.dim)
                Spacer()
                // 이 카드는 시트가 아니라 화면 안 겹침이다. ESC는 이 버튼으로 카드만 닫고 설정은 남긴다.
                Button(action: close) { HeadMemoryButtonLabel(title: "닫기") }.buttonStyle(.hejo)
                    .keyboardShortcut(.cancelAction)
                Button(action: run) { HeadMemoryButtonLabel(title: "지금 실행", prominent: true) }
                    .buttonStyle(.hejo)
                    .disabled(busy)
                    .accessibilityIdentifier("headMemory.previewRun")
            }
        }
        .padding(18)
        .background(palette.background, in: RoundedRectangle(cornerRadius: 14))
        .roomBox(radius: 14)
        .shadow(color: .black.opacity(0.3), radius: 18, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("headMemory.previewCard")
    }
}
