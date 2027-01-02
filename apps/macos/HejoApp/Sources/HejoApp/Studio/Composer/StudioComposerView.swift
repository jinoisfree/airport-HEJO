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
        let draftKey = textKey
        let draftGeneration = generation
        func ownsDraft() -> Bool { textKey == draftKey && generation == draftGeneration }
        // 아무 주제도 고르지 않은 상태와, 고른 주제에 서버 모델 목록이 없는 진짜 '모델 없음'을 구분한다.
        let noTopic = selectedJob == nil && selectedDraft == nil
        let placeholder = noTopic ? Self.noTopicNote
            : selectedDraft == nil ? "개발 담당에게 이어서 요청하기" : "만들 도구나 스킬을 설명해 주세요"
        var bindings = ComposerBindings(
            text: Binding(get: { draftKey.map { self.draftText($0) } ?? "" }, set: {
                if ownsDraft(), self.text != $0 { self.text = $0 }
            }),
            placeholder: placeholder,
            running: selectedJob?.busy == true,
            canSend: canSend && !inputComposing,
            model: noTopic ? Self.pickTopicChip : selectedModel?.label ?? "모델 없음",
            reasoning: noTopic ? Self.pickTopicReasoning : selectedReasoning?.label ?? "추론 없음",
            permission: Self.permissionLabel,
            disabledReason: sendBlocker ?? photoReason(otherwise: Self.unsupportedNote),
            send: {
                guard ownsDraft(), !self.inputComposing else { return }
                Task { if ownsDraft(), !self.inputComposing { await self.send() } }
            },
            stop: {
                Task { if ownsDraft() { await self.stop() } }
            },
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

enum StudioPickerLayout {
    static let bodySize: CGFloat = 15
    static let descriptionSize: CGFloat = 14
    static let rowHeight: CGFloat = 40
    static let spacing: CGFloat = 6

    // 짧은 목록은 내용에 맞추고, 긴 행과 확대 글자는 목록 안에서 스크롤한다.
    static func listHeight(count: Int) -> CGFloat {
        min(360, CGFloat(count) * (rowHeight + spacing) + spacing)
    }
}

struct StudioChoiceAppearance {
    let selected: Bool
    let focused: Bool
    let hovered: Bool
    let enabled: Bool

    var focusWidth: CGFloat { enabled && focused ? 2 : 0 }
    var showsHover: Bool { enabled && hovered }
}

private struct StudioChoiceHighlight: ViewModifier {
    let selected: Bool
    let focusColor: Color
    let hoverColor: Color
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool
    @Local private var hovered = false

    func body(content: Content) -> some View {
        let state = StudioChoiceAppearance(selected: selected, focused: focused, hovered: hovered, enabled: enabled)
        let shape = RoundedRectangle(cornerRadius: 8)
        content
            .focused($focused)
            .onHover { hovered = $0 }
            .background {
                if state.selected { shape.fill(Color.accentColor.opacity(0.14)) }
            }
            .overlay {
                if state.showsHover {
                    shape.strokeBorder(hoverColor, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .allowsHitTesting(false)
                }
                if state.focusWidth > 0 {
                    shape.strokeBorder(focusColor, lineWidth: state.focusWidth).allowsHitTesting(false)
                }
            }
    }
}

extension View {
    func studioChoice(selected: Bool, focusColor: Color = .primary, hoverColor: Color = .secondary) -> some View {
        buttonStyle(.plain)
            .modifier(StudioChoiceHighlight(selected: selected, focusColor: focusColor, hoverColor: hoverColor))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct StudioPickerPanel<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @ScaledMetric(relativeTo: .headline) private var titleSize: CGFloat = 17
    @ScaledMetric(relativeTo: .body) private var bodySize = StudioPickerLayout.bodySize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: max(17, titleSize), weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Divider()
            content.font(.system(size: max(StudioPickerLayout.bodySize, bodySize)))
        }
        .padding(12)
        .frame(minWidth: 200, idealWidth: 380, maxWidth: 440)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.secondary).allowsHitTesting(false) }
    }
}

/// 서버가 준 목록만 보여 준다. 고르면 다음 create/message에 그 값을 보낸다.
struct StudioPickerList: View {
    let workspace: StudioWorkspaceModel
    let kind: StudioPickerKind
    let done: () -> Void

    var body: some View {
        let count = kind == .model ? workspace.availableModels.count : workspace.availableReasoning.count
        StudioPickerPanel(title: kind == .model ? "모델" : "추론") {
            ScrollView {
                VStack(spacing: StudioPickerLayout.spacing) {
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
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(idealHeight: StudioPickerLayout.listHeight(count: count), maxHeight: 360)
        }
    }

    private func row(_ title: String, current: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
            done()
        } label: {
            HStack {
                Text(title).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 12)
                if current { Image(systemName: "checkmark").font(.system(size: 16, weight: .bold)) }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: StudioPickerLayout.rowHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .studioChoice(selected: current)
    }
}
