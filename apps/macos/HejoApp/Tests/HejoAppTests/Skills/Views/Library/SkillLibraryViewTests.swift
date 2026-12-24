// 설치됨 화면(핸드오프 4절 표: 켜기·끄기, 업데이트 확인, 모두 업데이트, 새로 만들기, 직원에게 가르치기).
// 실제 창에 띄워 버튼마다 맞는 Action이 한 번 가는지, 상태마다 무엇이 보이는지 본다.
import AppKit
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
@Suite("스킬 장터 설치됨 화면", .serialized, .oneWindow)
struct SkillLibraryViewTests {
    private static let size = CGSize(width: 900, height: 560)

    private func show(_ box: SkillLibraryBox<SkillLibraryState>, _ log: SkillLibraryLog,
                      size: CGSize = SkillLibraryViewTests.size, dark: Bool = true) -> NSWindow {
        SkillLibraryStage.show(size: size, dark: dark) {
            SkillLibraryView(state: box.value) { log.record($0) }.padding(16)
        }
    }

    @Test("버튼마다 맞는 Action이 한 번 간다")
    func everyButtonSendsOnce() async throws {
        let box = SkillLibraryBox(SkillLibrarySample.state())
        let log = SkillLibraryLog()
        let window = show(box, log)
        defer { RowInteraction.close(window) }

        let steps: [(String, SkillMarketAction)] = [
            ("skill.library.create", .openCreate),
            ("skill.library.teach", .openTeach),
            ("skill.library.checkUpdates", .checkUpdates),
            ("skill.library.updateAll", .updateAll),
            ("skill.library.filter.hub", .selectFilter("hub")),
            ("skill.library.filter.all", .selectFilter("")),
            ("skill.library.row.\(SkillLibrarySample.pdf.id)", .select(itemID: SkillLibrarySample.pdf.id)),
            ("skill.library.row.\(SkillLibrarySample.plan.id)", .select(itemID: SkillLibrarySample.plan.id)),
            ("skill.library.toggle.\(SkillLibrarySample.workspace.id)", .setEnabled(itemID: SkillLibrarySample.workspace.id, false)),
            ("skill.library.toggle.\(SkillLibrarySample.pdf.id)", .setEnabled(itemID: SkillLibrarySample.pdf.id, true)),
        ]
        var expected: [SkillMarketAction] = []
        for (identifier, action) in steps {
            try await SkillLibraryStage.press(window, identifier)
            expected.append(action)
            let count = expected.count
            _ = await waitUntil(timeout: .seconds(5)) { log.actions.count >= count }
            #expect(log.actions == expected, "\(identifier)")
        }
    }

    @Test("스위치는 줄을 열지 않고, 진행 중인 스위치는 눌러도 보내지 않으며 이유를 알린다")
    func toggleIsSeparateAndGuarded() async throws {
        let box = SkillLibraryBox(SkillLibrarySample.state())
        let log = SkillLibraryLog()
        let window = show(box, log)
        defer { RowInteraction.close(window) }

        let busy = try await SkillLibraryStage.node(window, "skill.library.toggle.\(SkillLibrarySample.weekly.id)")
        #expect(!SkillLibraryStage.isEnabled(busy))
        #expect(busy.help?.contains("바꾸는 중") == true)
        await SkillClick.click(window, busy)
        await SkillClick.click(window, busy)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(log.actions.isEmpty, "진행 중에는 요청도, 줄 열기도 가지 않는다")

        #expect(!SkillLibraryStage.exists(window, "skill.library.toggle.\(SkillLibrarySample.plan.id)"), "켜고 끌 수 없는 줄에는 스위치가 없다")

        let on = try await SkillLibraryStage.node(window, "skill.library.toggle.\(SkillLibrarySample.workspace.id)")
        #expect(on.value == "켜짐")
        let off = try await SkillLibraryStage.node(window, "skill.library.toggle.\(SkillLibrarySample.pdf.id)")
        #expect(off.value == "꺼짐")
        let row = try await SkillLibraryStage.node(window, "skill.library.row.\(SkillLibrarySample.workspace.id)")
        #expect(row.frame.contains(CGPoint(x: on.frame.midX, y: on.frame.midY)), "스위치는 줄 위에 놓인다")
        await SkillClick.click(window, on)
        _ = await waitUntil(timeout: .seconds(5)) { !log.actions.isEmpty }
        try? await Task.sleep(for: .milliseconds(150))
        #expect(log.actions == [.setEnabled(itemID: SkillLibrarySample.workspace.id, false)], "스위치를 눌러도 줄 열기는 가지 않는다")
    }

