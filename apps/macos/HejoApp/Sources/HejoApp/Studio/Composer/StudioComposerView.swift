import HejoCore
import SwiftUI

/// 개발실 입력창 어댑터. 모양은 공통 `SharedComposer`이고, 값과 허용 동작은 모두 `StudioWorkspaceModel`(서버 응답)에서 온다.
extension StudioWorkspaceModel {
    static let permissionLabel = "격리 실행"
    static let unsupportedNote = "첨부와 권한 변경은 개발실에서 지원하지 않아요."

    /// 주제(작업)도 새 프로젝트 초안도 고르지 않았을 때 모델 칩에 쓰는 짧은 안내. 칩이 좁아 짧게 둔다.
    static let pickTopicChip = "주제 먼저 선택"
    /// 같은 상태의 추론 칩. 고장처럼 보이지 않게 값 대신 줄표만 둔다.
    static let pickTopicReasoning = "—"

    func composerBindings(open: @escaping (StudioPickerKind) -> Void) -> ComposerBindings {
        let model = availableModels
        let levels = availableReasoning
        // 아무 주제도 고르지 않은 상태와, 고른 주제에 서버 모델 목록이 없는 진짜 '모델 없음'을 구분한다.
        let noTopic = selectedJob == nil && selectedDraft == nil
        let placeholder = noTopic ? Self.noTopicNote
            : selectedDraft == nil ? "개발 담당에게 이어서 요청하기" : "만들 도구나 스킬을 설명해 주세요"
        var bindings = ComposerBindings(
            text: Binding(get: { self.text }, set: { self.text = $0 }),
            placeholder: placeholder,
            running: selectedJob?.busy == true,
            canSend: canSend,
            model: noTopic ? Self.pickTopicChip : selectedModel?.label ?? "모델 없음",
            reasoning: noTopic ? Self.pickTopicReasoning : selectedReasoning?.label ?? "추론 없음",
            permission: Self.permissionLabel,
            disabledReason: sendBlocker ?? photoReason(otherwise: Self.unsupportedNote),
            send: { Task { await self.send() } },
            stop: { Task { await self.stop() } },
            usage: usage,
            chooseModel: model.isEmpty ? nil : { open(.model) },
            chooseReasoning: levels.isEmpty ? nil : { open(.reasoning) },
            compact: compactBlocker == nil ? { Task { await self.compact() } } : nil)
        photoBindings(&bindings)
        return bindings
    }
}

struct StudioComposer: View {
    let workspace: StudioWorkspaceModel
    @Local private var picker: StudioPickerKind? = nil

    var body: some View {
        SharedComposer(bindings: workspace.composerBindings { picker = $0 })
            .popover(item: $picker, arrowEdge: .top) { kind in
                StudioPickerList(workspace: workspace, kind: kind) { picker = nil }
            }
    }
}

/// 서버가 준 목록만 보여 준다. 고르면 다음 create/message에 그 값을 보낸다.
struct StudioPickerList: View {
    let workspace: StudioWorkspaceModel
    let kind: StudioPickerKind
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(kind == .model ? "모델" : "추론").font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.bottom, 4)
            switch kind {
            case .model:
                ForEach(workspace.availableModels) { item in
                    row(item.label, current: item.id == workspace.selectedModel?.id) {
                        workspace.chooseModel(item.id)
                    }
                }
            case .reasoning:
                ForEach(workspace.availableReasoning) { item in
                    row(item.label, current: item.id == workspace.selectedReasoning?.id) {
                        workspace.chooseReasoning(item.id)
                    }
                }
            }
        }
        .padding(10)
        .frame(minWidth: 200)
    }

    private func row(_ title: String, current: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
            done()
        } label: {
            HStack {
                Text(title)
                Spacer(minLength: 12)
                if current { Image(systemName: "checkmark") }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(current ? .isSelected : [])
    }
}
