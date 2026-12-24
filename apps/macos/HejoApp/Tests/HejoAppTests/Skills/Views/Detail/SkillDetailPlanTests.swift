// 상세 화면의 판정(T5 중 V2 갈래): 상태마다 맞는 버튼·글·Action, 누를 수 없는 이유, 키 값 규칙.
// 기대값은 핸드오프 4절 표, 4.1절 표, 4.2절, 5절에서 가져온다.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

@MainActor
@Suite("스킬 상세 판정")
struct SkillDetailPlanTests {
    typealias F = SkillDetailFixture
    typealias Plan = SkillDetailPlan

    // MARK: 아래 큰 버튼 (4절 설치·써 보기, 4.1절 표)

    @Test("큰 버튼은 SkillPrimary의 모든 경우에 맞는 이름과 Action을 갖는다")
    func primaryCoversEveryCase() {
        func plan(_ primary: SkillPrimary) -> Plan.Primary { Plan.primary(F.state { $0.primary = primary }) }

        let install = plan(.install)
        #expect(install.control.title == "미라에게 설치")
        #expect(install.control.action == .install(itemID: F.itemID))

        for busy in [SkillPrimary.installing, .checking] {
            let waiting = plan(busy)
            #expect(waiting.control.action == nil, "진행 중에는 다시 보내지 않는다")
            #expect(waiting.control.busy)
            #expect(waiting.control.reason?.isEmpty == false)
            #expect(waiting.note == waiting.control.reason, "이유가 화면에도 보인다")
        }
        #expect(plan(.installing).control.title == "설치하는 중")
        #expect(plan(.checking).control.title == "확인 중")

        let ready = plan(.ready)
        #expect(ready.note?.contains("새 대화부터 쓸 수 있어요") == true)
        #expect(ready.control.title == "새 대화에서 써 보기")
        #expect(ready.control.action == .tryInNewTopic)

        let enable = plan(.enable)
        #expect(enable.note?.contains("설치했지만 꺼져 있어요") == true)
        #expect(enable.control.title == "켜기")
        #expect(enable.control.action == .setEnabled(itemID: F.itemID, true))

        let recheck = plan(.recheck("설치했지만 목록에서 확인하지 못했어요"))
        #expect(recheck.note == "설치했지만 목록에서 확인하지 못했어요")
        #expect(recheck.control.title == "다시 확인")
        #expect(recheck.control.action == .recheckInstall)

        let retry = plan(.retry("설치되지 않았어요"))
        #expect(retry.note == "설치되지 않았어요")
        #expect(retry.control.title == "다시 설치")
        #expect(retry.control.action == .install(itemID: F.itemID))

        let disabled = plan(.disabled("같은 이름의 스킬이 이미 있어요"))
        #expect(disabled.control.action == nil)
        #expect(disabled.control.title == "같은 이름의 스킬이 이미 있어요", "버튼 자리에 이유를 적는다")
        #expect(disabled.control.reason == "같은 이름의 스킬이 이미 있어요")
    }

    @Test("누르면 Action이 한 번만 가고, 누를 수 없는 것은 아무것도 보내지 않는다")
    func pressSendsOnce() {
        var sent: [SkillMarketAction] = []
        Plan.press(Plan.primary(F.state()).control) { sent.append($0) }
        #expect(sent == [.install(itemID: F.itemID)])
        Plan.press(Plan.primary(F.state { $0.primary = .installing }).control) { sent.append($0) }
        Plan.press(Plan.primary(F.state { $0.primary = .disabled("이유") }).control) { sent.append($0) }
        #expect(sent.count == 1)
    }

    @Test("스킬 도구가 꺼져 있을 때만 켜기 버튼이 있다")
    func skillTool() {
        #expect(Plan.skillTool(F.state()) == nil)
        let control = Plan.skillTool(F.state { $0.skillToolOff = true })
        #expect(control?.title == "스킬 도구 켜기")
        #expect(control?.action == .enableSkillTool)
        #expect(Plan.skillToolNotice.contains("이 직원은 스킬 기능이 꺼져 있어요"))
    }

    // MARK: 탑승권 머리

