// 새로 만들기·고치기·가르치기 창. 쓴 글은 이 화면이 들고, 모델에는 쓰던 글이 있는지(`draftChanged`)와 저장할 때의 값만 넘긴다.
import AppKit
import SwiftUI

/// 폴더 고르기. 시험은 `SkillEditorSheet`에 다른 함수를 넣는다.
@MainActor
enum SkillFolderPanel {
    static func pick() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "고르기"
        panel.message = "직원에게 보여 줄 폴더를 골라 주세요"
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
}

struct SkillEditorSheet: View {
    let state: SkillSheetState
    let send: SkillSend
    let pickFolder: @MainActor () -> String?
    @Environment(\.palette) private var palette
    @Local private var draft: SkillSheetDraft

    /// `seed`는 처음 한 번만 쓰인다. 그 뒤에는 화면이 든 글이 원본이다.
    init(state: SkillSheetState, send: @escaping SkillSend, seed: SkillSheetDraft = SkillSheetDraft(),
         pickFolder: @escaping @MainActor () -> String? = SkillFolderPanel.pick) {
        self.state = state
        self.send = send
        self.pickFolder = pickFolder
        var first = seed
        first.receive(state)
        _draft = Local(wrappedValue: first)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            VStack(alignment: .leading, spacing: 12) {
                switch state.kind {
                case .create: createFields
                case .edit(_, _, let fromHub): editFields(fromHub: fromHub)
                case .teach: teachFields
                }
                if let error = state.error, !error.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11))
                        Text(error).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(SkillLibraryStyle.error(palette))
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("skill.sheet.error")
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 14)
            footer
        }
        .frame(width: 560)
        .background(palette.cardBackground)
        .foregroundStyle(palette.cardInk)
        .onAppear { reportDirty() }
        .onChange(of: draft) { _, _ in reportDirty() }
        .onChange(of: state) { _, new in draft.receive(new) }
    }

    private func reportDirty() {
        if let dirty = draft.dirtyChange(state.kind) { send(.draftChanged(id: "sheet", dirty: dirty)) }
    }

    // MARK: 머리와 바닥

    private var title: String {
        switch state.kind {
        case .create: "새 스킬 만들기"
        case .edit(_, let title, _): "\(title) 고치기"
        case .teach: "직원에게 가르치기"
        }
    }

    private var subtitle: String {
        let who = state.staffName.isEmpty ? "직원" : "\(state.staffName) 직원"
        switch state.kind {
        case .create: return "\(who)이 쓸 스킬을 직접 적어요. 새 대화부터 쓸 수 있어요."
        case .edit(let name, _, _): return "\(who)의 \(name) 원문이에요."
        case .teach: return "폴더, 주소, 글을 모아 \(who)의 새 대화에 요청문을 채워요. 보내기 전에 고칠 수 있어요."
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 16, weight: .bold)).lineLimit(1)
                Text(subtitle).font(.system(size: 12.5)).foregroundStyle(palette.cardSubtle)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button { send(.closeSheet) } label: {
                Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.cardSubtle).frame(width: 26, height: 26)
            }
            .buttonStyle(.hejo)
            .help("닫기 (Esc)")
            .accessibilityLabel("닫기")
            .accessibilityIdentifier("skill.sheet.close")
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 14)
    }

    /// 누를 수 없는 이유. 누를 수 있으면 `nil`.
    private var lockReason: String? {
        if state.saving { return isTeach ? "새 대화에 채우는 중이에요" : "저장하는 중이에요" }
        if case .edit = state.kind {
            switch state.loadPhase {
            case .idle, .loading: return "원문을 불러오는 중이에요"
            case .failed: return "원문을 불러오지 못해 저장할 수 없어요"
            case .ready: break
            }
        }
        return draft.lockReason(state.kind)
    }

    private var isTeach: Bool { state.kind == .teach }

    private var primaryTitle: String {
        if state.saving { return isTeach ? "채우는 중" : "저장 중" }
        switch state.kind {
        case .create: return "만들기"
        case .edit: return "저장"
        case .teach: return "새 대화에 채우기"
        }
    }

    private func submit() {
        guard lockReason == nil else { return }
        switch state.kind {
        case .create: send(.create(draft.createPayload))
        case .edit: send(.saveEdit(draft.edit))
        case .teach: send(.teach(draft.teachPayload))
        }
    }

    private var footer: some View {
        let reason = lockReason
        return HStack(spacing: 8) {
            Text(reason ?? "")
                .font(.system(size: 12.5))
                .foregroundStyle(palette.cardSubtle)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("skill.sheet.reason")
            Button { send(.closeSheet) } label: {
                Text("닫기").font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 14).frame(height: 36)
                    .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(palette.agentBubbleBorder, lineWidth: 1))
            }
            .buttonStyle(.hejo)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("닫기")
            .accessibilityIdentifier("skill.sheet.cancel")
            Button { submit() } label: {
                HStack(spacing: 6) {
                    if state.saving { ProgressView().controlSize(.mini) }
                    Text(primaryTitle).font(.system(size: 14, weight: .bold))
                }
                .foregroundStyle(reason == nil ? TerminalPalette.amberInk : palette.cardSubtle)
                .padding(.horizontal, 18)
                .frame(minWidth: 96)
                .frame(height: 36)
                .background(reason == nil ? Color(hex: 0xF2B01E) : palette.composerHover, in: RoundedRectangle(cornerRadius: 11))
            }
            .buttonStyle(.hejo)
            .disabled(reason != nil)
            .help(reason ?? "")
            .accessibilityLabel(primaryTitle)
            .accessibilityHint(reason ?? "")
            .accessibilityIdentifier("skill.sheet.submit")
        }
        .padding(12)
        .overlay(alignment: .top) { Rectangle().fill(palette.cardBorder).frame(height: 1) }
    }

    // MARK: 새로 만들기

    @ViewBuilder private var createFields: some View {
        SkillInputField(kind: .singleLine, label: "이름", text: $draft.create.name, placeholder: "예: weekly-report",
                        help: SkillSheetDraft.nameRule, error: draft.nameError, limit: SkillSheetDraft.nameLimit,
                        accessibilityID: "skill.sheet.name", autofocus: true,
                        onSubmit: {}, onCancel: { send(.closeSheet) })
        SkillInputField(kind: .multiLine(minHeight: 44), label: "설명", text: $draft.create.description,
                        placeholder: "언제 쓰는 스킬인지 한두 문장으로 적어 주세요",
                        help: "직원이 이 설명을 보고 스킬을 꺼내 써요", limit: SkillSheetDraft.descriptionLimit,
                        accessibilityID: "skill.sheet.description", onCancel: { send(.closeSheet) })
        SkillInputField(kind: .singleLine, label: "분류 (선택)", text: $draft.create.category, placeholder: "예: productivity",
                        help: "비워 두면 분류 없이 만들어요", error: draft.categoryError, limit: SkillSheetDraft.nameLimit,
                        accessibilityID: "skill.sheet.category", onCancel: { send(.closeSheet) })
        SkillInputField(kind: .multiLine(minHeight: 150), label: "본문", text: $draft.create.body,
                        placeholder: "직원이 따라 할 순서와 주의할 점을 적어 주세요",
                        limit: SkillSheetDraft.bodyLimit, accessibilityID: "skill.sheet.body",
                        onCancel: { send(.closeSheet) })
    }

    // MARK: 고치기

    @ViewBuilder private func editFields(fromHub: Bool) -> some View {
        if fromHub {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: "exclamationmark.circle.fill").font(.system(size: 12))
                Text("고치면 이 스킬은 업데이트에서 빠져요").font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
            }
            .foregroundStyle(SkillLibraryStyle.accentInk(palette))
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(palette.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("skill.sheet.hubWarning")
        }
        switch state.loadPhase {
        case .idle, .loading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("원문을 불러오는 중이에요").font(.system(size: 13)).foregroundStyle(palette.cardSubtle)
            }
            .frame(maxWidth: .infinity, minHeight: 320)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("skill.sheet.loading")
        case .failed(let reason):
            VStack(spacing: 4) {
                Text("원문을 불러오지 못했어요").font(.system(size: 14, weight: .semibold))
                if !reason.isEmpty {
                    Text(reason).font(.system(size: 12.5)).foregroundStyle(palette.cardSubtle).multilineTextAlignment(.center)
                }
                Text("닫았다가 다시 열어 주세요.").font(.system(size: 12.5)).foregroundStyle(palette.cardSubtle)
            }
            .frame(maxWidth: .infinity, minHeight: 320)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("skill.sheet.loadFailed")
        case .ready:
            SkillInputField(kind: .multiLine(minHeight: 320), label: "스킬 원문", text: $draft.edit,
                            help: "맨 위 --- 사이의 이름과 설명은 지우지 마세요", limit: SkillSheetDraft.bodyLimit,
                            accessibilityID: "skill.sheet.edit", autofocus: true, onCancel: { send(.closeSheet) })
        }
    }

    // MARK: 가르치기

    @ViewBuilder private var teachFields: some View {
        HStack(alignment: .bottom, spacing: 8) {
            SkillInputField(kind: .singleLine, label: "폴더", text: $draft.teach.folder,
                            placeholder: "폴더를 끌어다 놓거나 경로를 적어 주세요",
                            accessibilityID: "skill.sheet.folder", autofocus: true, acceptsFolder: true, showsFolderButton: false,
                            onCancel: { send(.closeSheet) })
            VStack(spacing: 0) {
                Button {
                    if let path = pickFolder() { draft.teach.folder = path }
                } label: {
                    SkillLibraryPill(title: "고르기", symbol: "folder")
                }
                .buttonStyle(.hejo)
                .help("이 Mac에서 폴더를 골라요. 서버에 있는 폴더만 직원이 볼 수 있어요")
                .accessibilityLabel("폴더 고르기")
                .accessibilityIdentifier("skill.sheet.pickFolder")
            }
        }
        // 고른 경로는 이 Mac의 것이지만 읽는 쪽은 서버의 직원이라 늘 보이게 적는다.
        Text("서버에 있는 폴더만 직원이 볼 수 있어요")
            .font(.system(size: 12))
            .foregroundStyle(SkillLibraryStyle.accentInk(palette))
            .accessibilityIdentifier("skill.sheet.folderNote")
        SkillInputField(kind: .singleLine, label: "주소", text: $draft.teach.address, placeholder: "https://example.com/guide",
                        help: "직원이 읽을 웹 문서 주소예요", accessibilityID: "skill.sheet.address",
                        onCancel: { send(.closeSheet) })
        SkillInputField(kind: .multiLine(minHeight: 140), label: "글", text: $draft.teach.text,
                        placeholder: "가르칠 내용을 적거나 붙여 넣어 주세요",
                        accessibilityID: "skill.sheet.text", onCancel: { send(.closeSheet) })
    }
}
