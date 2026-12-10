// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import HejoCore
import SwiftUI

/// 가운데: 프로젝트 이름·설명, 직원 카드(＋ 고용), 출발 안내판(필터·글자판·스크롤), 새 주제.
struct CenterView: View {
    let model: TerminalModel
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let project = model.selectedProject {
                header(project)
                crewRow(project)
                DeparturesBoard(model: model)
                DashedButton(title: "＋ 새 주제", radius: 10) { model.overlay = .newTopic }
                    .padding(.top, 12)
            } else {
                Spacer()
                Text(model.projects.hasLoadedInitialPage ? "왼쪽에서 프로젝트를 고르세요" : "프로젝트를 불러오는 중…")
                    .font(.system(size: 13)).foregroundStyle(palette.dim).frame(maxWidth: .infinity)
                Spacer()
            }
        }
        .padding(EdgeInsets(top: 20, leading: 20, bottom: 16, trailing: 20))
        .roomBox(radius: 16)
    }

    private func header(_ project: Project) -> some View {
        let position = (model.projects.items.firstIndex { $0.id == project.id } ?? 0) + 1
        let lead = project.members.first { $0.profile == project.leadProfile }
        var line = project.description
        if let lead { line += (line.isEmpty ? "" : " · ") + "담당 " + lead.displayNameOrProfile }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(TerminalFormat.gateCode(position: position))
                    .font(.mono(13, .bold)).foregroundStyle(TerminalPalette.amberInk)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(palette.accent, in: RoundedRectangle(cornerRadius: 5))
                Text(project.name).font(.system(size: 17, weight: .semibold)).lineLimit(1)
            }
            if !line.isEmpty {
                Text(line).font(.system(size: 12)).foregroundStyle(palette.dim).lineLimit(1).padding(.leading, 46)
            }
        }
        .padding(.bottom, 12)
    }

    private func crewRow(_ project: Project) -> some View {
        HStack(alignment: .top, spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(project.members) { member in
                    CrewCard(member: member, isLead: member.profile == project.leadProfile)
                }
            }
            Button { model.overlay = .hire } label: {
                Text("＋").font(.system(size: 16)).foregroundStyle(palette.dim)
                    .frame(width: 44, height: 48)
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(palette.line, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
            }
            .buttonStyle(.plain)
            .help("직원 고용")
            .accessibilityLabel("직원 고용")
        }
        .padding(.bottom, 14)
    }
}

/// 직원 카드: 작업 중이면 테두리 회전 빛, 허락·질문 대기면 호박 테두리.
struct CrewCard: View {
    let member: Member
    let isLead: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        let emphasis = CrewEmphasis(member.status)
        HStack(spacing: 10) {
            AvatarView(profile: member.profile, name: member.displayNameOrProfile, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(member.displayNameOrProfile).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(RoleLabel.text(for: member.role) + (isLead ? " · 담당" : ""))
                    .font(.system(size: 11)).foregroundStyle(palette.dim).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(height: 48)
        .background(palette.ink.opacity(0.03), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12).strokeBorder(border(emphasis), lineWidth: 1.5))
        .overlay { if emphasis == .working { OrbitBorder() } }
        .help(helpText(emphasis))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(member.displayNameOrProfile), \(RoleLabel.text(for: member.role)), \(member.status.rawValue)")
    }

    private func border(_ emphasis: CrewEmphasis) -> Color {
        switch emphasis {
        case .working: return palette.ok.opacity(0.25)
        case .waiting: return palette.accent
        case .normal: return member.status == .delayed ? TerminalPalette.error : palette.line2
        }
    }

    private func helpText(_ emphasis: CrewEmphasis) -> String {
        switch member.status {
        case .boarding: return "작업 중"
        case .holding: return "허락 대기"
        case .paging: return "질문 대기"
        case .delayed: return "오류"
        case .standby: return "쉬는 중"
        }
    }
}

// MARK: 출발 안내판

/// 검은 출발 안내판: DEPARTURES, ALL·ACTIVE·DONE 필터, 편명 5칸·상태 8칸 글자판, BOARDING 줄 진행선, 스크롤.
struct DeparturesBoard: View {
    let model: TerminalModel

