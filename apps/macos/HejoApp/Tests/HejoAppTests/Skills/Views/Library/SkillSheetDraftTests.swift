// 창이 든 글의 규칙(핸드오프 4절 `새로 만들기`·`고치기·저장`·`직원에게 가르치기`, 5절 길이·잃지 않기).
// 한도 64·1,024·10만과 이름 규칙은 Hermes `tools/skill_manager_tool.py`의 값이다.
import Testing

@testable import HejoApp

@Suite("스킬 창의 글 규칙")
struct SkillSheetDraftTests {
    private static let editKind = SkillSheetState.Kind.edit(name: "pdf-tools", title: "PDF 도구", fromHub: true)

    private func valid() -> SkillSheetDraft {
        var draft = SkillSheetDraft()
        draft.create = SkillCreateDraft(name: "weekly-report", description: "주간 보고를 써요", category: "", body: "1. 회의록을 읽어요")
        return draft
    }

    @Test("Hermes 이름 규칙: 소문자·숫자로 시작하고 소문자·숫자·-·_·. 만")
    func nameRule() {
        for name in ["a", "0day", "weekly-report", "a.b_c-1"] { #expect(SkillSheetDraft.isValidName(name), "\(name)") }
        for name in ["", "-a", ".a", "_a", "Weekly", "a b", "보고", "a/b", "a!"] { #expect(!SkillSheetDraft.isValidName(name), "\(name)") }
    }

    @Test("빈 값이면 저장을 잠그고 이유를 알린다")
    func emptyValuesLock() {
        var draft = SkillSheetDraft()
        #expect(draft.lockReason(.create) == "이름을 적어 주세요")
        draft.create.name = "weekly-report"
        #expect(draft.lockReason(.create) == "설명을 적어 주세요")
        draft.create.description = "주간 보고를 써요"
        #expect(draft.lockReason(.create) == "본문을 적어 주세요")
        draft.create.body = " \n "
        #expect(draft.lockReason(.create) == "본문을 적어 주세요")
        draft.create.body = "1. 회의록을 읽어요"
        #expect(draft.lockReason(.create) == nil, "분류는 비워도 된다")
        #expect(SkillSheetDraft().lockReason(.teach) == "폴더, 주소, 글 가운데 하나는 넣어 주세요")
        #expect(SkillSheetDraft().lockReason(Self.editKind) == "내용을 적어 주세요")
    }

    @Test("규칙에 어긋난 이름·분류는 잠그고 규칙을 알린다")
    func invalidNameLocks() {
        var draft = valid()
        draft.create.name = "Weekly Report"
        #expect(draft.lockReason(.create) == "이름은 " + SkillSheetDraft.nameRule)
        #expect(draft.nameError == draft.lockReason(.create))
        draft = valid()
        draft.create.category = "my/category"
        #expect(draft.lockReason(.create) == "분류는 " + SkillSheetDraft.nameRule)
    }

    @Test("한도(이름 64·설명 1,024·본문 10만)를 넘으면 자르지 않고 넘은 수를 알리며 잠근다")
    func overLimitLocksWithoutCutting() {
        var draft = valid()
        draft.create.name = String(repeating: "a", count: 64)
        #expect(draft.lockReason(.create) == nil, "64자는 된다")
        draft.create.name = String(repeating: "a", count: 70)
        #expect(draft.lockReason(.create) == "이름이 6자 넘었어요")
        #expect(draft.create.name.count == 70)

        draft = valid()
        draft.create.description = String(repeating: "가", count: 1_024)
        #expect(draft.lockReason(.create) == nil, "1,024자는 된다")
        draft.create.description = String(repeating: "가", count: 1_027)
        #expect(draft.lockReason(.create) == "설명이 3자 넘었어요")
        #expect(draft.create.description.count == 1_027)

        draft = valid()
        draft.create.body = String(repeating: "x", count: 100_000)
        #expect(draft.lockReason(.create) == nil, "10만 자는 된다")
        #expect(draft.createPayload.body.count == 100_000, "10만 자를 그대로 넘긴다")
        draft.create.body = String(repeating: "x", count: 100_001)
        #expect(draft.lockReason(.create) == "본문이 1자 넘었어요")
        #expect(draft.create.body.count == 100_001)

        var edit = SkillSheetDraft()
        edit.edit = String(repeating: "x", count: 100_012)
        #expect(edit.lockReason(Self.editKind) == "내용이 12자 넘었어요")
        #expect(edit.edit.count == 100_012)
    }

    @Test("넘길 때 이름·설명·분류·폴더·주소는 앞뒤 공백만 떼고 본문과 글은 그대로다")
    func payloadKeepsBody() {
        var draft = SkillSheetDraft()
        draft.create = SkillCreateDraft(name: " weekly-report ", description: " 주간 보고 \n", category: " office ", body: "  들여쓴 줄\n")
        #expect(draft.lockReason(.create) == nil)
        #expect(draft.createPayload == SkillCreateDraft(name: "weekly-report", description: "주간 보고", category: "office", body: "  들여쓴 줄\n"))
        draft.teach = SkillTeachDraft(folder: " /srv/example/docs ", address: " https://example.com/guide ", text: " 글 \n")
        #expect(draft.teachPayload == SkillTeachDraft(folder: "/srv/example/docs", address: "https://example.com/guide", text: " 글 \n"))
    }

    @Test("가르치기는 셋 중 하나만 있어도 열린다")
    func teachNeedsOne() {
        for teach in [SkillTeachDraft(folder: "/srv/example"), SkillTeachDraft(address: "https://example.com"), SkillTeachDraft(text: "이렇게 해요")] {
            var draft = SkillSheetDraft()
            draft.teach = teach
            #expect(draft.lockReason(.teach) == nil)
        }
        var blank = SkillSheetDraft()
        blank.teach = SkillTeachDraft(folder: "  ", address: "\n", text: " ")
        #expect(blank.lockReason(.teach) != nil, "공백뿐이면 빈 것이다")
    }

    @Test("고치기 원문은 처음 도착할 때만 칸을 채우고 쓰던 글을 덮지 않는다")
    func originalFillsOnce() {
        var state = SkillSheetState(kind: Self.editKind, staffName: "보라", loadPhase: .loading)
        var draft = SkillSheetDraft()
        draft.receive(state)
        #expect(draft.edit.isEmpty)

        state.loadPhase = .ready
        state.original = "---\nname: pdf-tools\n---\n본문"
        draft.receive(state)
        #expect(draft.edit == state.original)
        #expect(draft.lockReason(Self.editKind) == "고친 내용이 없어요")

        draft.edit += "\n한 줄 더"
        let written = draft.edit
        state.original = "서버에서 다시 읽은 글"
        state.error = "저장하지 못했어요"
        draft.receive(state)
        state.saving = true
        draft.receive(state)
        #expect(draft.edit == written)
        #expect(draft.lockReason(Self.editKind) == nil)

        var other = SkillSheetDraft()
        other.receive(SkillSheetState(kind: .create, staffName: "보라", original: "엉뚱한 값"))
        #expect(other.edit.isEmpty, "고치기가 아니면 채우지 않는다")
    }

    @Test("처음 값과 달라지면 dirty 참, 같아지면 거짓을 한 번씩만 알린다")
    func dirtyReportsOnlyChanges() {
        var draft = SkillSheetDraft()
        #expect(draft.dirtyChange(.create) == nil, "처음에는 알리지 않는다")
        draft.create.name = "a"
        #expect(draft.dirtyChange(.create) == true)
        draft.create.name = "ab"
        #expect(draft.dirtyChange(.create) == nil, "같은 값을 거듭 알리지 않는다")
        draft.create.name = ""
        #expect(draft.dirtyChange(.create) == false)

        var teach = SkillSheetDraft()
        teach.teach.address = "https://example.com"
        #expect(teach.dirtyChange(.teach) == true)
        teach.teach.address = ""
        #expect(teach.dirtyChange(.teach) == false)

        var edit = SkillSheetDraft()
        edit.receive(SkillSheetState(kind: Self.editKind, staffName: "보라", original: "원문"))
        #expect(edit.dirtyChange(Self.editKind) == nil, "원문으로 채운 것은 쓰던 글이 아니다")
        edit.edit = "원문!"
        #expect(edit.dirtyChange(Self.editKind) == true)
        edit.edit = "원문"
        #expect(edit.dirtyChange(Self.editKind) == false)
    }
}
