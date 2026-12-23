// 새로 만들기·고치기·가르치기 창(핸드오프 4절 표, 5절 `잃지 않기`).
// 실제 창에 띄워 버튼의 Action, 잠금 이유, 저장 실패·저장 중·값 갱신 뒤에도 남는 글을 본다.
import AppKit
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
@Suite("스킬 새로 만들기·고치기·가르치기 창", .serialized, .skillWindow)
struct SkillEditorSheetTests {
    private static let editKind = SkillSheetState.Kind.edit(name: "pdf-tools", title: "PDF 도구", fromHub: true)
    private static let dirty = SkillMarketAction.draftChanged(id: "sheet", dirty: true)
    private static let clean = SkillMarketAction.draftChanged(id: "sheet", dirty: false)

    private func show(_ box: SkillLibraryBox<SkillSheetState>, _ log: SkillLibraryLog,
                      seed: SkillLibraryBox<SkillSheetDraft> = SkillLibraryBox(SkillSheetDraft()),
                      dark: Bool = true, pickFolder: @escaping @MainActor () -> String? = { nil }) -> NSWindow {
        SkillLibraryStage.show(size: CGSize(width: 600, height: 680), dark: dark) {
            SkillEditorSheet(state: box.value, send: { log.record($0) }, seed: seed.value, pickFolder: pickFolder)
        }
    }

    private func validSeed() -> SkillSheetDraft {
        var draft = SkillSheetDraft()
        draft.create = SkillCreateDraft(name: "weekly-report", description: "주간 보고를 써요", category: "", body: "1. 회의록을 읽어요")
        return draft
    }

    private func reason(_ window: NSWindow) async throws -> String {
        SkillLibraryStage.text(try await SkillLibraryStage.node(window, "skill.sheet.reason"))
    }

    // MARK: 새로 만들기

    @Test("새로 만들기: 빈 창은 이유와 함께 잠기고 이름 규칙을 안내한다")
    func createStartsLocked() async throws {
        let box = SkillLibraryBox(SkillSheetState(kind: .create, staffName: "보라"))
        let log = SkillLibraryLog()
        let window = show(box, log)
        defer { RowInteraction.close(window) }

        let submit = try await SkillLibraryStage.node(window, "skill.sheet.submit")
        #expect(!SkillLibraryStage.isEnabled(submit))
        #expect(try await reason(window) == "이름을 적어 주세요")
        #expect(submit.help == "이름을 적어 주세요")
        await SkillClick.click(window, submit)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(log.actions.isEmpty, "잠긴 버튼은 보내지 않고, 빈 창은 쓰던 글이 없다")
        #expect(SkillSheetDraft.nameRule.contains("소문자") && SkillSheetDraft.nameRule.contains("-·_·."))
    }

    @Test("새로 만들기: 쓴 글은 저장 중·저장 실패·바깥 값 갱신에도 남고, 만들기는 그 글로 한 번 간다")
    func createKeepsTextAndSendsOnce() async throws {
        let box = SkillLibraryBox(SkillSheetState(kind: .create, staffName: "보라"))
        let seed = SkillLibraryBox(validSeed())
        let log = SkillLibraryLog()
        let window = show(box, log, seed: seed)
        defer { RowInteraction.close(window) }

        _ = await waitUntil(timeout: .seconds(5)) { !log.actions.isEmpty }
        #expect(log.actions == [Self.dirty], "쓴 글이 있다고 한 번 알린다")

        box.value.saving = true
        _ = await waitUntil(timeout: .seconds(5)) {
            RowInteraction.find(window, identifier: "skill.sheet.submit").first.map { !SkillLibraryStage.isEnabled($0) } ?? false
        }
        let saving = try await SkillLibraryStage.node(window, "skill.sheet.submit")
        #expect(!SkillLibraryStage.isEnabled(saving))
        #expect(try await reason(window) == "저장하는 중이에요")
        await SkillClick.click(window, saving)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(log.actions == [Self.dirty], "저장 중에는 다시 보내지 않는다")

        // 저장 실패. 바깥에서 주는 처음 값이 달라져도 화면이 든 글이 원본이다.
        box.value.saving = false
        box.value.error = "같은 이름의 스킬이 이미 있어요"
        box.value.staffName = "보라 2"
        seed.value = SkillSheetDraft()
        #expect(SkillLibraryStage.text(try await SkillLibraryStage.node(window, "skill.sheet.error")) == "같은 이름의 스킬이 이미 있어요")
        _ = await waitUntil(timeout: .seconds(5)) {
            RowInteraction.find(window, identifier: "skill.sheet.submit").first.map(SkillLibraryStage.isEnabled) ?? false
        }
        #expect(!SkillLibraryStage.exists(window, "skill.sheet.reason"), "보낼 수 있으면 이유 글이 없다")

        try await SkillLibraryStage.press(window, "skill.sheet.submit")
        _ = await waitUntil(timeout: .seconds(5)) { log.actions.count >= 2 }
        #expect(log.actions == [Self.dirty, .create(validSeed().create)])
    }

