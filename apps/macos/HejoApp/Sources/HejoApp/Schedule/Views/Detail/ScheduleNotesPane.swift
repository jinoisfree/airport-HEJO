// 예약의 메모장. 직원이 실행할 때마다 읽고 고치는 기록을 사용자도 읽고, 적고, 고치고, 지운다.
import HejoCore
import SwiftUI

struct ScheduleNotesPane: View {
    let state: ScheduleNotesState
    let locked: Bool
    @Binding var draft: ScheduleNotesDraft
    let send: ScheduleSend
    @Environment(\.palette) private var palette

    var body: some View {
        ScheduleDetailBox(title: "메모장", note: "실행할 때마다 직원이 읽고 고치는 기록이에요. 비밀번호나 키 같은 비밀값은 적지 마세요.",
                          id: "schedule.pane.notes") {
            ForEach(state.notes) { row($0) }
            switch state.phase {
            case .idle, .loading:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text("메모장을 읽고 있어요").foregroundStyle(palette.cardSubtle)
                }
            case .failed(let reason):
                failure(reason, id: "schedule.pane.notes.failed")
            case .ready:
                compose
            }
            if let error = state.error, !error.isEmpty { failure(error, id: "schedule.pane.notes.error") }
            HStack(spacing: 6) {
                if case .failed = state.phase {
                    SchedulePill(title: "다시 읽기", id: "schedule.pane.notes.reload") { send(.reloadNotes) }
                }
                SchedulePill(title: "닫기", id: "schedule.pane.close") { send(.closePane) }
            }
        }
        .onChange(of: state.notes, initial: true) { draft.settle(state.notes) }
    }

    private func failure(_ text: String, id: String) -> some View {
        Text(text).foregroundStyle(palette.skillRed).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(id)
    }

    /// 한 번에 하나만 저장한다.
    private var writable: Bool { !locked && state.saving == nil }

    // MARK: 적혀 있는 메모

    private func row(_ note: ScheduleNote) -> some View {
        let id = "schedule.note.\(note.key)"
        let value = draft.edits[note.key] ?? note.value
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(note.key).fontWeight(.medium).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                if state.saving == note.key {
                    ProgressView().controlSize(.small).accessibilityLabel("\(note.key) 저장하는 중")
                }
                if note.editable {
                    Button { send(.removeNote(key: note.key)) } label: {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                            .frame(width: 28, height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.hejo).disabled(!writable).opacity(writable ? 1 : 0.45)
                    .help("지우기")
                    .accessibilityLabel("\(note.key) 지우기")
                    .accessibilityIdentifier("\(id).remove")
                }
            }
            if note.editable {
                field("\(note.key) 내용", text: Binding(get: { value }, set: { draft.edits[note.key] = $0 }), id: "\(id).value")
                if value != note.value {
                    HStack(spacing: 6) {
                        SchedulePill(title: "저장", id: "\(id).save") { send(.setNote(key: note.key, value: value)) }
                            .disabled(!writable || !ScheduleNotesDraft.canStore(value))
                        SchedulePill(title: "되돌리기", id: "\(id).revert") { draft.edits[note.key] = nil }
                    }
                }
            } else {
                Text(note.value).fixedSize(horizontal: false, vertical: true)
                Text("내용을 온전히 읽지 못해 보기만 할 수 있어요.").font(.system(size: 12)).foregroundStyle(palette.cardSubtle)
            }
        }
        .padding(.top, 4)
    }

    // MARK: 새로 적기

    @ViewBuilder private var compose: some View {
        let name = draft.trimmedName
        let same = state.notes.first { $0.key == name }
        let sound = !name.isEmpty && SkillInputField.overflow(name, limit: ScheduleNotesDraft.maxNameLength) == 0
            && ScheduleNotesDraft.canStore(draft.value) && same?.editable != false && same?.value != draft.value
        VStack(alignment: .leading, spacing: 6) {
            SkillInputField(kind: .singleLine, label: "메모 이름", text: $draft.name, showsLabel: false, placeholder: "이름",
                            limit: ScheduleNotesDraft.maxNameLength, accessibilityID: "schedule.pane.notes.name",
                            onCancel: { send(.closePane) })
            field("메모 내용", text: $draft.value, placeholder: "내용", id: "schedule.pane.notes.value")
            if let same {
                Text(same.editable ? "같은 이름의 메모가 있어요. 저장하면 그 메모를 고쳐요." : "같은 이름의 메모가 있는데 여기서는 고칠 수 없어요.")
                    .foregroundStyle(palette.ticketNumber).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("schedule.pane.notes.same")
            }
            HStack(spacing: 8) {
                SchedulePill(title: same == nil ? "적기" : "고치기", id: "schedule.pane.notes.add") {
                    send(.setNote(key: name, value: draft.value))
                }
                .disabled(!writable || !sound)
                if same == nil, state.saving == name {
                    ProgressView().controlSize(.small).accessibilityLabel("\(name) 저장하는 중")
                }
            }
        }
        .padding(.top, 10)
        .overlay(alignment: .top) { Rectangle().fill(palette.agentBubbleBorder).frame(height: 1) }
    }

    /// 여러 줄 칸. 글에 맞춰 한 줄에서 다섯 줄까지 커진다.
    private func field(_ label: String, text: Binding<String>, placeholder: String = "", id: String) -> some View {
        let value = text.wrappedValue
        let lines = value.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { $0 + 1 + $1.count / 24 }
        return SkillInputField(
            kind: .multiLine(minHeight: CGFloat(min(max(lines, 1), 5)) * 17 + 8), label: label, text: text, showsLabel: false,
            placeholder: placeholder, error: ScheduleNotesDraft.isTooLong(value) ? "메모가 너무 길어요. 조금 줄여 주세요." : nil,
            accessibilityID: id, onCancel: { send(.closePane) })
    }
}
