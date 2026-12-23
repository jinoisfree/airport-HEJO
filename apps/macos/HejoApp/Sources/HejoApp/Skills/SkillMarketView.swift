// 스킬 장터: 위 머리(탭·언어·직원)와 세 칸을 조립한다. 화면마다 값을 나눠 주고 누른 일은 모델에 넘긴다.
import SwiftUI

struct SkillMarketView: View {
    let model: SkillMarketModel
    @Environment(\.palette) private var palette

    var body: some View {
        let state = model.state
        ZStack {
            VStack(alignment: .leading, spacing: 14) {
                SkillMarketHeader(state: state, send: model.send)
                content(state)
            }
            .disabled(state.sheet != nil)
            .accessibilityHidden(state.sheet != nil)
            if let sheet = state.sheet {
                Color.black.opacity(0.35).contentShape(Rectangle()).accessibilityHidden(true)
                SkillEditorSheet(state: sheet, send: model.send)
                    .id(SheetID(sheet))
                    .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(palette.cardBorder))
                    .padding(24)
                    .accessibilityAddTraits(.isModal)
            }
        }
        .onAppear { model.appear() }
        .alert(SkillMarketText.promptTitle(state.prompt), isPresented: Binding(
            get: { model.state.prompt != nil }, set: { if !$0, model.state.prompt != nil { model.send(.cancelPrompt) } })
        ) {
            Button(SkillMarketText.promptConfirm(state.prompt), role: .destructive) { model.send(.confirmPrompt) }
            Button("계속 쓰기", role: .cancel) { model.send(.cancelPrompt) }
        } message: {
            Text(SkillMarketText.promptMessage(state.prompt))
        }
    }

    /// 창의 종류가 바뀔 때만 새 창으로 본다(저장 중·실패로 값이 바뀌어도 쓰던 글을 지킨다).
    private struct SheetID: Hashable {
        let value: String
        init(_ sheet: SkillSheetState) {
            switch sheet.kind {
            case .create: value = "create"
            case .edit(let name, _, _): value = "edit:" + name
            case .teach: value = "teach"
            }
        }
    }

    @ViewBuilder private func content(_ state: SkillMarketState) -> some View {
        switch state.phase {
        case .ready:
            HStack(alignment: .top, spacing: 12) {
                VStack(spacing: 10) {
                    switch state.tab {
                    case .browse: SkillBrowseView(state: state.browse, send: model.send)
                    case .library: SkillLibraryView(state: state.library, send: model.send)
                    }
                    if !state.jobs.isEmpty { SkillJobBoardView(jobs: state.jobs, send: model.send) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                detail(state.detail).frame(width: 392).frame(maxHeight: .infinity)
            }
        case .loading:
            gate { ProgressView("스킬을 불러오고 있어요").controlSize(.small) }
        case .offline:
            gate(title: "Hermes와 연결이 끊겼어요", message: "다시 연결되면 이어서 보여 드려요.", button: "다시 확인", action: .reload)
        case .unavailable:
            gate(title: "이 Hermes에는 스킬 장터가 없어요", message: "Hermes를 업데이트한 뒤 다시 확인해 주세요. 다른 화면은 그대로 쓸 수 있어요.",
                 button: "다시 확인", action: .reload)
        case .noStaff:
            gate(title: "스킬을 받을 직원이 없어요", message: "직원을 먼저 고용해 주세요.", button: "직원 고용하기", action: .openHire)
        case .failed(let reason):
            gate(title: "스킬을 불러오지 못했어요", message: reason, button: "다시 확인", action: .reload)
        }
    }

    @ViewBuilder private func detail(_ detail: SkillDetailState?) -> some View {
        if let detail {
            SkillDetailView(state: detail, send: model.send)
        } else {
            Text("왼쪽에서 스킬을 고르면 자세히 볼 수 있어요.")
                .foregroundStyle(palette.dim)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.room, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(palette.line, lineWidth: 1.5))
        }
    }

    private func gate(title: String, message: String, button: String, action: SkillMarketAction) -> some View {
        gate {
            VStack(spacing: 6) {
                Text(title).font(.system(size: 17, weight: .semibold))
                Text(message).foregroundStyle(palette.dim).multilineTextAlignment(.center).frame(maxWidth: 400)
                Button(button) { model.send(action) }
                    .buttonStyle(.hejo)
                    .fontWeight(.semibold)
                    .padding(.horizontal, 13).frame(height: 30)
                    .overlay(Capsule().strokeBorder(palette.line))
                    .padding(.top, 10)
                    .accessibilityIdentifier("skill.gate.action")
            }
        }
    }

    private func gate(@ViewBuilder _ inner: () -> some View) -> some View {
        inner()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.room, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(palette.line, lineWidth: 1.5))
    }
}

private struct SkillMarketHeader: View {
    let state: SkillMarketState
    let send: SkillSend
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 20) {
            Text("스킬 장터").font(.system(size: 20, weight: .bold)).accessibilityAddTraits(.isHeader)
            HStack(spacing: 4) {
                choice("둘러보기", id: "skill.tab.browse", selected: state.tab == .browse) { send(.selectTab(.browse)) }
                choice("설치됨", id: "skill.tab.library", selected: state.tab == .library) { send(.selectTab(.library)) }
            }
            Spacer(minLength: 8)
            HStack(spacing: 2) {
                choice("한국어", id: "skill.language.korean", selected: state.language == .korean) { send(.setLanguage(.korean)) }
                choice("원문", id: "skill.language.original", selected: state.language == .original) { send(.setLanguage(.original)) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("설명 언어")
            if let staff = state.selectedStaff { staffMenu(staff) }
        }
        .frame(height: 36)
        .disabled(state.phase != .ready)
    }

    private func choice(_ title: String, id: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .fontWeight(selected ? .semibold : .regular)
                .foregroundStyle(selected ? palette.accent : palette.ink)
                .padding(.horizontal, 11).frame(height: 32)
                .background(selected ? palette.accent.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.hejo)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    private func staffMenu(_ staff: SkillStaff) -> some View {
        Menu {
            ForEach(state.staff) { person in
                Button { send(.selectStaff(profile: person.profile)) } label: {
                    if person == staff { Label(person.name, systemImage: "checkmark") } else { Text(person.name) }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Text(state.tab == .browse ? "받을 직원" : "직원").font(.system(size: 12)).foregroundStyle(palette.dim)
                AvatarView(profile: staff.profile, name: staff.name, size: 22)
                Text(staff.name).fontWeight(.semibold).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(palette.dim)
            }
            .padding(.horizontal, 10).frame(height: 34)
            .background(palette.room, in: Capsule())
            .overlay(Capsule().strokeBorder(palette.line))
            .contentShape(Capsule())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("스킬을 받을 직원")
        .accessibilityValue(staff.name)
        .accessibilityIdentifier("skill.staff")
    }
}

private enum SkillMarketText {
    static func promptTitle(_ prompt: SkillPrompt?) -> String {
        switch prompt {
        case .replaceTopicText: "새 대화에 쓰던 글을 바꿀까요?"
        default: "쓰던 내용을 버릴까요?"
        }
    }
    static func promptMessage(_ prompt: SkillPrompt?) -> String {
        switch prompt {
        case .replaceTopicText: "쓰던 글은 사라지고 스킬 예시 문장으로 바뀌어요."
        default: "아직 저장하지 않은 내용은 되돌릴 수 없어요."
        }
    }
    static func promptConfirm(_ prompt: SkillPrompt?) -> String {
        switch prompt {
        case .replaceTopicText: "바꾸기"
        default: "버리기"
        }
    }
}