    @Test("새로 만들기: 한도를 넘으면 넘은 수를 보이며 잠근다")
    func createOverLimitLocks() async throws {
        var over = validSeed()
        over.create.name = String(repeating: "a", count: 70)
        let box = SkillLibraryBox(SkillSheetState(kind: .create, staffName: "보라"))
        let log = SkillLibraryLog()
        let window = show(box, log, seed: SkillLibraryBox(over))
        defer { RowInteraction.close(window) }

        let submit = try await SkillLibraryStage.node(window, "skill.sheet.submit")
        #expect(!SkillLibraryStage.isEnabled(submit))
        #expect(try await reason(window) == "이름이 6자 넘었어요")
        await SkillClick.click(window, submit)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(!log.actions.contains { if case .create = $0 { true } else { false } })
    }

    // MARK: 고치기

    @Test("고치기: 원문이 처음 올 때만 채우고, 쓴 글은 저장 실패와 다시 온 원문에도 남아 그대로 저장된다")
    func editFillsOnceAndKeepsText() async throws {
        let box = SkillLibraryBox(SkillSheetState(kind: Self.editKind, staffName: "보라", loadPhase: .loading))
        let log = SkillLibraryLog()
        let window = show(box, log)
        defer { RowInteraction.close(window) }

        #expect(SkillLibraryStage.text(try await SkillLibraryStage.node(window, "skill.sheet.hubWarning")) == "고치면 이 스킬은 업데이트에서 빠져요")
        _ = try await SkillLibraryStage.node(window, "skill.sheet.loading")
        #expect(!SkillLibraryStage.isEnabled(try await SkillLibraryStage.node(window, "skill.sheet.submit")))
        #expect(try await reason(window) == "원문을 불러오는 중이에요")

        let original = "---\nname: pdf-tools\ndescription: PDF를 다뤄요\n---\n본문"
        box.value.original = original
        box.value.loadPhase = .ready
        _ = await waitUntil(timeout: .seconds(5)) { !SkillLibraryStage.exists(window, "skill.sheet.loading") }
        #expect(try await reason(window) == "고친 내용이 없어요")
        #expect(log.actions.isEmpty, "원문을 채운 것은 쓰던 글이 아니다")

        try SkillLibraryStage.type(window, "\n한 줄 더")
        _ = await waitUntil(timeout: .seconds(5)) { !log.actions.isEmpty }
        #expect(log.actions == [Self.dirty])

        box.value.saving = true
        try? await Task.sleep(for: .milliseconds(100))
        box.value.saving = false
        box.value.error = "저장하지 못했어요"
        box.value.original = "서버에서 다시 읽은 글"
        #expect(SkillLibraryStage.text(try await SkillLibraryStage.node(window, "skill.sheet.error")) == "저장하지 못했어요")
        _ = await waitUntil(timeout: .seconds(5)) {
            RowInteraction.find(window, identifier: "skill.sheet.submit").first.map(SkillLibraryStage.isEnabled) ?? false
        }

        try await SkillLibraryStage.press(window, "skill.sheet.submit")
        _ = await waitUntil(timeout: .seconds(5)) { log.actions.count >= 2 }
        #expect(log.actions == [Self.dirty, .saveEdit(original + "\n한 줄 더")])
    }

    @Test("고치기: 장터에서 받지 않은 스킬에는 업데이트 안내가 없고, 원문을 못 읽으면 이유와 함께 잠근다")
    func editWithoutHubAndLoadFailure() async throws {
        let kind = SkillSheetState.Kind.edit(name: "weekly-report", title: "주간 보고", fromHub: false)
        let box = SkillLibraryBox(SkillSheetState(kind: kind, staffName: "보라", loadPhase: .failed("연결이 끊겼어요")))
        let log = SkillLibraryLog()
        let window = show(box, log)
        defer { RowInteraction.close(window) }

        let failed = SkillLibraryStage.text(try await SkillLibraryStage.node(window, "skill.sheet.loadFailed"))
        #expect(failed.contains("원문을 불러오지 못했어요") && failed.contains("연결이 끊겼어요"))
        #expect(!SkillLibraryStage.exists(window, "skill.sheet.hubWarning"))
        let submit = try await SkillLibraryStage.node(window, "skill.sheet.submit")
        #expect(!SkillLibraryStage.isEnabled(submit))
        #expect(try await reason(window) == "원문을 불러오지 못해 저장할 수 없어요")
    }

    // MARK: 가르치기

