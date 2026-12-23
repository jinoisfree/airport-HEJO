// 상세 화면을 실제 창에 띄운 시험(T5 중 V2 갈래): 상태마다 그려지는 글과 버튼, 눌렀을 때 가는 Action,
// 누를 수 없는 이유, 준비물의 키와 프로그램, 키 값이 지워지는 조건.
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
@Suite("스킬 상세 화면", .serialized, .skillWindow)
struct SkillDetailViewTests {
    typealias F = SkillDetailFixture
    typealias Plan = SkillDetailPlan

    // MARK: 그리기

    @Test("설치 전: 탑승권 머리, 쉬운 설명, AI 표시, 준비물(키와 프로그램), 검사, 설치 버튼이 보인다")
    func beforeInstall() async throws {
        let stage = SkillDetailStage(F.state {
            $0.explanation = .ready(F.explanation, byAI: true)
            $0.requirementsPhase = .ready
            $0.keys = [F.key("TENOR_API_KEY", state: .waitingInstall, help: "https://example.com/keys"), F.key("CHECK_KEY", state: .checking)]
            $0.commands = ["curl", "jq"]
            $0.files = ["SKILL.md", "scripts/search.sh"]
            $0.document = "# gif-search\nORIGINAL_DOC_MARKER"
            $0.documentPhase = .ready
        })
        defer { stage.close() }

        #expect(try await stage.node("skill.detail.pass").label == "움짤 찾기, 미라에게, official/media/gif-search")
        #expect(try await stage.node("skill.detail.stub").label == "보안 검사 전")
        #expect(stage.find("skill.detail.stamp").isEmpty, "설치 전에는 도장이 없다")

        for text in ["하는 일", "이럴 때 써요", "이렇게 말해 보세요", "준비물", F.explanation.does, F.explanation.uses[1], F.explanation.say,
                     F.explanation.needs, "AI가 쓴 설명"] {
            #expect(stage.shows(text), "\(text)")
        }
        // 준비물: 키와 프로그램이 함께 보인다(REQ-SM-08 AC-01·05).
        for text in ["TENOR_API_KEY", "TENOR_API_KEY 설명", "스킬을 설치한 뒤에 넣을 수 있어요", "CHECK_KEY", "확인 중",
                     "필요한 프로그램 curl, jq", "프로그램은 따로 설치해야 해요"] {
            #expect(stage.shows(text), "\(text)")
        }
        #expect(try await stage.node("skill.detail.key.help.TENOR_API_KEY").label == "TENOR_API_KEY 키 받는 곳")
        #expect(stage.find("skill.detail.key.save.TENOR_API_KEY").isEmpty, "설치 전에는 저장 버튼이 없다")
        #expect(stage.editor == nil, "설치 전에는 입력칸이 없다")

        #expect(stage.shows("아직 검사하지 않았어요"))
        #expect(try await stage.node("skill.detail.scan").label == "검사")
        // 쉬운 설명이 있으면 설명서는 접혀 있다.
        #expect(try await stage.node(Plan.documentOpenID).label == "자세한 설명서 보기")
        #expect(!stage.shows("ORIGINAL_DOC_MARKER"))
        for text in ["파일 2개", "scripts/search.sh", "출처", "공식 장터", "신뢰 등급", "공식"] {
            #expect(stage.shows(text), "\(text)")
        }
        let primary = try await stage.node(Plan.primaryID)
        #expect(primary.label == "미라에게 설치")
        #expect(stage.enabled(primary))
        #expect(stage.find("skill.detail.remove").isEmpty)
        #expect(stage.find("skill.detail.enabled").isEmpty)
        #expect(stage.find("skill.detail.error").isEmpty)
    }

    @Test("자세한 설명서 보기를 누르면 설명서가 펼쳐진다")
    func documentOpens() async throws {
        let stage = SkillDetailStage(F.state {
            $0.explanation = .ready(F.explanation, byAI: false)
            $0.document = "ORIGINAL_DOC_MARKER"
            $0.documentPhase = .ready
            $0.scan = nil
        })
        defer { stage.close() }
        #expect(!stage.shows("AI가 쓴 설명"), "앱에 든 설명에는 AI 표시가 없다")
        try await stage.press(Plan.documentOpenID)
        #expect(await stage.waitFor("ORIGINAL_DOC_MARKER"))
        #expect(stage.find(Plan.documentOpenID).isEmpty)
        #expect(stage.log.actions.isEmpty, "펼치기는 요청이 아니다")
    }