    @Test("줄에 제목·영어 이름·설명과 새 판·보관 표시가 있다")
    func rowShowsMarks() async throws {
        let box = SkillLibraryBox(SkillLibrarySample.state())
        let window = show(box, SkillLibraryLog())
        defer { RowInteraction.close(window) }

        let workspace = try await SkillLibraryStage.node(window, "skill.library.row.\(SkillLibrarySample.workspace.id)")
        let workspaceText = workspace.label ?? ""
        for part in ["구글 워크스페이스", "google-workspace", "메일과 일정, 문서를 대신 다뤄요", "새 판"] {
            #expect(workspaceText.contains(part), "\(part)")
        }
        #expect(!workspaceText.contains("보관"))
        #expect(workspace.isSelected, "고른 줄")

        let pdf = try await SkillLibraryStage.node(window, "skill.library.row.\(SkillLibrarySample.pdf.id)")
        #expect(pdf.label?.contains("보관") == true)
        #expect(pdf.label?.contains("새 판") == false)
        #expect(!pdf.isSelected)

        let weekly = try await SkillLibraryStage.node(window, "skill.library.row.\(SkillLibrarySample.weekly.id)")
        #expect(weekly.label?.contains("Write the weekly report") == true, "번역할 수 없어도 원문 설명이 보인다")

        let all = SkillLibraryStage.allText(window)
        for title in ["장터에서 받음", "직원이 익힘", "기본 제공"] { #expect(all.contains(title), "묶음 제목 \(title)") }
    }

    @Test("업데이트 상태마다 문구가 있다")
    func updateTexts() {
        #expect(SkillLibraryView.updateText(.unknown) == "새 판이 있는지 아직 확인하지 않았어요")
        #expect(SkillLibraryView.updateText(.checking) == "새 판이 있는지 확인하는 중이에요")
        #expect(SkillLibraryView.updateText(.checked(0)) == "모두 최신이에요")
        #expect(SkillLibraryView.updateText(.checked(3)) == "새 판이 3개 있어요")
        #expect(SkillLibraryView.updateText(.updating) == "업데이트하는 중이에요")
        #expect(SkillLibraryView.updateText(.failed("새 판을 확인하지 못했어요. 서버가 답하지 않아요")) == "새 판을 확인하지 못했어요. 서버가 답하지 않아요",
                "모델이 준 문장을 그대로 보인다")
        #expect(SkillLibraryView.updateText(.failed("")) == "업데이트를 확인하지 못했어요")
    }