    @Test("보안 칸은 검사 상태와 스킬 구분을 적는다")
    func stubWords() {
        func word(_ scan: SkillScanState?, origin: SkillOrigin = .hub) -> String {
            Plan.stub(F.state { $0.scan = scan; $0.item.origin = origin }).word
        }
        #expect(word(.notScanned) == "검사 전")
        #expect(word(.safe) == "안전")
        #expect(word(.caution(F.findings)) == "주의")
        #expect(word(.blocked("이유", [])) == "차단")
        #expect(word(.failed("이유")) == "검사 전", "검사하지 못했으면 안전하다고 적지 않는다")
        #expect(word(nil, origin: .bundled) == "기본")
        #expect(word(nil, origin: .agent) == "익힘")
        #expect(Plan.stub(F.state { $0.scan = .safe }).tone == .ok)
        #expect(Plan.stub(F.state { $0.scan = .blocked("이유", []) }).tone == .bad)
        #expect(Plan.stub(F.state()).label == "보안")
        #expect(Plan.stub(F.state { $0.scan = nil; $0.item.origin = .bundled }).label == "구분")
    }

    @Test("설치됨 도장은 그 직원의 스킬에만 찍는다")
    func installedStamp() {
        #expect(!Plan.isInstalled(F.item()))
        #expect(!Plan.isInstalled(F.item { $0.mark = .installing }))
        #expect(!Plan.isInstalled(F.item { $0.mark = .blocked }))
        #expect(!Plan.isInstalled(F.item { $0.mark = .conflict }))
        #expect(Plan.isInstalled(F.item { $0.mark = .installed }))
        #expect(Plan.isInstalled(F.item { $0.mark = .disabled }))
        #expect(Plan.isInstalled(F.item { $0.origin = .agent; $0.enabled = false }))
        #expect(Plan.code(F.item()) == "official/media/gif-search")
        #expect(Plan.code(F.item { $0.identifier = nil }) == "gif-search")
    }

    // MARK: 보안 검사 (4절 검사, REQ-SM-04)

    @Test("검사 칸은 상태마다 글과 버튼이 다르고 버튼은 언제나 .scan이다")
    func scanStates() {
        let first = Plan.scan(.notScanned)
        #expect(first.control?.title == "검사")
        #expect(first.control?.action == .scan)

        let running = Plan.scan(.scanning)
        #expect(running.busy)
        #expect(running.control == nil, "검사 중에는 다시 보내지 않는다")

        let safe = Plan.scan(.safe)
        #expect(safe.title == "안전" && safe.tone == .ok)

        let caution = Plan.scan(.caution(F.findings))
        #expect(caution.title == "주의 2건" && caution.tone == .caution)
        #expect(caution.findings == F.findings)

        let blocked = Plan.scan(.blocked("커뮤니티 스킬은 주의가 나오면 설치되지 않아요", F.findings))
        #expect(blocked.tone == .bad)
        #expect(blocked.detail == "커뮤니티 스킬은 주의가 나오면 설치되지 않아요")
        #expect(blocked.findings.count == 2)

        let failed = Plan.scan(.failed("검사 시간이 넘었어요"))
        #expect(failed.detail == "검사 시간이 넘었어요")

        for state in [SkillScanState.safe, .caution([]), .blocked("이유", []), .failed("이유")] {
            let control = Plan.scan(state).control
            #expect(control?.title == "다시 검사")
            #expect(control?.action == .scan)
        }
    }

    @Test("발견 항목은 심각도와 파일:줄을 적는다")
    func findingText() {
        #expect(Plan.severity(F.findings[0]) == "높음")
        #expect(Plan.severity(F.findings[1]) == "중간")
        #expect(Plan.severity(HubFinding(severity: "critical", file: "a", description: "")) == "심각")
        #expect(Plan.severity(HubFinding(severity: "low", file: "a", description: "")) == "낮음")
        #expect(Plan.severity(HubFinding(severity: "other", file: "a", description: "")) == "other")
        #expect(Plan.location(F.findings[0]) == "scripts/run.sh:12")
        #expect(Plan.location(F.findings[1]) == "SKILL.md")
    }

