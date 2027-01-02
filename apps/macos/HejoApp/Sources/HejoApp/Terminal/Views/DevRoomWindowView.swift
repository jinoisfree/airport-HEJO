import HejoCore
import SwiftUI

/// 헤드 채팅 앞면의 개발실 창: 크기 상수, 그릴 행 고르기, 띠 문구.
enum DevRoomWindow {
    static let bodyHeight: CGFloat = 196
    static let maxWidth: CGFloat = 408
    static let scale: CGFloat = 0.6
    static let rowLimit = 20

    static let help = "눌러서 개발 화면으로 뒤집기"
    static let loadingText = "개발팀장 작업 기록을 불러오는 중이에요."
    static let failedText = "개발팀장 작업 기록을 불러오지 못했어요."
    static let unavailableText = "이 주제의 개발팀장 연결을 확인할 수 없어요."
    static let emptyText = "아직 표시할 진행 기록이 없어요."
    static let unknownHold = "개발이 멈췄습니다. 개발 화면에서 확인하세요."

    /// 멈춤 사유 문장. 서버의 표(`headlink.HOLD_TEXT`)와 글자까지 같다.
    static let holdText: [String: String] = [
        "base_dirty": "작업 사본이 원격 main보다 뒤처졌는데 정리되지 않은 변경이 있습니다.",
        "base_diverged": "작업 사본이 원격 main과 갈라졌습니다.",
        "base_busy": "작업 사본이 원격 main보다 뒤처졌는데 다른 개발이 쓰는 중입니다.",
        "base_branch": "작업 사본이 다른 브랜치에 있어 원격 main에 맞출 수 없습니다.",
        "base_unreachable": "원격 main을 읽지 못했습니다.",
        "base_failed": "작업 사본을 원격 main에 맞추지 못했습니다.",
        "not_ready": "개발팀장과의 연결이 준비되지 않았습니다.",
        "order_failed": "개발 세션을 열지 못했습니다.",
    ]

    /// 창 아래 띠의 문장. 결정 대기가 멈춤보다 먼저이고, 둘 다 없으면 `nil`이다.
    static func notice(for link: DevLink) -> String? {
        if let attention = link.attention {
            switch attention {
            case .start: return "개발 시작 방식 선택이 필요합니다"
            case .question: return "질문에 답이 필요합니다"
            case .review: return "검토 선택이 필요합니다"
            case .push: return "푸시 승인이 필요합니다"
            case .other: return "결정이 필요합니다"
            }
        }
        if let hold = link.hold { return holdText[hold] ?? unknownHold }
        return link.status == .delayed ? unknownHold : nil
    }

    static func leadTitle(_ name: String) -> String {
        name.isEmpty || name == "개발팀장" ? "개발팀장" : "개발팀장 \(name)"
    }

    /// 버튼 하나로 읽히는 이름.
    static func accessibilityLabel(for link: DevLink) -> String {
        "개발 화면으로 뒤집기, \(link.flight) \(link.title)"
    }

    /// 기록에서 창에 그릴 최근 행(오래된 것부터). 주 탭이 아닌 탭은 뒷면처럼 흐름 카드 없이 그린다.
    static func recentRows(_ timeline: [StudioDevTimelineItem], otherTab: Bool = false) -> [StudioChatRow] {
        let rows = otherTab
            ? StudioWorkspaceModel.paseoRows(timeline).filter { if case .card = $0 { false } else { true } }
            : StudioWorkspaceModel.leadRows(timeline)
        return Array(rows.suffix(rowLimit))
    }

    /// 모델이 지금 들고 있는 이 작업의 최근 행. 다른 작업을 고른 상태면 비어 있다.
    /// 뒷면에서 다른 탭을 고르면 모델은 그 탭만 갱신하므로, 창도 뒷면과 같은 탭을 보인다.
    @MainActor static func rows(in workspace: StudioWorkspaceModel, for link: DevLink) -> [StudioChatRow] {
        guard workspace.visible, HubPairedMonitor.matchingJob(link: link, workspace: workspace) != nil else { return [] }
        let other = workspace.otherTab != nil
        return recentRows(other ? workspace.visibleTabTimeline : workspace.timeline, otherTab: other)
    }

    /// 그릴 행이 없을 때의 한 줄 글.
    @MainActor static func placeholder(in workspace: StudioWorkspaceModel, for link: DevLink) -> String {
        if workspace.statusError != nil || workspace.listError != nil { return failedText }
        guard workspace.visible, workspace.selectedJob?.jobID == link.jobID else { return loadingText }
        guard HubPairedMonitor.matchingJob(link: link, workspace: workspace) != nil else { return unavailableText }
        // `changes`와 `tabTimelineID`는 상태 응답을 한 번 받은 뒤에만 값이 있다.
        return workspace.hasReadTimeline ? emptyText : loadingText
    }
}