    @Test("쉬운 설명을 만드는 중에도 원문·준비물·설치 버튼이 그대로 보인다")
    func loadingKeepsEverything() async throws {
        let stage = SkillDetailStage(F.state {
            $0.explanation = .loading
            $0.document = "ORIGINAL_DOC_MARKER"
            $0.documentPhase = .ready
            $0.requirementsPhase = .ready
            $0.keys = [F.key("TENOR_API_KEY", state: .waitingInstall)]
            $0.commands = ["curl", "jq"]
        })
        defer { stage.close() }
        #expect(await stage.waitFor("쉬운 설명을 만들고 있어요"))
        for text in ["원하는 움짤을 찾아 줘요.", "ORIGINAL_DOC_MARKER", "TENOR_API_KEY", "필요한 프로그램 curl, jq", "프로그램은 따로 설치해야 해요"] {
            #expect(stage.shows(text), "\(text)")
        }
        let primary = try await stage.node(Plan.primaryID)
        #expect(primary.label == "미라에게 설치" && stage.enabled(primary))
        try await stage.press(Plan.primaryID)
        #expect(stage.log.actions == [.install(itemID: F.itemID)])
    }

    @Test("쉬운 설명을 만들지 못하면 이유와 다시 시도가 보이고 준비물과 설치는 그대로다")
    func unavailableExplanation() async throws {
        let reason = "공개 원문을 확인하지 못해 쉬운 설명을 만들지 않았어요"
        let stage = SkillDetailStage(F.state {
            $0.explanation = .unavailable(reason, retryable: true)
            $0.documentPhase = .failed("설명서를 불러오지 못했어요")
            $0.scan = .failed("검사 시간이 넘었어요")
            $0.requirementsPhase = .ready
            $0.keys = [F.key("TENOR_API_KEY", state: .waitingInstall)]
            $0.commands = ["curl", "jq"]
        })
        defer { stage.close() }
        #expect(await stage.waitFor(reason))
        for text in ["TENOR_API_KEY", "필요한 프로그램 curl, jq", "프로그램은 따로 설치해야 해요", "설명서를 불러오지 못했어요",
                     "검사하지 못했어요", "검사 시간이 넘었어요"] {
            #expect(stage.shows(text), "\(text)")
        }
        #expect(try await stage.node("skill.detail.scan").label == "다시 검사")
        #expect(stage.enabled(try await stage.node(Plan.primaryID)))

        try await stage.press("skill.detail.explanation.retry")
        try await stage.press("skill.detail.document.retry")
        try await stage.press("skill.detail.scan")
        #expect(stage.log.actions == [.retryExplanation, .retryDocument, .scan])

        // 다시 할 수 없는 실패에는 버튼이 없다.
        stage.show(F.state { $0.explanation = .unavailable(reason, retryable: false) })
        #expect(await waitUntil(timeout: .seconds(10)) { stage.find("skill.detail.explanation.retry").isEmpty })
        #expect(stage.shows(reason))
    }

    @Test("원문 언어면 쉬운 설명 대신 원문을 보인다")
    func originalLanguage() async throws {
        let stage = SkillDetailStage(F.state {
            $0.language = .original
            $0.item.title = "gif-search"
            $0.item.summary = "Search and download GIFs."
            $0.document = "ORIGINAL_DOC_MARKER"
            $0.documentPhase = .ready
        })
        defer { stage.close() }
        #expect(await stage.waitFor("ORIGINAL_DOC_MARKER"))
        #expect(stage.shows("Search and download GIFs."))
        #expect(!stage.shows("하는 일"))
        #expect(stage.find("skill.detail.explanation").isEmpty)
        #expect(stage.find(Plan.documentOpenID).isEmpty)
    }

