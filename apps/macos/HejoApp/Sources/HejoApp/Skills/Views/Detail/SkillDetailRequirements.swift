// 준비물: 키 줄과 외부 프로그램을 함께 보인다. 쉬운 설명을 만들지 못해도 이 칸은 그대로 나온다(REQ-SM-08 AC-05).
import SwiftUI

struct SkillDetailRequirements: View {
    let state: SkillDetailState
    let send: SkillSend
    @Environment(\.palette) private var palette

    var body: some View {
        let plan = SkillDetailPlan.requirements(state)
        if plan != .hidden {
            VStack(alignment: .leading, spacing: 6) {
                SkillDetailHeading(text: "준비물")
                switch plan {
                case .hidden:
                    EmptyView()
                case .loading:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                        Text(SkillDetailPlan.requirementsLoading).foregroundStyle(palette.cardSubtle)
                    }
                case .failed(let reason):
                    Text(reason).foregroundStyle(palette.skillRed).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("skill.detail.requirements.error")
                case .empty:
                    Text(SkillDetailPlan.requirementsNone).foregroundStyle(palette.cardSubtle)
                case .list:
                    list
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("skill.detail.requirements")
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(state.keys.enumerated()), id: \.element.id) { index, row in
                if index > 0 { divider }
                SkillDetailKeyRow(row: row, scope: SkillDetailPlan.draftScope(state, key: row.name), send: send)
                    .padding(.vertical, 10)
            }
            if !state.commands.isEmpty {
                if !state.keys.isEmpty { divider }
                VStack(alignment: .leading, spacing: 3) {
                    Text("필요한 프로그램").font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.cardSubtle)
                    Text(state.commands.joined(separator: "  ·  ")).font(.mono(12.5, .medium))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("필요한 프로그램 " + state.commands.joined(separator: ", "))
                        .accessibilityIdentifier("skill.detail.commands")
                    Text(SkillDetailPlan.commandsNote).font(.system(size: 12)).foregroundStyle(palette.cardSubtle)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 10)
            }
        }
        .padding(.horizontal, 13)
        .skillDetailBox()
    }

    private var divider: some View { Rectangle().fill(palette.skillBoxBorder).frame(height: 1) }
}

/// 키 한 줄: 이름, 설명, 상태. 넣을 수 있는 줄에만 입력칸이 붙는다.
struct SkillDetailKeyRow: View {
    let row: SkillKeyRow
    /// 바뀌면 입력칸을 새로 만든다.
    let scope: String
    let send: SkillSend
    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL

    var body: some View {
        let status = SkillDetailPlan.keyStatus(row)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Text(row.name).font(.mono(12.5, .semibold)).lineLimit(1).truncationMode(.middle)
                if status.busy { ProgressView().controlSize(.mini).accessibilityHidden(true) }
                SkillDetailTag(text: status.tag, tone: status.tone)
                    .accessibilityIdentifier("skill.detail.key.status." + row.name)
                Spacer(minLength: 0)
                if let url = SkillDetailPlan.keyHelp(row) {
                    Button { openURL(url) } label: {
                        Text(SkillDetailPlan.keyHelpTitle).font(.system(size: 12, weight: .semibold)).underline()
                            .foregroundStyle(palette.cardSubtle)
                    }
                    .buttonStyle(.hejo)
                    .help(url.host ?? "")
                    .accessibilityLabel("\(row.name) \(SkillDetailPlan.keyHelpTitle)")
                    .accessibilityIdentifier("skill.detail.key.help." + row.name)
                }
            }
            if !row.prompt.isEmpty, row.prompt != row.name {
                Text(row.prompt).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
            }
            if let detail = status.detail {
                Text(detail).font(.system(size: 12))
                    .foregroundStyle(status.tone == .bad ? palette.skillRed : palette.cardSubtle)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if row.state.showsField {
                // 줄이 `설정됨`·막힘으로 바뀌면 이 뷰가 없어지면서 쓰던 값도 함께 사라진다.
                SkillDetailKeyEntry(row: row, send: send).id(scope)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 비어 있는 새 키의 입력칸과 저장 버튼. 값은 이 뷰의 상태에만 있다.
struct SkillDetailKeyEntry: View {
    let row: SkillKeyRow
    let send: SkillSend
    @Environment(\.palette) private var palette
    @Local private var draft = SkillKeyDraft()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SkillInputField(
                kind: .secret, label: row.name,
                text: Binding(get: { draft.text }, set: { edit($0) }),
                showsLabel: false, placeholder: "키를 붙여 넣어 주세요",
                error: SkillDetailPlan.keyError(row, notice: draft.notice),
                accessibilityID: "skill.detail.key.field." + row.name,
                onSubmit: save, onCancel: { edit("") })
                .disabled(row.state == .saving)
            HStack(alignment: .center, spacing: 8) {
                Text("\(draft.count)자").font(.mono(11.5, .medium)).foregroundStyle(palette.cardSubtle)
                    .accessibilityLabel("넣은 글자 수 \(draft.count)")
                    .accessibilityIdentifier("skill.detail.key.count." + row.name)
                Text(SkillDetailPlan.keyAfterSave).font(.system(size: 11.5)).foregroundStyle(palette.cardSubtle)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                if let control = SkillDetailPlan.keySave(row) { saveButton(control) }
            }
        }
        .padding(.top, 3)
        .onDisappear { if let action = draft.discarded(name: row.name) { send(action) } }
    }

    private func saveButton(_ control: SkillDetailControl) -> some View {
        Button(action: save) {
            HStack(spacing: 6) {
                if control.busy { ProgressView().controlSize(.mini).accessibilityHidden(true) }
                Text(control.title).font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(control.busy ? palette.cardSubtle : TerminalPalette.amberInk)
            .padding(.horizontal, 13).frame(minHeight: 28)
            .background(control.busy ? palette.skillHover : Color(hex: 0xF2B01E), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.hejo)
        .disabled(control.busy)
        .help(control.reason ?? SkillDetailPlan.keyAfterSave)
        .accessibilityLabel("\(row.name) \(control.title)")
        .accessibilityHint(control.reason ?? SkillDetailPlan.keyAfterSave)
        .accessibilityIdentifier(control.id)
    }

    private func edit(_ text: String) {
        var next = draft
        let action = next.edit(text, name: row.name)
        draft = next
        if let action { send(action) }
    }

    private func save() {
        var next = draft
        let action = next.save(row)
        draft = next
        if let action { send(action) }
    }
}
