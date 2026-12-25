import SwiftUI

/// 점검 탭의 왼쪽.
struct ScheduleCheckView: View {
    let state: ScheduleCheckState
    let now: Date
    let canChange: Bool
    var text = ScheduleText()
    let send: ScheduleSend
    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                runner
                findings
                incidents
                recent
            }
            .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(palette.ink)
        .roomBox(radius: 14)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    // MARK: 예약 실행기

    @ViewBuilder private var runner: some View {
        ScheduleCheckHeader(title: "예약 실행기") { EmptyView() }
        let status = runnerStatus
        ScheduleCheckRow {
            ScheduleCheckText(title: status.title, detail: status.detail, ink: status.ink)
                .accessibilityIdentifier("schedule.check.runner")
            SchedulePill(title: state.runningOverdue ? "실행하는 중" : "밀린 예약 지금 실행", id: "schedule.check.overdue") { send(.runOverdue) }
                .disabled(!canChange || state.overdue == 0 || state.runningOverdue)
        }
        if !state.unreadable.isEmpty {
            ScheduleCheckRow {
                ScheduleCheckText(title: "예약을 읽지 못한 직원: \(state.unreadable.joined(separator: ", "))",
                                  detail: "이 직원의 예약은 아래 내용에 빠져 있어요.", ink: SkillBrowseColors.accentInk(palette))
                    .accessibilityIdentifier("schedule.check.unreadable")
            }
        }
        if state.moving > 0 {
            ScheduleCheckRow {
                ScheduleCheckText(title: "옮기는 중인 매일 예약 \(state.moving)개",
                                  detail: "옮길 때까지는 HEJO가 그대로 실행해요. 다 옮기면 목록에 나와요.")
                    .accessibilityIdentifier("schedule.check.moving")
            }
        }
    }

    private var runnerStatus: (title: String, detail: String, ink: Color) {
        // 끊긴 동안의 옛 신호로 정상이라고 말하지 않는다.
        guard canChange else { return ("상태를 알 수 없어요", "Hermes와 다시 연결되면 확인할 수 있어요.", palette.ink) }
        let overdue = "밀린 예약 \(state.overdue)개"
        switch state.runner {
        case .unknown:
            return ("상태를 알 수 없어요", "실행기의 신호를 아직 받지 못했어요. \(overdue)", palette.ink)
        case .alive(let seconds):
            return ("정상으로 돌고 있어요", "마지막 신호 \(ScheduleText.duration(Double(seconds))) 전. \(overdue)", palette.ok)
        case .stalled(let seconds):
            return ("실행기가 멈춘 것 같아요",
                    "마지막 신호 \(ScheduleText.duration(Double(seconds))) 전. Hermes 서버가 켜져 있는지 확인해 주세요. \(overdue)", palette.skillRed)
        }
    }

    // MARK: 예약 검사

    @ViewBuilder private var findings: some View {
        ScheduleCheckHeader(title: "예약 검사", count: state.findings.count) {
            SchedulePill(title: state.checking ? "검사하는 중" : "다시 검사", id: "schedule.check.recheck") { send(.recheck) }
                .disabled(!canChange || state.checking)
        }
        ForEach(state.findings) { finding in
            ScheduleCheckRow {
                ScheduleCheckText(title: finding.name, detail: finding.text)
                if let tab = finding.fix {
                    SchedulePill(title: "고치기", id: "schedule.check.finding.\(finding.id)") { send(.edit(finding.job, tab)) }
                        .disabled(!canChange)
                        .accessibilityLabel("\(finding.name) 고치기")
                } else {
                    SchedulePill(title: "보기", id: "schedule.check.finding.\(finding.id)") { send(.select(finding.job)) }
                        .accessibilityLabel("\(finding.name) 보기")
                }
            }
        }
        if state.findings.isEmpty {
            if state.checking {
                ScheduleCheckNote("예약을 검사하고 있어요")
            } else {
                ScheduleCheckNote(state.unreadable.isEmpty ? "고칠 것이 없어요" : "읽은 예약 가운데 고칠 것은 없어요", ink: palette.ok)
            }
        }
    }

    // MARK: 문제 기록

    @ViewBuilder private var incidents: some View {
        ScheduleCheckHeader(title: "문제 기록", count: state.incidents.count { $0.state != .closed }) { EmptyView() }
        if case .failed(let reason) = state.incidentsPhase {
            failure("문제 기록을 읽지 못했어요", reason, id: "schedule.check.incidents.retry")
        }
        ForEach(state.incidents) { incident($0) }
        if state.incidents.isEmpty {
            switch state.incidentsPhase {
            case .idle, .loading: ScheduleCheckNote("문제 기록을 읽고 있어요")
            case .ready: ScheduleCheckNote("남아 있는 문제가 없어요", ink: palette.ok)
            case .failed: EmptyView()
            }
        }
    }

    private func incident(_ row: ScheduleIncidentRow) -> some View {
        ScheduleCheckRow {
            when(row.lastSeen)
            ScheduleCheckText(title: row.name, detail: [row.kind, row.detail ?? ""].filter { !$0.isEmpty }.joined(separator: ", "),
                              more: row.state == .closed ? "같은 문제는 다시 알리지 않아요" : nil)
            Text(row.state.label)
                .foregroundStyle(row.state == .open || row.state == .alerted ? palette.skillRed : palette.dim)
                .frame(width: 92, alignment: .leading)
                .accessibilityIdentifier("schedule.check.state.\(row.id)")
            if row.state != .closed {
                SchedulePill(title: row.busy ? "바꾸는 중" : "확인함", id: "schedule.check.ack.\(row.id)") { send(.acknowledge(incident: row.id)) }
                    .disabled(!canChange || row.busy)
                    .help("같은 문제는 다시 알리지 않아요")
                    .accessibilityLabel("\(row.name) 문제 확인함")
            }
        }
    }

    // MARK: 최근 실행

    @ViewBuilder private var recent: some View {
        ScheduleCheckHeader(title: "최근 실행") {
            SchedulePill(title: state.onlyProblems ? "모두 보기" : "문제만 보기", id: "schedule.check.problems") {
                send(.showOnlyProblems(!state.onlyProblems))
            }
        }
        if case .failed(let reason) = state.recentPhase {
            failure("최근 실행을 읽지 못했어요", reason, id: "schedule.check.recent.retry")
        }
        ForEach(state.recent) { run($0) }
        if state.recent.isEmpty {
            switch state.recentPhase {
            case .idle, .loading: ScheduleCheckNote("최근 실행을 읽고 있어요")
            case .ready: ScheduleCheckNote(state.onlyProblems ? "문제가 있던 실행이 없어요" : "아직 실행한 적이 없어요")
            case .failed: EmptyView()
            }
        } else {
            HStack(spacing: 10) {
                if state.canLoadMore {
                    SchedulePill(title: state.recentPhase == .loading ? "불러오는 중" : "더 보기", id: "schedule.check.more") { send(.loadMoreRecent) }
                        .disabled(state.recentPhase == .loading)
                }
                Text("예약마다 최근 20건까지 보여요").font(.system(size: 12)).foregroundStyle(palette.dim)
            }
            .padding(.top, 10)
        }
    }

    private func run(_ row: ScheduleRecentRun) -> some View {
        ScheduleCheckRow {
            when(row.at)
            Button { send(.openRun(row.job, runID: row.runID)) } label: {
                Text(row.name).fontWeight(.semibold).underline().lineLimit(1).contentShape(Rectangle())
            }
            .buttonStyle(.hejo)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel([row.name, "\(text.relativeDay(row.at, now: now)) \(text.koreanClock(row.at))", row.mark.label].joined(separator: ", "))
            .accessibilityHint("실행 기록 보기")
            .accessibilityIdentifier("schedule.check.run.\(row.id)")
            ScheduleMarkLabel(mark: row.mark).frame(width: 104, alignment: .leading)
            Text(row.duration.map(ScheduleText.duration) ?? "").font(.system(size: 12)).foregroundStyle(palette.dim)
                .lineLimit(1).frame(width: 72, alignment: .leading)
        }
    }

    // MARK: 함께 쓰는 것

    private func when(_ date: Date?) -> some View {
        Text(date.map { "\(text.relativeDay($0, now: now)) \(Text(text.clock($0)).font(.mono(13)))" } ?? "")
            .foregroundStyle(palette.dim).lineLimit(1).frame(width: 112, alignment: .leading)
    }

    private func failure(_ title: String, _ reason: String, id: String) -> some View {
        ScheduleCheckRow {
            ScheduleCheckText(title: title, detail: reason, ink: palette.skillRed)
            SchedulePill(title: "다시 읽기", id: id) { send(.recheck) }.disabled(!canChange || state.checking)
        }
    }
}