    // MARK: 쉬운 설명과 설명서

    @Test("다시 시도는 다시 할 수 있는 실패에만 있고, 설명서 실패는 .retryDocument다")
    func retries() {
        #expect(Plan.explanationRetry(F.state { $0.explanation = .unavailable("이유", retryable: true) })?.action == .retryExplanation)
        #expect(Plan.explanationRetry(F.state { $0.explanation = .unavailable("이유", retryable: false) }) == nil)
        #expect(Plan.explanationRetry(F.state { $0.explanation = .loading }) == nil)
        #expect(Plan.documentRetry(F.state { $0.documentPhase = .failed("이유") })?.action == .retryDocument)
        #expect(Plan.documentRetry(F.state { $0.documentPhase = .ready }) == nil)
        #expect(Plan.documentRetry(F.state { $0.documentPhase = .failed(SkillInstallTarget.sameNameReason) }) == nil)
    }

    @Test("쉬운 설명이 없으면(만드는 중·실패·원문) 설명서를 접지 않는다")
    func documentCollapse() {
        let ready = F.state { $0.explanation = .ready(F.explanation, byAI: false) }
        #expect(Plan.documentCollapsed(ready, expanded: false))
        #expect(!Plan.documentCollapsed(ready, expanded: true))
        for explanation in [SkillExplanationState.none, .loading, .unavailable("이유", retryable: true)] {
            #expect(!Plan.documentCollapsed(F.state { $0.explanation = explanation }, expanded: false))
        }
    }

    // MARK: 관리 (4절 켜기·끄기, 계속 보관, 제거)

    @Test("스위치는 반대 값을 보내고, 바꾸는 중에는 이유와 함께 잠긴다")
    func switches() {
        #expect(Plan.enabledSwitch(F.state()) == nil, "직원의 스킬이 아니면 스위치가 없다")
        #expect(Plan.lockSwitch(F.state()) == nil)

        let on = Plan.enabledSwitch(F.installed())
        #expect(on?.isOn == true)
        #expect(on?.control.action == .setEnabled(itemID: F.itemID, false))
        let off = Plan.enabledSwitch(F.installed { $0.item.enabled = false })
        #expect(off?.isOn == false)
        #expect(off?.control.action == .setEnabled(itemID: F.itemID, true))

        let toggling = Plan.enabledSwitch(F.installed { $0.item.toggling = true })
        #expect(toggling?.control.action == nil)
        #expect(toggling?.control.reason?.isEmpty == false)

        let lock = Plan.lockSwitch(F.installed())
        #expect(lock?.isOn == false)
        #expect(lock?.control.title == "계속 보관")
        #expect(lock?.control.action == .setLocked(itemID: F.itemID, true))
        #expect(lock?.note == "켜면 자동 정리에서 빠지고 직원이 내용도 고칠 수 없어요.")
        #expect(Plan.lockSwitch(F.installed { $0.item.locked = true })?.control.action == .setLocked(itemID: F.itemID, false))
    }

    @Test("고치기는 고칠 수 있을 때만 있다")
    func edit() {
        #expect(Plan.edit(F.installed()) == nil)
        let control = Plan.edit(F.installed { $0.canEdit = true })
        #expect(control?.title == "고치기")
        #expect(control?.action == .openEdit)
    }

    @Test("제거는 두 번 눌러 확인하고, 제거할 수 없으면 버튼 대신 이유가 있다")
    func remove() {
        let first = Plan.remove(F.installed())
        #expect(first?.title == "제거")
        #expect(first?.action == .remove)

        let armed = Plan.remove(F.installed { $0.removeArmed = true })
        #expect(armed?.title == "한 번 더 누르면 제거")
        #expect(armed?.action == .remove)

        let removing = Plan.remove(F.installed { $0.removing = true })
        #expect(removing?.action == nil)
        #expect(removing?.reason?.isEmpty == false)

        let builtin = F.installed { $0.canRemove = false; $0.removeBlockedReason = "기본 제공 스킬은 끄기만 할 수 있어요" }
        #expect(Plan.remove(builtin) == nil)
        #expect(Plan.removeBlocked(builtin) == "기본 제공 스킬은 끄기만 할 수 있어요")
        #expect(Plan.removeBlocked(F.installed()) == nil)
    }