    @Test("가르치기: 셋 다 비면 이유와 함께 잠기고, 폴더를 고르면 열려 teach가 한 번 간다")
    func teachLocksUntilSomethingGiven() async throws {
        let box = SkillLibraryBox(SkillSheetState(kind: .teach, staffName: "보라"))
        let log = SkillLibraryLog()
        let asks = SkillLibraryBox(0)
        var asked: Int { asks.value }
        let window = show(box, log) {
            asks.value += 1
            return asks.value == 1 ? nil : "/srv/example/docs"
        }
        defer { RowInteraction.close(window) }

        let submit = try await SkillLibraryStage.node(window, "skill.sheet.submit")
        #expect(!SkillLibraryStage.isEnabled(submit))
        #expect(try await reason(window) == "폴더, 주소, 글 가운데 하나는 넣어 주세요")
        #expect(SkillLibraryStage.text(try await SkillLibraryStage.node(window, "skill.sheet.folderNote")) == "서버에 있는 폴더만 직원이 볼 수 있어요")
        await SkillClick.click(window, submit)

        // 고르기를 취소하면 그대로다.
        try await SkillLibraryStage.press(window, "skill.sheet.pickFolder")
        _ = await waitUntil(timeout: .seconds(5)) { asked == 1 }
        try? await Task.sleep(for: .milliseconds(150))
        #expect(log.actions.isEmpty)

        try await SkillLibraryStage.press(window, "skill.sheet.pickFolder")
        _ = await waitUntil(timeout: .seconds(5)) { !log.actions.isEmpty }
        #expect(asked == 2)
        #expect(log.actions == [Self.dirty])
        _ = await waitUntil(timeout: .seconds(5)) {
            RowInteraction.find(window, identifier: "skill.sheet.submit").first.map(SkillLibraryStage.isEnabled) ?? false
        }
        #expect(!SkillLibraryStage.exists(window, "skill.sheet.reason"), "보낼 수 있으면 이유 글이 없다")

        try await SkillLibraryStage.press(window, "skill.sheet.submit")
        _ = await waitUntil(timeout: .seconds(5)) { log.actions.count >= 2 }
        #expect(log.actions == [Self.dirty, .teach(SkillTeachDraft(folder: "/srv/example/docs"))])
    }

    @Test("가르치기: 쓴 글을 다 지우면 dirty 거짓을 알린다")
    func typingReportsDirtyBothWays() async throws {
        let box = SkillLibraryBox(SkillSheetState(kind: .teach, staffName: "보라"))
        let log = SkillLibraryLog()
        let window = show(box, log)
        defer { RowInteraction.close(window) }
        _ = try await SkillLibraryStage.node(window, "skill.sheet.submit")

        try SkillLibraryStage.type(window, "가")
        _ = await waitUntil(timeout: .seconds(5)) { log.actions.count >= 1 }
        try SkillLibraryStage.type(window, "나")
        try? await Task.sleep(for: .milliseconds(150))
        #expect(log.actions == [Self.dirty], "같은 값을 거듭 알리지 않는다")

        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        _ = await waitUntil(timeout: .seconds(5)) { log.actions.count >= 2 }
        #expect(log.actions == [Self.dirty, Self.clean])
    }

    // MARK: 닫기

    @Test("닫기 버튼 둘과 Esc는 closeSheet를 한 번씩 보낸다(되묻기는 모델이 한다)")
    func closing() async throws {
        let box = SkillLibraryBox(SkillSheetState(kind: .create, staffName: "보라"))
        let log = SkillLibraryLog()
        let window = show(box, log)
        defer { RowInteraction.close(window) }

        try await SkillLibraryStage.press(window, "skill.sheet.close")
        _ = await waitUntil(timeout: .seconds(5)) { log.actions.count >= 1 }
        #expect(log.actions == [.closeSheet])
        try await SkillLibraryStage.press(window, "skill.sheet.cancel")
        _ = await waitUntil(timeout: .seconds(5)) { log.actions.count >= 2 }
        #expect(log.actions == [.closeSheet, .closeSheet])
        try SkillLibraryStage.escape(window)
        _ = await waitUntil(timeout: .seconds(5)) { log.actions.count >= 3 }
        try? await Task.sleep(for: .milliseconds(150))
        #expect(log.actions == [.closeSheet, .closeSheet, .closeSheet])
    }

    @Test("세 창이 어두운·밝은 화면으로 그려진다")
    func rendersBothThemes() async throws {
        var teach = SkillSheetDraft()
        teach.teach = SkillTeachDraft(folder: "/srv/example/docs", address: "https://example.com/guide", text: "보고서는 표로 정리해요.")
        let cases: [(String, SkillSheetState, SkillSheetDraft)] = [
            ("create", SkillSheetState(kind: .create, staffName: "보라", error: "같은 이름의 스킬이 이미 있어요"), validSeed()),
            ("edit", SkillSheetState(kind: Self.editKind, staffName: "보라",
                                     original: "---\nname: pdf-tools\ndescription: PDF를 다뤄요\n---\n\n# PDF 도구\n\n1. 파일을 받아요\n2. 합치거나 나눠요"), SkillSheetDraft()),
            ("teach", SkillSheetState(kind: .teach, staffName: "보라"), teach),
        ]
        for dark in [true, false] {
            for (name, state, seed) in cases {
                let window = show(SkillLibraryBox(state), SkillLibraryLog(), seed: SkillLibraryBox(seed), dark: dark)
                defer { RowInteraction.close(window) }
                _ = try await SkillLibraryStage.node(window, "skill.sheet.submit")
                let rep = try SkillLibraryStage.snapshot(window, name: "sheet-\(name)-\(dark ? "dark" : "light")")
                #expect(rep.pixelsWide > 0 && rep.pixelsHigh > 0)
            }
        }
    }
}