extension ScheduleIncidentRow.State {
    var label: String {
        switch self {
        case .open: "새 문제"
        case .alerted: "알림 보냄"
        case .resolved: "저절로 해결됨"
        case .closed: "확인함"
        }
    }
}

/// 묶음 제목과 오른쪽 단추.
private struct ScheduleCheckHeader<Trailing: View>: View {
    let title: String
    var count: Int?
    @ViewBuilder let trailing: Trailing
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 14, weight: .semibold))
                if let count { Text("\(count)").font(.mono(12, .medium)).foregroundStyle(palette.dim) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(count.map { "\(title), \($0)개" } ?? title)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing
        }
        .frame(minHeight: 28)
        .padding(.top, 14).padding(.bottom, 8)
    }
}

/// 위에 가는 줄이 있는 한 줄.
private struct ScheduleCheckRow<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 12) { content }
            .padding(.horizontal, 2).padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(palette.line2).frame(height: 1) }
    }
}

private struct ScheduleCheckText: View {
    let title: String
    let detail: String
    var more: String?
    var ink: Color?
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).fontWeight(.semibold).foregroundStyle(ink ?? palette.ink)
            if !detail.isEmpty { Text(detail).font(.system(size: 12.5)).foregroundStyle(palette.dim) }
            if let more { Text(more).font(.system(size: 12.5)).foregroundStyle(palette.dim) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// 줄이 없을 때의 한마디.
private struct ScheduleCheckNote: View {
    let words: String
    var ink: Color?
    @Environment(\.palette) private var palette

    init(_ words: String, ink: Color? = nil) {
        self.words = words
        self.ink = ink
    }

    var body: some View {
        ScheduleCheckRow { Text(words).foregroundStyle(ink ?? palette.dim) }
    }
}
