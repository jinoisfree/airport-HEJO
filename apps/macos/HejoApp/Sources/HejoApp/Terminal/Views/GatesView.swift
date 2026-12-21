// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import HejoCore
import SwiftUI

/// 왼쪽 GATES: (맨 위 관제실 칸,) 프로젝트 박스(2줄), 스크롤, 새 프로젝트. 목록은 `PageLoader`로 스크롤에 맞춰 이어 불러온다.
/// 고정한 프로젝트(최대 3개)가 맨 위에 고정한 순서대로 오고, 고정한 것끼리만 끌어다 놓아 순서를 바꾼다.
struct GatesView: View {
    let model: TerminalModel
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            // 관제실 칸은 스크롤 밖 맨 위에 고정한다(작업 head-control-room). 숨기면 GATES가 원래 자리로 올라간다.
            if model.controlRoomVisible {
                ControlRoomBox(model: model).padding(.bottom, 12)
            }
            header
            if model.projectSearch.isActive {
                TextField("불러온 프로젝트에서 찾기", text: Binding(
                    get: { model.projectSearch.query },
                    set: { model.setProjectSearch(active: true, query: $0) }))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .padding(.bottom, 6)
            }
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 8) {
                    ForEach(model.visibleProjects) { project in
                        // 게이트 번호는 고정·순서와 무관하게 서버 목록 순번이다.
                        let position = model.gatePosition(of: project.id)
                        let pinned = model.isProjectPinned(project.id)
                        // F2: `Button`이라 접근성 `AXPress`로 눌린다(좌표 클릭 불필요). 라벨·선택 표시는 GateBox가 단다.
                        Button { model.submit(.selectProject(project.id)) } label: {
                            GateBox(
                                project: project, position: position, isCurrent: project.id == model.selectedProjectID, isPinned: pinned,
                                hasUnread: model.hasUnread(projectID: project.id))
                        }
                        .buttonStyle(.hejo(.row))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .modifier(PinnedReorder(model: model, projectID: project.id, isPinned: pinned))
                        .onAppear { model.submit(.projectRowAppeared(project.id)) }
                        .contextMenu {
                            pinMenu(project.id, pinned: pinned)
                            Divider()
                            Button("Finder에서 보기") { model.submit(.revealWorkspace(projectID: project.id)) }
                                .disabled(!model.isServerLocal || project.workspacePath.isEmpty)
                                .help(model.isServerLocal ? "작업 폴더를 Finder에서 보여 줘요" : WorkspaceText.revealDisabledHelp)
                            Button("경로 복사") { model.submit(.copyWorkspacePath(projectID: project.id)) }
                                .disabled(project.workspacePath.isEmpty)
                            Button("작업 폴더 바꾸기…") { model.submit(.showOverlay(.changeWorkspace(project.id))) }
                            Button("고객 채널…") { model.submit(.showOverlay(.customerChannel(project.id))) }
                            Divider()
                            Button("이름 바꾸기…") { model.submit(.showOverlay(.renameProject(project.id))) }
                            Button("삭제…", role: .destructive) { model.submit(.showOverlay(.confirmDeleteProject(project.id))) }
                        }
                    }
                    listFooter
                }
                .padding(.vertical, 4)
                .padding(.trailing, 4)
                .padding(.bottom, 16)
            }
            .mask(LinearGradient(stops: [.init(color: .black, location: 0.88), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            // 가운데의 `+ New Topic`과 같은 높이·모서리·글자이고, 아래 여백을 가운데 카드 아래 여백과 맞춰 위·아래 가장자리가 같은 높이에 온다.
            DashedButton(title: DashedButton.newProjectTitle) { model.submit(.showOverlay(.newProject)) }
                .padding(.top, 8)
                .padding(.bottom, CenterMetrics.cardBottomPadding)
        }
        .padding(.top, 0)
    }

    private var header: some View {
        HStack {
            Text("GATES").font(.mono(11, .medium)).tracking(1.3).foregroundStyle(palette.dim)
            Spacer()
            Button { model.submit(.setProjectSearch(active: !model.projectSearch.isActive, query: "")) } label: {
                Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.dim)
            }
            .buttonStyle(.hejo)
            .help("불러온 프로젝트에서 이름으로 찾기")
        }
        .frame(height: 28)
        .padding(.horizontal, 4)
    }

    /// 고정·고정 해제·위로/아래로 이동(문맥 메뉴). 3개가 차 있으면 `고정`은 비활성이고 이유를 한 줄 더 보인다.
    @ViewBuilder private func pinMenu(_ id: String, pinned: Bool) -> some View {
        if pinned {
            Button(ProjectPins.unpinTitle) { model.submit(.unpinProject(id)) }
            Button(ProjectPins.moveUpTitle) { model.submit(.movePinnedProject(id: id, offset: -1)) }
                .disabled(!model.canMovePinnedProject(id, by: -1))
            Button(ProjectPins.moveDownTitle) { model.submit(.movePinnedProject(id: id, offset: 1)) }
                .disabled(!model.canMovePinnedProject(id, by: 1))
        } else if model.canPinProject(id) {
            Button(ProjectPins.pinTitle) { model.submit(.pinProject(id)) }
        } else {
            Button(ProjectPins.pinTitle) {}.disabled(true).help(ProjectPins.limitNotice)
            Text(ProjectPins.limitNotice)
        }
    }

    /// 목록 끝: 불러오는 중이거나, 실패했으면 이미 보인 내용을 두고 그 자리에 재시도.
    @ViewBuilder private var listFooter: some View {
        let state = model.projects
        if let failure = state.failure {
            RetryRow(message: "프로젝트를 불러오지 못했어요 · \(failure.error.description)") { model.submit(.retryProjects) }
        } else if state.phase == .loadingInitial || state.phase == .loadingBelow {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(8)
        } else if state.items.isEmpty && state.hasLoadedInitialPage {
            Text("프로젝트가 없어요. 새 프로젝트를 만들어 보세요.")
                .font(.system(size: 12)).foregroundStyle(palette.dim).padding(8)
        }
    }
}

