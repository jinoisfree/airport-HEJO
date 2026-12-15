import HejoCore
import SwiftUI

// 주제 = Paseo 작업 공간, 채팅 칸 위 탭 = 그 작업 공간의 세션(계약 job.tabs). 값은 서버 응답(tabs, status의 tab_questions)에서만 온다.
// 팀장 주제의 첫 탭 "팀장"만 앱이 더한다(지금의 합친 기록과 받는 쪽 칩 그대로).

/// 탭 줄의 탭 하나.
struct StudioTabItem: Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let running: Bool
    /// 그 세션이 기다리는 질문·권한 요청 수.
    let pending: Int
    /// 서버의 주 세션(main). 팀장 주제에서는 뒤 탭이다.
    let main: Bool
    /// 앱이 더한 "팀장" 탭.
    let lead: Bool
}

/// 성공한 팀장 고정 한 번. 같은 팀장을 다시 고정해도 새 값이다.
struct StudioPin: Equatable, Sendable {
    let id = UUID()
    let lead: StudioDevLead
}

extension StudioWorkspaceModel {
    static let tabSettingsNote = "그 세션의 설정 그대로 보내요"
    static let newTabNote = "주 탭에서 고른 모델로 새 세션을 만들어요"
    static let newTabPrompt = "새 탭의 첫 글을 보내면 이 작업 공간에 새 세션이 만들어져요."

    /// 탭 하나의 접근성 이름: 제목, 실행 중, 결정 대기 수.
    nonisolated static func tabAccessibility(_ item: StudioTabItem) -> String {
        var parts = [item.title + " 탭"]
        if item.running { parts.append("실행 중") }
        if item.pending > 0 { parts.append("결정 대기 \(item.pending)건") }
        return parts.joined(separator: ", ")
    }

    /// 다른 탭·새 탭의 입력창. 다른 탭은 글만 보내고 모델·추론·권한 칩은 고르지 않는다(그 세션 설정 그대로).
    func tabComposerBindings() -> ComposerBindings {
        var bindings = composerBindings { _ in }
        bindings.chooseModel = nil
        bindings.chooseReasoning = nil
        bindings.choosePermission = nil
        bindings.compact = nil
        bindings.permission = Self.paseoPermissionLabel
        if composingNewTab {
            bindings.placeholder = "새 세션에 보낼 첫 글"
            bindings.running = false
            bindings.disabledReason = sendBlocker ?? Self.newTabNote
        } else {
            bindings.placeholder = "이 세션에 이어서 요청하기"
            bindings.model = "세션 설정"
            bindings.reasoning = "세션 설정"
            bindings.usage = nil
            bindings.running = otherTab?.running == true
            bindings.disabledReason = sendBlocker ?? Self.tabSettingsNote
        }
        return bindings
    }
}

/// 채팅 칸 머리말 아래의 탭 줄. 탭마다 제목·상태 점(실행 중)·결정 대기 표시가 있고, 새 탭을 만들 수 있으면 "+"가 있다.
struct StudioTabBar: View {
    let workspace: StudioWorkspaceModel
    @Environment(\.palette) private var palette

    var body: some View {
        let selected = workspace.selectedTab
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(workspace.tabItems) { item in
                    tab(item, selected: item.id == selected)
                }
                if workspace.selectedJob?.can("tab_create") == true {
                    Button {
                        workspace.beginNewTab()
                    } label: {
                        Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.cardSubtle)
                    .disabled(workspace.tabCreateBlocker != nil || workspace.composingNewTab)
                    .help(workspace.tabCreateBlocker ?? "새 세션을 만들어요")
                    .accessibilityLabel("새 탭")
                    .accessibilityIdentifier("studio.tab.new")
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("세션 탭")
        .accessibilityIdentifier("studio.tabs")
    }

    private func tab(_ item: StudioTabItem, selected: Bool) -> some View {
        Button {
            Task { await workspace.selectTab(item.id) }
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(item.running ? palette.accent : palette.dim.opacity(0.45))
                    .frame(width: 6, height: 6)
                Text(verbatim: item.title).lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: 160, alignment: .leading)
                if item.pending > 0 {
                    Text(verbatim: "\(item.pending)")
                        .font(.caption2.bold())
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(palette.accent.opacity(0.25), in: Capsule())
                }
            }
            .font(.caption)
            .foregroundStyle(selected ? palette.cardInk : palette.cardSubtle)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(selected ? palette.agentBubble : Color.clear, in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? palette.agentBubbleBorder : Color.clear))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(item.title)
        .accessibilityLabel(StudioWorkspaceModel.tabAccessibility(item))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("studio.tab." + item.id)
    }
}

/// 새 탭의 첫 글을 받는 동안 입력창 위에 서는 한 줄. 취소하면 아무것도 보내지 않는다.
struct StudioNewTabNotice: View {
    let workspace: StudioWorkspaceModel
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 8) {
            Label(StudioWorkspaceModel.newTabPrompt, systemImage: "plus.bubble")
                .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            Button("취소") { workspace.cancelNewTab() }
                .accessibilityIdentifier("studio.tab.cancel")
        }
        .font(.caption).controlSize(.small)
        .foregroundStyle(palette.cardSubtle)
        .accessibilityIdentifier("studio.tab.composing")
    }
}

/// 다른 탭 세션이 기다리는 질문·권한 요청. 답은 그 탭으로 간다(모델이 고른 탭을 실어 보낸다).
struct StudioTabQuestions: View {
    let workspace: StudioWorkspaceModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(workspace.visibleTabQuestions) { request in
                StudioQuestionCardView(request: request, actions: workspace)
            }
        }
        .accessibilityIdentifier("studio.tab.questions")
    }
}

/// 다른 탭·새 탭 입력창. 모양은 공통 `SharedComposer`다.
struct StudioTabComposer: View {
    let workspace: StudioWorkspaceModel

    var body: some View {
        SharedComposer(bindings: workspace.tabComposerBindings())
    }
}