    // MARK: 준비물과 키 (4.2절, REQ-SM-08)

    @Test("준비물은 쉬운 설명과 관계없이 키와 프로그램이 있으면 보인다")
    func requirements() {
        #expect(Plan.requirements(F.state()) == .hidden)
        #expect(Plan.requirements(F.state { $0.requirementsPhase = .loading }) == .loading)
        #expect(Plan.requirements(F.state { $0.requirementsPhase = .failed("이유") }) == .failed("이유"))
        #expect(Plan.requirements(F.state { $0.requirementsPhase = .ready }) == .empty)
        for explanation in [SkillExplanationState.none, .loading, .unavailable("AI 실패", retryable: true), .ready(F.explanation, byAI: true)] {
            let state = F.state {
                $0.explanation = explanation
                $0.requirementsPhase = .ready
                $0.keys = [F.key()]
                $0.commands = ["curl", "jq"]
            }
            #expect(Plan.requirements(state) == .list)
        }
        #expect(Plan.requirements(F.state { $0.requirementsPhase = .ready; $0.commands = ["curl"] }) == .list)
        #expect(Plan.commandsNote.contains("프로그램은 따로 설치해야 해요"))
    }

    @Test("키 줄은 SkillKeyState마다 다르고, 막힌 키와 이미 있는 키에는 저장 버튼이 없다")
    func keyStates() {
        func status(_ state: SkillKeyState, optional: Bool = false) -> Plan.KeyStatus { Plan.keyStatus(F.key(state: state, optional: optional)) }
        func save(_ state: SkillKeyState) -> SkillDetailControl? { Plan.keySave(F.key(state: state)) }

        #expect(status(.checking).tag == "확인 중" && status(.checking).busy)
        #expect(status(.waitingInstall).detail == "스킬을 설치한 뒤에 넣을 수 있어요.")
        #expect(status(.open).tag == "필요")
        #expect(status(.open, optional: true).tag == "선택")
        #expect(status(.saving).tag == "저장 중" && status(.saving).busy)
        #expect(status(.failed("이유")).tone == .bad)
        #expect(status(.alreadySet).tag == "설정됨")
        #expect(status(.alreadySet).detail == "바꾸려면 Hermes 웹 화면의 Keys에서 하세요.")
        #expect(status(.blocked("Hermes 로그인 키라서 여기서 넣을 수 없어요")).detail == "Hermes 로그인 키라서 여기서 넣을 수 없어요")
        #expect(status(.blocked("이유")).tone == .bad)

        for state in [SkillKeyState.checking, .waitingInstall, .alreadySet, .blocked("이유")] {
            #expect(save(state) == nil, "\(state)에는 저장 버튼이 없다")
        }
        #expect(save(.open)?.title == "저장")
        #expect(save(.failed("이유"))?.title == "저장")
        #expect(save(.saving)?.busy == true)
        #expect(save(.saving)?.reason?.isEmpty == false)
        #expect(save(.open)?.id == "skill.detail.key.save.DEMO_API_KEY")

        #expect(Plan.keyError(F.key(state: .failed("저장하지 못했어요")), notice: nil) == "저장하지 못했어요")
        #expect(Plan.keyError(F.key(state: .failed("저장하지 못했어요")), notice: "먼저") == "먼저")
        #expect(Plan.keyError(F.key(), notice: nil) == nil)
        #expect(Plan.keyAfterSave == "저장한 뒤에는 Hermes에서만 바꿀 수 있어요.")
    }

    @Test("키 받는 곳은 http와 https 주소만 연다")
    func keyHelp() {
        #expect(Plan.keyHelp(F.key(help: "https://example.com/keys"))?.absoluteString == "https://example.com/keys")
        #expect(Plan.keyHelp(F.key(help: "http://example.com/keys")) != nil)
        for bad in ["file:///etc/hosts", "javascript:alert(1)", "ftp://example.com/x", "hejo-chip://mention?v=mira", "example.com/keys", "https://"] {
            #expect(Plan.keyHelp(F.key(help: bad)) == nil, "\(bad)는 열지 않는다")
        }
        #expect(Plan.keyHelp(F.key()) == nil)
    }