    @Test("업데이트 상태에 따라 버튼이 바뀐다: 새 판이 있을 때만 모두 업데이트, 진행 중에는 잠금, 실패는 다시 확인")
    func updateStatesInWindow() async throws {
        let box = SkillLibraryBox(SkillLibrarySample.state(updates: .checked(2)))
        let log = SkillLibraryLog()
        let window = show(box, log)
        defer { RowInteraction.close(window) }

        let all = try await SkillLibraryStage.node(window, "skill.library.updateAll")
        #expect(all.label == "모두 업데이트 2개")
        var status = SkillLibraryStage.text(try await SkillLibraryStage.node(window, "skill.library.updates.status"))
        #expect(status.contains("새 판이 2개 있어요"))
        #expect(status.contains("직접 고친 스킬은 건너뛰어요"))

        for quiet in [SkillUpdateState.unknown, .checked(0)] {
            box.value.updates = quiet
            _ = await waitUntil(timeout: .seconds(5)) { !SkillLibraryStage.exists(window, "skill.library.updateAll") }
            #expect(!SkillLibraryStage.exists(window, "skill.library.updateAll"), "\(quiet)")
            _ = await waitUntil(timeout: .seconds(5)) {
                RowInteraction.find(window, identifier: "skill.library.updates.status").first
                    .map { SkillLibraryStage.text($0).contains(SkillLibraryView.updateText(quiet)) } ?? false
            }
            status = SkillLibraryStage.text(try await SkillLibraryStage.node(window, "skill.library.updates.status"))
            #expect(status.contains(SkillLibraryView.updateText(quiet)))
            #expect(!status.contains("건너뛰어요"))
        }

        box.value.updates = .checking
        _ = await waitUntil(timeout: .seconds(5)) {
            RowInteraction.find(window, identifier: "skill.library.checkUpdates").first.map { !SkillLibraryStage.isEnabled($0) } ?? false
        }
        let checking = try await SkillLibraryStage.node(window, "skill.library.checkUpdates")
        #expect(!SkillLibraryStage.isEnabled(checking))
        #expect(checking.help == "새 판이 있는지 확인하는 중이에요", "잠긴 이유")
        await SkillClick.click(window, checking)

        box.value.updates = .updating
        _ = await waitUntil(timeout: .seconds(5)) { SkillLibraryStage.exists(window, "skill.library.updateAll") }
        let updating = try await SkillLibraryStage.node(window, "skill.library.updateAll")
        #expect(!SkillLibraryStage.isEnabled(updating))
        #expect(updating.help == "업데이트하는 중이에요", "잠긴 이유")
        await SkillClick.click(window, updating)
        await SkillClick.click(window, try await SkillLibraryStage.node(window, "skill.library.checkUpdates"))
        try? await Task.sleep(for: .milliseconds(150))
        #expect(log.actions.isEmpty, "진행 중에는 요청이 가지 않는다")

        box.value.updates = .failed("업데이트 실패: 서버가 답하지 않아요")
        _ = await waitUntil(timeout: .seconds(5)) {
            RowInteraction.find(window, identifier: "skill.library.checkUpdates").first?.label == "업데이트 다시 확인"
        }
        status = SkillLibraryStage.text(try await SkillLibraryStage.node(window, "skill.library.updates.status"))
        #expect(status == "업데이트 실패: 서버가 답하지 않아요")
        try await SkillLibraryStage.press(window, "skill.library.checkUpdates")
        _ = await waitUntil(timeout: .seconds(5)) { !log.actions.isEmpty }
        #expect(log.actions == [.checkUpdates])
    }

    @Test("불러오는 중·오류·없음·찾는 것 없음 상태가 그려지고 오류의 다시 확인은 reload를 보낸다")
    func phases() async throws {
        var empty = SkillLibrarySample.state(updates: .unknown)
        empty.groups = []
        empty.phase = .loading
        let box = SkillLibraryBox(empty)
        let log = SkillLibraryLog()
        let window = show(box, log)
        defer { RowInteraction.close(window) }

        #expect(SkillLibraryStage.text(try await SkillLibraryStage.node(window, "skill.library.loading")).contains("불러오는 중이에요"))

        box.value.phase = .failed("연결이 끊겼어요")
        let failed = SkillLibraryStage.text(try await SkillLibraryStage.node(window, "skill.library.failed"))
        #expect(failed.contains("스킬 목록을 불러오지 못했어요"))
        #expect(failed.contains("연결이 끊겼어요"))
        try await SkillLibraryStage.press(window, "skill.library.reload")
        _ = await waitUntil(timeout: .seconds(5)) { !log.actions.isEmpty }
        #expect(log.actions == [.reload])

        box.value.phase = .ready
        #expect(SkillLibraryStage.text(try await SkillLibraryStage.node(window, "skill.library.empty")).contains("스킬이 없어요"))

        box.value.query = "없는낱말"
        #expect(SkillLibraryStage.text(try await SkillLibraryStage.node(window, "skill.library.noMatch")).contains("찾는 스킬이 없어요"))

        // 다시 읽는 동안에도 이미 받은 목록은 그대로 보인다. 스위치 실패 이유는 목록 위에 뜬다.
        var loaded = SkillLibrarySample.state()
        loaded.phase = .loading
        loaded.error = "스킬을 켜지 못했어요"
        box.value = loaded
        _ = try await SkillLibraryStage.node(window, "skill.library.row.\(SkillLibrarySample.workspace.id)")
        #expect(SkillLibraryStage.text(try await SkillLibraryStage.node(window, "skill.library.error")).contains("스킬을 켜지 못했어요"))
        #expect(!SkillLibraryStage.exists(window, "skill.library.loading"))
    }