    @Test("검사 상태마다 글이 다르고 발견 항목은 심각도·설명·파일:줄을 적는다")
    func scanStates() async throws {
        let stage = SkillDetailStage(F.state { $0.scan = .scanning })
        defer { stage.close() }
        #expect(await stage.waitFor("검사하고 있어요"))
        #expect(stage.find("skill.detail.scan").isEmpty, "검사 중에는 검사 버튼이 없다")
        #expect(try await stage.node("skill.detail.stub").label == "보안 검사 중")

        stage.show(F.state { $0.scan = .safe })
        #expect(await stage.waitFor("위험한 내용이 발견되지 않았어요"))
        #expect(try await stage.node("skill.detail.stub").label == "보안 안전")

        stage.show(F.state { $0.scan = .caution(F.findings) })
        #expect(await stage.waitFor("주의 2건"))
        #expect(try await stage.node("skill.detail.stub").label == "보안 주의")
        #expect(stage.enabled(try await stage.node(Plan.primaryID)), "주의는 설치를 막지 않는다")

        let reason = "커뮤니티 스킬은 주의가 나오면 설치되지 않아요"
        stage.show(F.state {
            $0.scan = .blocked(reason, F.findings)
            $0.item.mark = .blocked
            $0.primary = .disabled("검사에서 막혀 설치할 수 없어요")
        })
        #expect(await stage.waitFor(reason))
        #expect(try await stage.node("skill.detail.stub").label == "보안 차단")
        for text in ["높음", "외부에서 받은 스크립트를 바로 실행해요.", "scripts/run.sh:12", "중간", "환경 변수를 읽어요.", "SKILL.md"] {
            #expect(stage.shows(text), "\(text)")
        }
        // 차단되면 설치 버튼 대신 이유가 보이고 눌러도 요청이 가지 않는다(REQ-SM-04 AC-01).
        let primary = try await stage.node(Plan.primaryID)
        #expect(primary.label == "검사에서 막혀 설치할 수 없어요")
        #expect(!stage.enabled(primary))
        try await stage.press(Plan.primaryID)
        #expect(stage.log.actions.isEmpty)
        try await stage.press("skill.detail.scan")
        #expect(stage.log.actions == [.scan])
    }