/// 프로젝트 박스: 1줄 코드·이름·보는 중, 2줄 직원 아바타·주제 수·상태 글자판.
struct GateBox: View {
    let project: Project
    let position: Int
    let isCurrent: Bool
    var isPinned = false
    /// 이 프로젝트의 주제 중 안 읽은 직원 답이나 인스타 메시지가 있는가.
    var hasUnread = false
    @Environment(\.palette) private var palette

    var body: some View {
        let gate = GatePresentation(status: project.status, hasUnread: hasUnread)
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text(TerminalFormat.gateCode(position: position))
                    .font(.mono(10, .bold))
                    .padding(.horizontal, 5).padding(.vertical, 3)
                    .background(isCurrent ? palette.accent : palette.ink.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                    .foregroundStyle(isCurrent ? TerminalPalette.amberInk : palette.ink)
                if isPinned {
                    Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(palette.accent)
                        .rotationEffect(.degrees(45)).help(ProjectPins.pinnedHelp)
                }
                Text(project.name).font(.system(size: 13, weight: .medium)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if isCurrent { Text("보는 중").font(.system(size: 10)).foregroundStyle(palette.accent) }
            }
            HStack(spacing: 8) {
                HStack(spacing: -5) {
                    ForEach(project.members.prefix(4)) { member in
                        AvatarView(profile: member.profile, name: member.displayNameOrProfile, size: 18)
                            .overlay(Circle().strokeBorder(palette.room, lineWidth: 2))
                    }
                }
                Text("주제 \(project.topicCount)").font(.system(size: 11)).foregroundStyle(palette.dim)
                Spacer(minLength: 0)
                HStack(spacing: 5) {
                    // 급한 상태는 글자판을 그대로 두고, 새 답이 있음을 글자판 바로 왼쪽 점으로 알린다.
                    if gate.showsUnreadDot {
                        Circle().fill(GatePresentation.unreadInk).frame(width: 7, height: 7)
                    }
                    FlapTiles(
                        cells: BoardText.statusCells(gate.word), ink: gate.ink,
                        size: CGSize(width: 10, height: 16), fontSize: 9)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .overlay(alignment: .bottom) { if project.status == .boarding { RunLine() } }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .roomBox(highlighted: isCurrent)
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(project.name)" + (isPinned ? ", \(ProjectPins.pinnedHelp)" : "") + ", 주제 \(project.topicCount), \(project.status.rawValue)"
            + (gate.hasUnread ? ", 읽지 않은 답" : ""))
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

/// 프로젝트 박스 글자판·점의 색. ARRIVED와 안 읽음 점은 안내판의 ARRIVED와 같은 파랑이다.
extension GatePresentation {
    var ink: Color { isArrived ? TerminalPalette.boardBlue : TerminalPalette.tileInk(StatusTone(status)) }

    static var unreadInk: Color { TerminalPalette.boardBlue }
}

/// 고정한 프로젝트끼리 끌어다 놓아 순서를 바꾼다. 고정되지 않은 박스는 끌 수도, 놓을 수도 없다(순서가 바뀌지 않는다).
private struct PinnedReorder: ViewModifier {
    let model: TerminalModel
    let projectID: String
    let isPinned: Bool

    func body(content: Content) -> some View {
        if isPinned {
            content
                .draggable(ProjectPins.dragPayload(projectID))
                .dropDestination(for: String.self) { items, _ in
                    guard let dragged = items.first.flatMap(ProjectPins.projectID(fromDragPayload:)), dragged != projectID,
                          model.isProjectPinned(dragged) else { return false }
                    model.submit(.dropPinnedProject(id: dragged, onto: projectID))
                    return true
                }
        } else {
            content
        }
    }
}

/// 이미 보인 내용 옆에 놓는 재시도 줄(자동 재시도는 하지 않는다).
struct RetryRow: View {
    let message: String
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(TerminalPalette.error)
            Text(message).font(.system(size: 11)).foregroundStyle(palette.dim).lineLimit(2)
            Spacer(minLength: 0)
            Button("재시도", action: action).font(.system(size: 11, weight: .semibold))
        }
        .padding(8)
        .roomBox(radius: 10)
    }
}