    var body: some View {
        VStack(spacing: 0) {
            header
            columns
            list
        }
        .padding(EdgeInsets(top: 12, leading: 12, bottom: 4, trailing: 12))
        .frame(maxHeight: .infinity)
        .background(TerminalPalette.boardBackground, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
        .foregroundStyle(TerminalPalette.boardText)
    }

    private var header: some View {
        let counts = model.topics.counts
        return HStack(spacing: 8) {
            Text("DEPARTURES").font(.mono(12, .bold)).tracking(2.9).foregroundStyle(TerminalPalette.boardAmber)
            Spacer()
            HStack(spacing: 4) {
                filterChip("ALL", counts?.all, .all)
                filterChip("ACTIVE", counts?.active, .active)
                filterChip("DONE", counts?.done, .done)
            }
        }
        .padding(.horizontal, 4).padding(.bottom, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1) }
    }

    private func filterChip(_ title: String, _ count: Int?, _ filter: TopicFilter) -> some View {
        let selected = model.topicFilter == filter
        return Button { model.setFilter(filter) } label: {
            Text(count.map { "\(title) \($0)" } ?? title)
                .font(.mono(10, .medium)).tracking(0.8)
                .foregroundStyle(selected ? TerminalPalette.boardText : Color(hex: 0x8A8F98))
                .padding(.horizontal, 8).frame(height: 22)
                .background(selected ? Color(hex: 0x1B2028) : .clear, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var columns: some View {
        HStack(spacing: 12) {
            Text("FLIGHT").frame(width: 78, alignment: .leading)
            Text("주제").frame(maxWidth: .infinity, alignment: .leading)
            Text("CREW").frame(width: 26, alignment: .leading)
            Text("STATUS").frame(width: 116, alignment: .trailing)
        }
        .font(.mono(9, .medium)).tracking(1.4)
        .foregroundStyle(TerminalPalette.boardDim)
        .padding(.horizontal, 4).frame(height: 26)
    }

    private var list: some View {
        let state = model.topics
        return ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 0) {
                ForEach(state.items) { topic in
                    DepartureRow(topic: topic, isSelected: topic.id == model.selectedTopicID)
                        .onTapGesture { model.selectTopic(topic.id) }
                        .onAppear { model.topicRowAppeared(topic.id) }
                }
                footer(state)
            }
            .padding(.bottom, 16)
        }
        .mask(LinearGradient(stops: [.init(color: .black, location: 0.88), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
    }

    @ViewBuilder private func footer(_ state: ListState<Topic>) -> some View {
        if let failure = state.failure {
            RetryRow(message: "주제를 불러오지 못했어요 · \(failure.error.description)", action: model.retryTopics).padding(.top, 8)
        } else if state.phase == .loadingInitial || state.phase == .loadingBelow {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(10)
        } else if state.items.isEmpty && state.hasLoadedInitialPage {
            Text(model.topicFilter == .all ? "아직 주제가 없어요 · OPEN" : "이 필터에 맞는 주제가 없어요")
                .font(.system(size: 12)).foregroundStyle(TerminalPalette.boardDim).frame(maxWidth: .infinity).padding(16)
        }
    }
}

struct DepartureRow: View {
    let topic: Topic
    let isSelected: Bool

    var body: some View {
        let tone = StatusTone(topic.status)
        let past = topic.status == .departed
        let crew = topic.defaultRecipient?.profile ?? topic.agents.first
        HStack(spacing: 12) {
            FlapTiles(
                cells: BoardText.flightCells(flightNo: topic.flightNo),
                ink: past ? TerminalPalette.boardDim : TerminalPalette.boardFlightInk
            )
            .frame(width: 78, alignment: .leading)
            Text(topic.title).font(.system(size: 13)).lineLimit(1)
                .foregroundStyle(past ? Color(hex: 0x6B7280) : TerminalPalette.boardText)
                .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if let crew { AvatarView(profile: crew, name: crew, size: 22, dimmed: past) } else { Color.clear }
            }
            .frame(width: 26, alignment: .leading)
            FlapTiles(cells: BoardText.statusCells(topic.status.rawValue), ink: TerminalPalette.tileInk(tone))
                .frame(width: 116, alignment: .trailing)
        }
        .padding(.horizontal, 4)
        .frame(height: 40)
        .background(isSelected ? TerminalPalette.boardAmber.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .leading) {
            if isSelected {
                UnevenRoundedRectangle(bottomTrailingRadius: 2, topTrailingRadius: 2)
                    .fill(TerminalPalette.boardAmber).frame(width: 3).padding(.vertical, 10).offset(x: -12)
            }
        }
        .overlay(alignment: .bottom) {
            if topic.status == .boarding { RunLine().padding(.leading, 90).padding(.trailing, 140).padding(.bottom, 4) }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(topic.flightCode) \(topic.title) \(topic.status.rawValue)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