    @Test("큰 버튼은 SkillPrimary마다 맞는 Action을 한 번 보내고, 진행 중에는 이유와 함께 잠긴다")
    func primaryActions() async throws {
        let stage = SkillDetailStage(F.state())
        defer { stage.close() }
        let cases: [(SkillPrimary, String, String?, SkillMarketAction?)] = [
            (.install, "미라에게 설치", nil, .install(itemID: F.itemID)),
            (.installing, "설치하는 중", "설치가 끝날 때까지 기다려 주세요.", nil),
            (.checking, "확인 중", "연결이 끊겨 설치 결과를 확인하고 있어요.", nil),
            (.ready, "새 대화에서 써 보기", "새 대화부터 쓸 수 있어요.", .tryInNewTopic),
            (.enable, "켜기", "설치했지만 꺼져 있어요.", .setEnabled(itemID: F.itemID, true)),
            (.recheck("설치했지만 목록에서 확인하지 못했어요"), "다시 확인", "설치했지만 목록에서 확인하지 못했어요", .recheckInstall),
            (.retry("설치되지 않았어요"), "다시 설치", "설치되지 않았어요", .install(itemID: F.itemID)),
            (.disabled("같은 이름의 스킬이 이미 있어요"), "같은 이름의 스킬이 이미 있어요", nil, nil),
        ]
        for (primary, title, note, action) in cases {
            stage.log.clear()
            stage.show(F.state { $0.primary = primary })
            #expect(await waitUntil(timeout: .seconds(10)) { stage.find(Plan.primaryID).first?.label == title }, "\(primary)")
            let node = try await stage.node(Plan.primaryID)
            #expect(stage.enabled(node) == (action != nil), "\(primary)")
            if let note { #expect(stage.shows(note), "\(primary): \(note)") }
            if action == nil { #expect(node.help?.isEmpty == false, "\(primary): 누를 수 없는 이유가 도움말에 있다") }
            try await stage.press(Plan.primaryID)
            #expect(stage.log.actions == (action.map { [$0] } ?? []), "\(primary)")
        }
    }

    @Test("설치된 스킬: 도장, 스위치, 고치기, 제거, 스킬 도구 켜기, 오류가 보이고 버튼마다 Action이 한 번 간다")
    func installedControls() async throws {
        let stage = SkillDetailStage(F.installed {
            $0.canEdit = true
            $0.skillToolOff = true
            $0.error = "켜기·끄기를 바꾸지 못했어요"
        })
        defer { stage.close() }

        #expect(try await stage.node("skill.detail.stamp").spoken == "설치됨 도장")
        #expect(try await stage.node("skill.detail.error").spoken == "오류: 켜기·끄기를 바꾸지 못했어요")
        for text in ["이 직원은 스킬 기능이 꺼져 있어요", "새 대화부터 쓸 수 있어요", "켜면 자동 정리에서 빠지고 직원이 내용도 고칠 수 없어요"] {
            #expect(stage.shows(text), "\(text)")
        }
        #expect(try await stage.node("skill.detail.enabled").value == "켜짐")
        #expect(try await stage.node("skill.detail.locked").value == "꺼짐")
        #expect(try await stage.node("skill.detail.remove").label == "제거")

        let presses: [(String, SkillMarketAction)] = [
            ("skill.detail.enabled", .setEnabled(itemID: F.itemID, false)),
            ("skill.detail.locked", .setLocked(itemID: F.itemID, true)),
            ("skill.detail.edit", .openEdit),
            ("skill.detail.tool.enable", .enableSkillTool),
            ("skill.detail.remove", .remove),
            (Plan.primaryID, .tryInNewTopic),
        ]
        for (identifier, action) in presses {
            stage.log.clear()
            try await stage.press(identifier)
            _ = await waitUntil(timeout: .seconds(5)) { !stage.log.actions.isEmpty }
            #expect(stage.log.actions == [action], "\(identifier)")
        }

        // 제거: 한 번 누른 뒤에는 글이 바뀌고, 두 번째도 같은 Action 하나다.
        stage.log.clear()
        stage.show(F.installed { $0.removeArmed = true; $0.item.locked = true; $0.item.enabled = false; $0.primary = .enable })
        #expect(await waitUntil(timeout: .seconds(10)) { stage.find("skill.detail.remove").first?.label == "한 번 더 누르면 제거" })
        #expect(try await stage.node("skill.detail.enabled").value == "꺼짐")
        #expect(try await stage.node("skill.detail.locked").value == "켜짐")
        try await stage.press("skill.detail.remove")
        #expect(stage.log.actions == [.remove])

        // 제거하는 중과 켜기·끄기를 바꾸는 중에는 잠기고 이유가 보인다.
        stage.log.clear()
        stage.show(F.installed { $0.removing = true; $0.item.toggling = true })
        #expect(await waitUntil(timeout: .seconds(10)) { stage.find("skill.detail.remove").first?.label == "제거하는 중" })
        let remove = try await stage.node("skill.detail.remove")
        #expect(!stage.enabled(remove) && remove.help?.isEmpty == false)
        #expect(!stage.enabled(try await stage.node("skill.detail.enabled")))
        #expect(stage.shows("바꾸고 있어요"))
        try await stage.press("skill.detail.remove")
        try await stage.press("skill.detail.enabled")
        #expect(stage.log.actions.isEmpty)
    }

    @Test("제거할 수 없는 스킬은 버튼 대신 이유를 보이고 검사 칸이 없다")
    func builtinSkill() async throws {
        let stage = SkillDetailStage(F.state {
            $0.item = SkillItem(id: SkillItem.ownID("arxiv"), name: "arxiv", title: "논문 찾기", summary: "논문을 찾아 줘요.",
                                origin: .bundled, trust: .builtin, mark: .installed, enabled: true)
            $0.scan = nil
            $0.primary = .ready
            $0.canRemove = false
            $0.removeBlockedReason = "기본 제공 스킬은 끄기만 할 수 있어요"
        })
        defer { stage.close() }
        #expect(await stage.waitFor("기본 제공 스킬은 끄기만 할 수 있어요"))
        #expect(stage.find("skill.detail.remove").isEmpty)
        #expect(stage.find("skill.detail.scan.box").isEmpty)
        #expect(stage.find("skill.detail.edit").isEmpty)
        #expect(try await stage.node("skill.detail.stub").label == "구분 기본")
        #expect(try await stage.node("skill.detail.stamp").spoken == "설치됨 도장")
        #expect(stage.shows("Hermes 기본 제공"))
    }

    // MARK: 키

    @Test("키 줄은 상태마다 다르게 보이고 막힌 키와 이미 있는 키에는 저장 버튼이 없다")
    func keyRows() async throws {
        let stage = SkillDetailStage(F.installed {
            $0.requirementsPhase = .ready
            $0.keys = [
                F.key("OPEN_KEY", state: .open, help: "javascript:alert(1)"),
                F.key("SET_KEY", state: .alreadySet),
                F.key("BLOCKED_KEY", state: .blocked("Hermes 로그인 키라서 여기서 넣을 수 없어요")),
                F.key("OPTIONAL_KEY", state: .waitingInstall, optional: true),
            ]
            $0.commands = ["curl"]
        })
        defer { stage.close() }
        #expect(try await stage.node("skill.detail.key.save.OPEN_KEY").label == "OPEN_KEY 저장")
        for text in ["저장한 뒤에는 Hermes에서만 바꿀 수 있어요", "설정됨", "바꾸려면 Hermes 웹 화면의 Keys에서 하세요",
                     "Hermes 로그인 키라서 여기서 넣을 수 없어요", "선택", "필요한 프로그램 curl", "프로그램은 따로 설치해야 해요"] {
            #expect(stage.shows(text), "\(text)")
        }
        #expect(try await stage.node("skill.detail.key.count.OPEN_KEY").spoken == "넣은 글자 수 0")
        for name in ["SET_KEY", "BLOCKED_KEY", "OPTIONAL_KEY"] {
            #expect(stage.find("skill.detail.key.save.\(name)").isEmpty, "\(name)에는 저장 버튼이 없다")
        }
        #expect(stage.find("skill.detail.key.help.OPEN_KEY").isEmpty, "웹 주소가 아니면 링크를 만들지 않는다")
    }

    @Test("키 저장: 다듬은 값을 한 번 보내고, 비었거나 가운데 줄바꿈이면 보내지 않고 알린다")
    func keySave() async throws {
        let stage = SkillDetailStage(F.installed { $0.requirementsPhase = .ready; $0.keys = [F.key()] })
        defer { stage.close() }
        let save = "skill.detail.key.save.DEMO_API_KEY"

        // 빈 값: 보내지 않고 알린다.
        try await stage.press(save)
        #expect(stage.log.actions.isEmpty)
        #expect(await stage.waitFor(SkillKeyDraft.emptyNotice))

        try await stage.type("  \(F.secret) ")
        #expect(stage.log.actions == [.draftChanged(id: "key:DEMO_API_KEY", dirty: true)], "값이 생겼다는 것만 알리고 내용은 넘기지 않는다")
        #expect(await waitUntil(timeout: .seconds(10)) {
            stage.find("skill.detail.key.count.DEMO_API_KEY").first?.spoken == "넣은 글자 수 \(F.secret.count)"
        })
        #expect(!stage.shows(SkillKeyDraft.emptyNotice))

        stage.log.clear()
        try await stage.press(save)
        #expect(stage.log.actions == [.saveKey(name: "DEMO_API_KEY", value: F.secret)])

        // 저장 중: 버튼이 잠기고 다시 눌러도 보내지 않는다. 값은 그대로다.
        stage.log.clear()
        stage.show(F.installed { $0.requirementsPhase = .ready; $0.keys = [F.key(state: .saving)] })
        #expect(await waitUntil(timeout: .seconds(10)) { stage.find(save).first?.label == "DEMO_API_KEY 저장 중" })
        #expect(!stage.enabled(try await stage.node(save)))
        try await stage.press(save)
        #expect(stage.log.actions.isEmpty)
        #expect(stage.editorText == "  \(F.secret) ")

        // 저장 실패: 이유가 보이고 값이 남아 다시 보낼 수 있다(REQ-SM-08 AC-03).
        stage.show(F.installed { $0.requirementsPhase = .ready; $0.keys = [F.key(state: .failed("키를 저장하지 못했어요"))] })
        #expect(await stage.waitFor("키를 저장하지 못했어요"))
        #expect(stage.editorText == "  \(F.secret) ")
        try await stage.press(save)
        #expect(stage.log.actions == [.saveKey(name: "DEMO_API_KEY", value: F.secret)])
        #expect(!stage.texts.contains { $0.contains(F.secret) }, "키 값은 화면에서 읽히지 않는다")

        // 가운데 줄바꿈: 보내지 않고 알린다.
        stage.log.clear()
        let editor = try #require(stage.editor)
        editor.insertText("\nsecond", replacementRange: NSRange(location: editor.string.count, length: 0))
        try await stage.press(save)
        #expect(stage.log.actions.isEmpty)
        #expect(await stage.waitFor(SkillKeyDraft.newlineNotice))
    }