    @Test("값이 생기거나 빌 때만 draftChanged를 보내고 내용은 넘기지 않는다")
    func draftDirty() {
        var draft = SkillKeyDraft()
        #expect(draft.edit("t", name: "DEMO_API_KEY") == .draftChanged(id: "key:DEMO_API_KEY", dirty: true))
        #expect(draft.edit("to", name: "DEMO_API_KEY") == nil)
        #expect(draft.edit(F.secret, name: "DEMO_API_KEY") == nil)
        #expect(draft.edit(F.secret, name: "DEMO_API_KEY") == nil)
        #expect(draft.discarded(name: "DEMO_API_KEY") == .draftChanged(id: "key:DEMO_API_KEY", dirty: false))
        #expect(draft.edit("", name: "DEMO_API_KEY") == .draftChanged(id: "key:DEMO_API_KEY", dirty: false))
        #expect(draft.text.isEmpty)
        #expect(draft.discarded(name: "DEMO_API_KEY") == nil)
    }

    @Test("저장은 앞뒤 공백·줄바꿈만 떼어 보내고, 비었거나 가운데 줄바꿈이면 보내지 않고 알린다")
    func draftSave() {
        var draft = SkillKeyDraft()
        _ = draft.edit("  \n\(F.secret)\n ", name: "DEMO_API_KEY")
        #expect(draft.count == F.secret.count)
        #expect(draft.save(F.key()) == .saveKey(name: "DEMO_API_KEY", value: F.secret))
        #expect(draft.notice == nil)
        #expect(draft.text == "  \n\(F.secret)\n ", "다듬은 값은 보낼 때만 쓰고 입력칸의 글은 그대로 둔다")

        // 따옴표·=·#·한글은 그대로 간다(5절).
        let odd = "\"a=b#c 한글'"
        _ = draft.edit(odd, name: "DEMO_API_KEY")
        #expect(draft.save(F.key(state: .failed("이유"))) == .saveKey(name: "DEMO_API_KEY", value: odd))

        _ = draft.edit("  \n ", name: "DEMO_API_KEY")
        #expect(draft.save(F.key()) == nil)
        #expect(draft.notice == SkillKeyDraft.emptyNotice)

        _ = draft.edit("tok_example\nsecond", name: "DEMO_API_KEY")
        #expect(draft.notice == nil, "고쳐 쓰면 알림을 지운다")
        #expect(draft.save(F.key()) == nil)
        #expect(draft.notice == SkillKeyDraft.newlineNotice)
    }

    @Test("저장 중이거나 넣을 수 없는 줄에서는 저장을 보내지 않는다")
    func draftSaveBlocked() {
        var draft = SkillKeyDraft()
        _ = draft.edit(F.secret, name: "DEMO_API_KEY")
        for state in [SkillKeyState.saving, .alreadySet, .blocked("이유"), .checking, .waitingInstall] {
            #expect(draft.save(F.key(state: state)) == nil, "\(state)")
        }
        #expect(draft.notice == nil)
    }

    @Test("스킬·직원·draftEpoch 중 하나라도 바뀌면 입력칸을 새로 만든다")
    func draftScope() {
        let base = Plan.draftScope(F.state(), key: "DEMO_API_KEY")
        #expect(base == Plan.draftScope(F.state { $0.error = "다른 값"; $0.keys = [F.key(state: .saving)] }, key: "DEMO_API_KEY"))
        #expect(base != Plan.draftScope(F.state { $0.draftEpoch = 1 }, key: "DEMO_API_KEY"))
        #expect(base != Plan.draftScope(F.state { $0.staff = F.other }, key: "DEMO_API_KEY"))
        #expect(base != Plan.draftScope(F.state { $0.item = SkillItem(id: "own:x", name: "x", title: "x", summary: "", origin: .agent, trust: .own, mark: .installed) }, key: "DEMO_API_KEY"))
        #expect(base != Plan.draftScope(F.state(), key: "OTHER_KEY"))
    }
}