/// 짝인 개발 작업의 채팅을 작게 보여 주는 창. 어디를 눌러도 `onOpen` 하나만 불린다.
/// 갱신은 `workspace`를 가진 쪽이 돌리고, 이 뷰는 그 상태를 그리기만 한다.
struct DevRoomWindowView: View {
    private let link: DevLink
    private let leadName: String
    private let workspace: StudioWorkspaceModel
    private let onOpen: () -> Void
    @Environment(\.palette) private var palette

    init(link: DevLink, leadName: String, workspace: StudioWorkspaceModel, onOpen: @escaping () -> Void) {
        self.link = link
        self.leadName = leadName
        self.workspace = workspace
        self.onOpen = onOpen
    }

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            separator(palette.agentBubbleBorder)
            record
            if let notice = DevRoomWindow.notice(for: link) { strip(notice) }
        }
        .allowsHitTesting(false)
        .frame(maxWidth: DevRoomWindow.maxWidth)
        .background(palette.agentBubble)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.agentBubbleBorder))
        // 버튼은 내용의 부모가 아니라 맨 위의 형제다. 안쪽 카드의 버튼과 겹쳐도 누르기는 여기서 끝난다.
        .overlay {
            Button(action: onOpen) {
                Color.clear.contentShape(RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .disabled(workspace.selectedID == link.jobID && HubPairedMonitor.matchingJob(link: link, workspace: workspace) == nil)
            .help(DevRoomWindow.help)
            .accessibilityLabel(Text(verbatim: DevRoomWindow.accessibilityLabel(for: link)))
            .accessibilityIdentifier("chat.devRoomWindow")
        }
        .padding(.bottom, 4)
    }

    // MARK: 제목 줄

    private var titleBar: some View {
        HStack(spacing: 7) {
            Circle().fill(statusColor)
                .frame(width: 6, height: 6)
                .background {
                    if link.status != .departed {
                        Circle().fill(statusColor.opacity(0.15)).frame(width: 12, height: 12)
                    }
                }
            Text(verbatim: "\(DevRoomWindow.leadTitle(leadName)) · \(link.flight) \(link.title)")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(palette.cardInk)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            Text(verbatim: "⇄ DEV")
                .font(.mono(10, .semibold)).kerning(0.6)
                .foregroundStyle(palette.cardSubtle)
                .fixedSize()
        }
        .lineLimit(1)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .accessibilityHidden(true)                          // 버튼 이름이 같은 내용을 읽는다
    }

    private var statusColor: Color {
        switch link.status {
        case .paging: TerminalPalette.boardAmber
        case .boarding: TerminalPalette.boardGreen
        case .departed: TerminalPalette.boardBlue
        case .delayed: TerminalPalette.error
        }
    }

    // MARK: 본문

    private var record: some View {
        let rows = DevRoomWindow.rows(in: workspace, for: link)
        return GeometryReader { area in
            if let job = workspace.selectedJob, !rows.isEmpty {
                // scaleEffect는 배치 크기를 바꾸지 않는다. 줄인 뒤 창 너비가 되도록 1/scale배 너비로 배치하고,
                // 왼쪽 아래를 기준으로 줄인 다음 같은 모서리에 맞춘다(넘치는 위쪽은 아래에서 잘린다).
                VStack(alignment: .leading, spacing: 8) {
                    StudioPaseoRows(workspace: workspace, job: job, rows: rows)
                }
                .padding(.horizontal, 20).padding(.vertical, 12)
                .frame(width: area.size.width / DevRoomWindow.scale, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .scaleEffect(DevRoomWindow.scale, anchor: .bottomLeading)
                .frame(width: area.size.width, height: area.size.height, alignment: .bottomLeading)
            } else {
                Text(verbatim: DevRoomWindow.placeholder(in: workspace, for: link))
                    .font(.caption)
                    .foregroundStyle(palette.cardSubtle)
                    .lineLimit(1)
                    .frame(width: area.size.width, height: area.size.height)
            }
        }
        .frame(height: DevRoomWindow.bodyHeight)
        .foregroundStyle(palette.cardInk)
        .background(palette.cardBackground)
        .overlay(alignment: .top) {
            LinearGradient(colors: [palette.cardBackground, palette.cardBackground.opacity(0)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 28)
        }
        .clipped()
        // 누르기는 위에서 막고, 여기서는 글쇠 초점(Tab·스페이스)과 VoiceOver로 안쪽 버튼에 닿는 길을 막는다.
        .disabled(true)
        .accessibilityHidden(true)
    }

    // MARK: 띠

    private func strip(_ notice: String) -> some View {
        let tint = link.attention == nil ? TerminalPalette.error : palette.isDark ? TerminalPalette.boardAmber : palette.accent
        return VStack(spacing: 0) {
            separator(tint.opacity(0.3))
            HStack(spacing: 6) {
                Text(verbatim: "●")
                Text(verbatim: notice).truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .font(.system(size: 11.5, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(tint)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(tint.opacity(0.1))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: notice))
        .accessibilityIdentifier("chat.devRoomWindow.notice")
    }

    private func separator(_ color: Color) -> some View {
        Rectangle().fill(color).frame(height: 1)
    }
}