    @Test("스킬·직원·draftEpoch가 바뀌거나 줄이 설정됨이 되면 쓰던 키 값이 사라진다")
    func keyValueIsDropped() async throws {
        func open(_ edit: (inout SkillDetailState) -> Void = { _ in }) -> SkillDetailState {
            F.installed { $0.requirementsPhase = .ready; $0.keys = [F.key()]; edit(&$0) }
        }
        let dirty = SkillMarketAction.draftChanged(id: "key:DEMO_API_KEY", dirty: true)
        let clean = SkillMarketAction.draftChanged(id: "key:DEMO_API_KEY", dirty: false)
        let stage = SkillDetailStage(open())
        defer { stage.close() }

        // 관계없는 값이 바뀌어도(새로고침·오류) 쓰던 값은 남는다.
        try await stage.type(F.secret)
        stage.show(open { $0.error = "목록을 새로 읽지 못했어요"; $0.scan = .scanning })
        #expect(await stage.waitFor("목록을 새로 읽지 못했어요"))
        #expect(stage.editorText == F.secret)
        #expect(stage.log.actions == [dirty])

        let changes: [(String, SkillDetailState)] = [
            ("draftEpoch", open { $0.draftEpoch = 1 }),
            ("직원", open { $0.draftEpoch = 1; $0.staff = F.other }),
            ("스킬", open {
                $0.draftEpoch = 1; $0.staff = F.other
                $0.item = SkillItem(id: SkillItem.hubID("official/media/other"), identifier: "official/media/other", name: "other",
                                    title: "다른 스킬", summary: "", origin: .hub, trust: .builtin, mark: .installed, enabled: true)
            }),
        ]
        for (name, next) in changes {
            if stage.editorText?.isEmpty != false { try await stage.type(F.secret) }
            #expect(stage.editorText == F.secret, "\(name): 바꾸기 전에는 값이 있다")
            stage.log.clear()
            stage.show(next)
            #expect(await waitUntil(timeout: .seconds(10)) { stage.editorText == "" }, "\(name)이 바뀌면 값이 사라진다")
            #expect(await waitUntil(timeout: .seconds(10)) { stage.log.actions.contains(clean) }, "\(name): 값이 없어졌다고 알린다")
            #expect(!stage.log.actions.contains(dirty))
        }

        // 저장이 끝나 `설정됨`이 되면 입력칸이 없어지고, 다시 열려도 값은 돌아오지 않는다.
        let last = changes[2].1
        try await stage.type(F.secret)
        stage.log.clear()
        var set = last
        set.keys = [F.key(state: .alreadySet)]
        stage.show(set)
        #expect(await waitUntil(timeout: .seconds(10)) { stage.editor == nil })
        #expect(await waitUntil(timeout: .seconds(10)) { stage.log.actions.contains(clean) })
        #expect(stage.find("skill.detail.key.save.DEMO_API_KEY").isEmpty)
        #expect(stage.shows("설정됨"))
        stage.show(last)
        #expect(await waitUntil(timeout: .seconds(10)) { stage.editor != nil })
        #expect(stage.editorText == "")
        #expect(!stage.texts.contains { $0.contains(F.secret) })
    }