    @Test("찾기 칸에 쓰면 쓴 글이 setLibraryQuery로 간다")
    func searchSendsQuery() async throws {
        let box = SkillLibraryBox(SkillLibrarySample.state())
        let log = SkillLibraryLog()
        let window = show(box, log)
        defer { RowInteraction.close(window) }
        _ = try await SkillLibraryStage.node(window, "skill.library.create")

        try SkillLibraryStage.type(window, "엑셀")
        _ = await waitUntil(timeout: .seconds(5)) { !log.actions.isEmpty }
        #expect(log.actions == [.setLibraryQuery("엑셀")])
    }

    @Test("찾기 칸은 한글을 조합하는 중에도 바로 찾고, 칸을 덮어쓰지 않으며 Esc로 비운다")
    func searchWhileComposing() async throws {
        let box = SkillLibraryBox(SkillLibrarySample.state())
        let log = SkillLibraryLog()
        let window = show(box, log)
        defer { RowInteraction.close(window) }
        _ = try await SkillLibraryStage.node(window, "skill.library.create")
        try SkillLibraryStage.type(window, "엑")
        let editor = try #require(window.firstResponder as? NSTextView)
        let none = NSRange(location: NSNotFound, length: 0)
        editor.setMarkedText("세", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
        #expect(await waitUntil(timeout: .seconds(5)) { log.actions.last == .setLibraryQuery("엑세") })
        box.value.query = "엑세"  // 모델이 받은 글이 돌아와도 조합은 끊기지 않는다
        try await Task.sleep(for: .milliseconds(100))
        #expect(editor.hasMarkedText() && editor.string == "엑세")
        editor.insertText("셀", replacementRange: none)
        #expect(await waitUntil(timeout: .seconds(5)) { log.actions.last == .setLibraryQuery("엑셀") })
        try SkillLibraryStage.escape(window)
        #expect(await waitUntil(timeout: .seconds(5)) { log.actions.last == .setLibraryQuery("") })
        #expect(await waitUntil(timeout: .seconds(5)) { editor.string.isEmpty })
    }

    @Test("가운데 칸이 480pt로 좁아도 위쪽 버튼이 넘치거나 겹치지 않는다")
    func narrowToolbarFits() async throws {
        let box = SkillLibraryBox(SkillLibrarySample.state(updates: .checked(12)))
        // 거르기 칸 192 + 사이 12 + 가운데 480.
        let window = SkillLibraryStage.show(size: CGSize(width: 684, height: 480)) {
            SkillLibraryView(state: box.value) { _ in }
        }
        defer { RowInteraction.close(window) }

        var frames: [(String, CGRect)] = []
        for identifier in ["skill.library.create", "skill.library.teach", "skill.library.checkUpdates", "skill.library.updateAll"] {
            frames.append((identifier, try await SkillLibraryStage.node(window, identifier).frame))
        }
        let content = window.contentRect(forFrameRect: window.frame)
        let middle = CGRect(x: content.minX + 204, y: content.minY, width: 480, height: content.height).insetBy(dx: -0.5, dy: -0.5)
        for (identifier, frame) in frames {
            #expect(frame.width > 40 && frame.height >= 24, "\(identifier) 가 눌릴 만큼 크다")
            #expect(middle.contains(frame), "\(identifier) 가 가운데 칸 안에 있다: \(frame)")
        }
        for first in frames.indices {
            for second in frames.indices where second > first {
                #expect(!frames[first].1.intersects(frames[second].1), "\(frames[first].0) 와 \(frames[second].0) 가 겹치지 않는다")
            }
        }
    }

    @Test("어두운·밝은 화면으로 그려진다")
    func rendersBothThemes() async throws {
        for dark in [true, false] {
            let box = SkillLibraryBox(SkillLibrarySample.state())
            let window = show(box, SkillLibraryLog(), dark: dark)
            defer { RowInteraction.close(window) }
            _ = try await SkillLibraryStage.node(window, "skill.library.row.\(SkillLibrarySample.plan.id)")
            let rep = try SkillLibraryStage.snapshot(window, name: "library-\(dark ? "dark" : "light")")
            #expect(rep.pixelsWide > 0 && rep.pixelsHigh > 0)
        }
    }
}
