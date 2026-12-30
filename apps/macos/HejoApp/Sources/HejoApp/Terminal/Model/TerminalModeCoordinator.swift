import Foundation
import HejoCore

@MainActor
extension TerminalModel {
    var lightReady: Bool {
        presentation.mode == .light && !presentation.switching && presentation.validated &&
        phase.isConnected && head?.isAssigned == true && head?.projectID == headProject?.id &&
        isHeadSelected && (selectedTopic == nil || selectedTopic?.projectID == headProject?.id)
    }

    var lightHeadUnassigned: Bool { presentation.unassigned }
    var lightHeadLoading: Bool { presentation.loading }
    var lightHeadFailure: String? { presentation.failure }

    func installPresentation(settings: PetSettings) {
        presentation.settings = settings
        presentation.mode = settings.lastTerminalMode
        presentation.pinned = settings.lightPinned
        presentation.onWillShow = { [weak self] in
            guard let self else { return }
            let state = self.presentation
            // 알림이나 설정으로 임시 전체 창을 열었어도 다음 열기는 사용자가 정한 모드다.
            if self.overlay == nil, state.mode != settings.lastTerminalMode {
                state.mode = settings.lastTerminalMode
                self.didChangeMode()
            } else if state.mode == .light && !state.loading && !state.validated {
                self.loadLightHead()
            }
        }
        presentation.onHide = { [weak self] in
            self?.presentation.cancelSwitch()
            self?.presentation.invalidateLoad()
            self?.voiceCall.terminalClosed()
        }
    }

    @discardableResult
    func switchTerminalMode() -> Bool {
        changeMode(to: presentation.mode == .full ? .light : .full, remember: true)
    }

    @discardableResult
    func ensureFullMode() -> Bool {
        presentation.mode == .full || changeMode(to: .full, remember: false)
    }

    private func changeMode(to target: TerminalMode, remember: Bool) -> Bool {
        guard !isOverlayShown, !presentation.switching else { return false }
        navigation.clearFocus()
        guard presentation.apply(target, remember: remember) else { return false }
        didChangeMode()
        return true
    }

    private func didChangeMode() {
        let state = presentation
        switch state.mode {
        case .light:
            state.returnSelection = GeneralSelection(projectID: selectedProjectID, topicID: selectedTopicID, filter: topicFilter)
            if isHeadSelected { state.lastHeadTopic = selectedTopicID } else { coverComposer() }
            loadLightHead()
        case .full:
            if let previous = state.returnSelection {
                // 같은 관제실끼리 오갈 때는 라이트에서 마지막으로 읽은 대화를 유지한다.
                // 이전 직원이 프로젝트 목록의 다른 페이지에 있어도 기존 단건 조회 경로로 복원한다.
                if let id = previous.projectID, id != headProject?.id {
                    selectProject(id, topic: previous.topicID)
                }
                setFilter(previous.filter)
            }
            state.returnSelection = nil
            if selectedProjectID == nil, let first = projects.items.first(where: { !$0.kind.isBuiltIn }) {
                selectProject(first.id)
            }
        }
        state.onModeChanged?()
    }

    func toggleLightPin() {
        guard presentation.mode == .light, !presentation.switching, let apply = presentation.onPin else { return }
        presentation.pinned.toggle()
        apply(presentation.pinned)
        presentation.settings?.lightPinned = presentation.pinned
    }

    func openFullControlSettings() {
        if ensureFullMode() { navigation.openSettings(.controlRoom) }
    }

    func openFullForSettings() {
        if ensureFullMode() { navigation.openSettings(.connection) }
    }
}