    // MARK: 버튼과 식별자

    @Test("버튼이 일을 넘기는 길은 하나이고 모든 버튼에 접근성 이름과 skill. 식별자가 있다")
    func sourceWiring() throws {
        var folder = URL(fileURLWithPath: #filePath)
        for _ in 0..<7 { folder.deleteLastPathComponent() }   // Detail → Views → Skills → HejoAppTests → Tests → HejoApp → macos
        folder.appendPathComponent("HejoApp/Sources/HejoApp/Skills/Views/Detail")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".swift") }
        #expect(names.count >= 4)
        var buttons = 0
        for name in names {
            let source = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
            #expect(!source.contains("@State "), "\(name): @Local을 쓴다")
            #expect(!source.contains("NSPasteboard"), "\(name): 클립보드를 직접 쓰지 않는다")
            #expect(!source.contains("ARRIVED"), "\(name)")
            let pieces = source.components(separatedBy: "Button")
            for piece in pieces.dropFirst() where piece.hasPrefix(" {") || piece.hasPrefix("(action:") {
                buttons += 1
                let chunk = String(piece.prefix(1400))
                #expect(chunk.contains(".buttonStyle(.hejo)"), "\(name): 공용 버튼 반응")
                #expect(chunk.contains(".accessibilityLabel("), "\(name): 접근성 이름")
                #expect(chunk.contains(".accessibilityIdentifier("), "\(name): 식별자")
                #expect(chunk.contains(".help("), "\(name): 도움말")
            }
            for line in source.components(separatedBy: "\n") where line.contains(".accessibilityIdentifier(\"") {
                #expect(line.contains(".accessibilityIdentifier(\"skill.detail"), "\(name): \(line)")
            }
        }
        #expect(buttons == 4, "버튼 원형은 넷(공용 버튼, 키 받는 곳, 키 저장, 설명서 펼치기)이다")
        let parts = try String(contentsOf: folder.appendingPathComponent("SkillDetailParts.swift"), encoding: .utf8)
        #expect(parts.contains("Button { SkillDetailPlan.press(control, send) }"))
    }

    // MARK: 그림(시안 비교용)

    private nonisolated static let renderFolder = ProcessInfo.processInfo.environment["HEJO_SKILL_DETAIL_RENDER"]

    @Test("밝은·어두운 화면 그림을 남긴다", .enabled(if: renderFolder != nil))
    func renderImages() async throws {
        let folder = URL(fileURLWithPath: try #require(Self.renderFolder))
        let scenes: [(String, SkillDetailState)] = [
            ("easy", F.state {
                $0.explanation = .ready(F.explanation, byAI: true)
                $0.requirementsPhase = .ready
                $0.keys = [F.key("TENOR_API_KEY", state: .waitingInstall, help: "https://example.com/keys")]
                $0.commands = ["curl", "jq"]
                $0.files = ["SKILL.md", "scripts/search.sh"]
            }),
            ("installed", F.installed {
                $0.explanation = .ready(F.explanation, byAI: false)
                $0.requirementsPhase = .ready
                $0.keys = [F.key("TENOR_API_KEY", state: .open, help: "https://example.com/keys"), F.key("SET_KEY", state: .alreadySet)]
                $0.commands = ["curl", "jq"]
                $0.canEdit = true
                $0.removeArmed = true
            }),
            ("blocked", F.state {
                $0.item.title = "example-inbox-helper"
                $0.item.summary = "Example entry: sorts an inbox and drafts replies."
                $0.item.trust = .community
                $0.item.sourceLabel = "GitHub"
                $0.item.mark = .blocked
                $0.explanation = .unavailable("공개 원문을 확인하지 못해 쉬운 설명을 만들지 않았어요.", retryable: true)
                $0.scan = .blocked("커뮤니티 스킬은 주의가 나오면 설치되지 않아요.", F.findings)
                $0.document = "# Example\n\n시안용 예시 항목입니다."
                $0.documentPhase = .ready
                $0.files = ["SKILL.md", "scripts/run.sh"]
                $0.primary = .disabled("검사에서 막혀 설치할 수 없어요")
                $0.skillToolOff = true
                $0.error = "설치하지 못했어요"
            }),
        ]
        for dark in [true, false] {
            for (name, state) in scenes {
                let stage = SkillDetailStage(state, dark: dark, size: CGSize(width: 416, height: 744))
                _ = try await stage.node(Plan.primaryID)
                try? await Task.sleep(for: .milliseconds(300))
                try stage.snapshot(to: folder.appendingPathComponent("detail-\(name)-\(dark ? "dark" : "light").png"))
                stage.close()
            }
        }
    }
}
