// T3: 키 규칙(핸드오프 4.2절, REQ-SM-08). 3~5단계와 저장 직전 다시 확인, 값이 남지 않는 것을 본다.
import Foundation
import HejoCore
import Testing
@testable import HejoApp

@Suite("스킬 장터 모델: 키 규칙")
@MainActor
struct SkillKeyRuleTests {
    /// 가짜 비밀 표식. 따옴표·`=`·`#`·한글도 그대로 가야 한다.
    private let marker = "tok_example_m1_marker \"q\"=#한글"
    private let keyName = "IMAGE_KEY"

    private func make(_ keys: [SkillKeyRequirement]? = nil, installed: Bool = true, _ setup: (inout M1Script) -> Void = { _ in }) async -> M1Rig {
        let keys = keys ?? [SkillKeyRequirement(name: keyName, prompt: "Image API key", help: "https://example.com/keys")]
        let rig = M1Rig(M1FakeHub {
            if installed { M1.preinstall(&$0, M1.sketch, name: "sketch") }
            $0.requirements = SkillRequirements(keys: keys, commands: ["curl", "jq"])
            setup(&$0)
        })
        await rig.start()
        await rig.open(M1.sketch)
        return rig
    }

    private func save(_ rig: M1Rig, _ value: String? = nil) async {
        await rig.send(.saveKey(name: keyName, value: value ?? marker))
    }

    // MARK: 보이기

    @Test func REQ08_AC01_AC05_키_이름_설명_상태와_외부_프로그램이_함께_나온다() async {
        let rig = await make([
            SkillKeyRequirement(name: "IMAGE_KEY", prompt: "Image API key", help: "https://example.com/keys"),
            SkillKeyRequirement(name: "EXTRA_KEY", prompt: "Optional", help: "javascript:alert(1)", optional: true),
        ]) { $0.env["atlas"] = ["EXTRA_KEY": HubKeyState(isSet: true, category: "skill")] }
        #expect(rig.detail?.requirementsPhase == .ready)
        #expect(rig.detail?.commands == ["curl", "jq"])
        let rows = rig.detail?.keys ?? []
        #expect(rows.map(\.name) == ["IMAGE_KEY", "EXTRA_KEY"])
        #expect(rows.first?.prompt == "Image API key")
        #expect(rows.first?.help == URL(string: "https://example.com/keys"))
        #expect(rows.first?.state == .open)
        #expect(rows.last?.state == .alreadySet)
        #expect(rows.last?.optional == true)
        #expect(rows.last?.help == nil)
    }

    @Test func REQ08_AC01_설치가_끝난_스킬에만_키_칸을_연다() async {
        let rig = await make(installed: false) { $0.effects["install"] = M1.installs(M1.sketch, name: "sketch") }
        #expect(rig.key(keyName) == .waitingInstall)
        await save(rig)
        #expect(rig.hub.count("saveKey") == 0)
        #expect(rig.hub.count("keys") == 0)

        await rig.send(.install(itemID: M1.hubID(M1.sketch)))
        #expect(rig.detail?.primary == .ready)
        #expect(rig.key(keyName) == .open)
    }

    // MARK: 막는 단계

    @Test(arguments: ["PATH", "PYTHONPATH", "LD_PRELOAD", "HERMES_HOME", "HERMES_CUSTOM_X_API_KEY"])
    func REQ08_AC07_1단계_reserved로_온_이름은_저장_요청이_0번이다(_ name: String) async {
        let rig = await make([SkillKeyRequirement(name: name, blocked: .reserved)])
        #expect(rig.key(name) == .blocked("실행 환경을 바꾸는 이름이라 넣을 수 없어요"))
        await rig.send(.saveKey(name: name, value: marker))
        #expect(rig.hub.count("saveKey") == 0)
        // 플러그인이 막은 이름은 Hermes 키 목록을 볼 필요도 없다.
        #expect(rig.hub.count("keys") == 0)
    }

    @Test(arguments: [SkillKeyRequirement.Block.referenced, .unverified])
    func REQ08_AC07_2단계_참조되거나_확인하지_못한_이름은_저장_요청이_0번이다(_ block: SkillKeyRequirement.Block) async {
        let rig = await make([SkillKeyRequirement(name: keyName, blocked: block)])
        guard case .blocked(let reason) = rig.key(keyName) else { Issue.record("막혀야 한다"); return }
        #expect(reason == (block == .referenced ? "직원 설정이 쓰고 있는 이름이라 넣을 수 없어요" : "이름을 확인하지 못해 넣을 수 없어요"))
        await save(rig)
        #expect(rig.hub.count("saveKey") == 0)
    }

    @Test func REQ08_AC07_3단계_메신저_키는_저장_요청이_0번이다() async {
        let rig = await make { $0.messaging = ["IMAGE_KEY", "TELEGRAM_BOT_TOKEN"] }
        #expect(rig.key(keyName) == .blocked("메신저가 쓰는 키라 여기서 넣을 수 없어요"))
        await save(rig)
        #expect(rig.hub.count("saveKey") == 0)
    }

    @Test(arguments: [
        HubKeyState(isSet: false, category: "skill", ownedByProvider: true),
        HubKeyState(isSet: false, category: "tool", channelManaged: true),
        HubKeyState(isSet: false, category: "provider"),
        HubKeyState(isSet: false, category: "messaging"),
        HubKeyState(isSet: true, category: "provider", ownedByProvider: true),
    ])
    func REQ08_AC07_4단계_모델_키와_분류가_skill_tool이_아닌_키는_비어_있어도_저장_요청이_0번이다(_ key: HubKeyState) async {
        let rig = await make { $0.env["atlas"] = ["IMAGE_KEY": key] }
        #expect(rig.key(keyName) == .blocked("Hermes 로그인 키라 여기서 넣을 수 없어요"))
        await save(rig)
        #expect(rig.hub.count("saveKey") == 0)
    }

    @Test(arguments: ["skill", "tool", "custom"])
    func REQ08_AC06_이미_있는_키는_분류와_관계없이_설정됨만_보이고_저장_요청이_0번이다(_ category: String) async {
        let rig = await make { $0.env["atlas"] = ["IMAGE_KEY": HubKeyState(isSet: true, category: category)] }
        #expect(rig.key(keyName) == .alreadySet)
        #expect(rig.key(keyName)?.showsField == false)
        await save(rig)
        #expect(rig.hub.count("saveKey") == 0)
        #expect(rig.hub.savedSecrets.isEmpty)
    }

    @Test func REQ08_AC07_비어_있는_custom_키는_이름을_확인하지_못한_것으로_막는다() async {
        let rig = await make { $0.env["atlas"] = ["IMAGE_KEY": HubKeyState(isSet: false, category: "custom")] }
        #expect(rig.key(keyName) == .blocked("이름을 확인하지 못해 넣을 수 없어요"))
        await save(rig)
        #expect(rig.hub.count("saveKey") == 0)
    }

    @Test(arguments: ["messaging", "keys"])
    func REQ08_AC07_조회가_하나라도_실패하면_막는다(_ method: String) async {
        let rig = await make { $0.failures[method] = M1.serverFailure }
        #expect(rig.key(keyName) == .blocked("키 상태를 확인하지 못해 넣을 수 없어요"))
        await save(rig)
        #expect(rig.hub.count("saveKey") == 0)
    }

    @Test func REQ08_AC07_준비물_조회가_실패하면_키_칸이_없다() async {
        let rig = await make { $0.failures["requirements"] = M1.serverFailure }
        guard case .failed = rig.detail?.requirementsPhase else { Issue.record("실패가 보여야 한다"); return }
        #expect(rig.detail?.keys.isEmpty == true)
        await save(rig)
        #expect(rig.hub.count("saveKey") == 0)
    }

    // MARK: 저장

    @Test func REQ02_AC01_키_저장_정상_다섯_단계를_다시_확인하고_받은_값_그대로_보낸_뒤_is_set을_확인한다() async {
        let rig = await make()
        let before = rig.hub.calls.count
        await save(rig)
        let calls = Array(rig.hub.calls.dropFirst(before))
        #expect(calls == ["requirements atlas", "messaging atlas", "keys atlas", "saveKey IMAGE_KEY atlas", "keys atlas"])
        #expect(rig.hub.savedSecrets == [marker])
        #expect(rig.key(keyName) == .alreadySet)
        #expect(rig.job(.key)?.phase == .departed)
        #expect(rig.job(.key)?.detail == "IMAGE_KEY 키 저장 완료")
        #expect(rig.job(.key)?.staffName == "아틀라스")
        // 다른 직원의 설정은 건드리지 않는다.
        #expect(rig.hub.calls.allSatisfy { !$0.hasPrefix("saveKey") || $0.hasSuffix(" atlas") })
        #expect(!rig.leaks("tok_example_m1_marker"))
    }

    @Test func REQ02_AC03_키_저장을_두_번_눌러도_요청은_한_번이다() async {
        let rig = await make()
        rig.hub.hold("saveKey")
        rig.model.send(.saveKey(name: keyName, value: marker))
        rig.model.send(.saveKey(name: keyName, value: marker))
        #expect(await rig.parked("saveKey"))
        #expect(rig.key(keyName) == .saving)
        rig.model.send(.saveKey(name: keyName, value: marker))
        rig.hub.release("saveKey")
        await rig.model.settled()
        #expect(rig.hub.count("saveKey") == 1)
        #expect(rig.hub.count("requirements") == 2)
    }

    @Test func REQ02_AC01_키_저장_실패_입력칸을_남기고_오류_글에_값이_없다() async {
        let rig = await make()
        // Hermes 오류 글에 보낸 값이 섞여 온 경우.
        rig.hub.edit { $0.failures["saveKey"] = HejoError.http(status: 400, ServerMessage(message: "invalid value tok_example_m1_marker")) }
        await save(rig)
        guard case .failed(let reason) = rig.key(keyName) else { Issue.record("실패가 보여야 한다"); return }
        #expect(reason.hasPrefix("저장하지 못했어요"))
        #expect(rig.key(keyName)?.showsField == true)
        #expect(rig.job(.key)?.phase == .delayed)
        #expect(!rig.leaks("tok_example_m1_marker"))

        // 다시 누르면 다시 확인하고 보낸다.
        rig.hub.edit { $0.failures["saveKey"] = nil }
        await save(rig)
        #expect(rig.hub.count("saveKey") == 2)
        #expect(rig.key(keyName) == .alreadySet)
    }

    @Test func REQ02_AC01_저장_뒤_is_set을_확인하지_못하면_성공이라고_하지_않는다() async {
        let rig = await make()
        rig.hub.hold("saveKey")
        rig.model.send(.saveKey(name: keyName, value: marker))
        #expect(await rig.parked("saveKey"))
        rig.hub.edit { $0.failures["keys"] = M1.serverFailure }
        rig.hub.release("saveKey")
        await rig.model.settled()
        guard case .failed = rig.key(keyName) else { Issue.record("확인 실패가 보여야 한다"); return }
        #expect(rig.job(.key)?.phase == .delayed)
    }

    @Test(arguments: ["requirements", "messaging", "keys"])
    func REQ08_AC07_저장_직전_조회가_하나라도_실패하면_저장_요청이_0번이다(_ method: String) async {
        let rig = await make()
        #expect(rig.key(keyName) == .open)
        rig.hub.edit { $0.failures[method] = M1.serverFailure }
        await save(rig)
        #expect(rig.hub.count("saveKey") == 0)
        #expect(rig.hub.savedSecrets.isEmpty)
        // 값은 입력칸에 남는다.
        #expect(rig.key(keyName)?.showsField == true)
        #expect(rig.job(.key) == nil)
    }

    @Test func REQ08_AC07_저장_직전에_값이_생겼으면_저장_요청이_0번이다() async {
        let rig = await make()
        rig.hub.edit { $0.env["atlas"] = ["IMAGE_KEY": HubKeyState(isSet: true, category: "skill")] }
        await save(rig)
        #expect(rig.hub.count("saveKey") == 0)
        #expect(rig.key(keyName) == .alreadySet)
    }

    @Test func REQ08_AC07_저장_직전에_막힌_이름이_됐으면_저장_요청이_0번이다() async {
        let rig = await make()
        rig.hub.edit { $0.requirements = SkillRequirements(keys: [SkillKeyRequirement(name: "IMAGE_KEY", blocked: .referenced)]) }
        await save(rig)
        #expect(rig.hub.count("saveKey") == 0)
        #expect(rig.key(keyName) == .blocked("직원 설정이 쓰고 있는 이름이라 넣을 수 없어요"))

        let other = await make()
        other.hub.edit { $0.messaging = ["IMAGE_KEY"] }
        await save(other)
        #expect(other.hub.count("saveKey") == 0)

        let gone = await make()
        gone.hub.edit { $0.requirements = SkillRequirements() }
        await save(gone)
        #expect(gone.hub.count("saveKey") == 0)
    }

    @Test(arguments: ["", "   ", "\n", "tok_example\nsecond", "tok_example\n", "tok_example\r\nx"])
    func REQ02_AC01_비었거나_줄바꿈이_있는_값은_거절한다(_ value: String) async {
        let rig = await make()
        let before = rig.hub.calls.count
        await save(rig, value)
        #expect(rig.hub.calls.count == before)
        guard case .failed = rig.key(keyName) else { Issue.record("거절 이유가 보여야 한다"); return }
    }

    // MARK: 직원·연결 바꾸기

    @Test func REQ08_AC03_보낸_뒤_직원을_바꾸면_결과는_원래_직원_이름으로_안내판에만_적고_다시_보내지_않는다() async {
        let rig = await make()
        rig.hub.hold("saveKey")
        rig.model.send(.saveKey(name: keyName, value: marker))
        #expect(await rig.parked("saveKey"))
        rig.model.send(.selectStaff(profile: "nova"))
        #expect(await waitUntil { rig.hub.calls("agentConfig").contains("agentConfig nova") && rig.detail?.requirementsPhase == .ready })
        rig.hub.release("saveKey")
        await rig.model.settled()

        #expect(rig.hub.calls("saveKey") == ["saveKey IMAGE_KEY atlas"])
        #expect(rig.job(.key)?.staffName == "아틀라스")
        #expect(rig.job(.key)?.detail == "IMAGE_KEY 키 저장 완료")
        // 새 직원 화면: 그 직원에게는 설치되지 않았고, 저장 결과도 쓰지 않는다.
        #expect(rig.detail?.staff.profile == "nova")
        #expect(rig.key(keyName) == .waitingInstall)
        #expect(!rig.leaks("tok_example_m1_marker"))
    }

    @Test func REQ08_AC03_확인하는_사이_직원을_바꾸면_보내지_않는다() async {
        let rig = await make()
        rig.hub.hold("messaging")
        rig.model.send(.saveKey(name: keyName, value: marker))
        #expect(await rig.parked("messaging"))
        rig.model.send(.selectStaff(profile: "nova"))
        rig.hub.release("messaging")
        await rig.model.settled()
        #expect(rig.hub.count("saveKey") == 0)
        #expect(rig.hub.savedSecrets.isEmpty)
        #expect(rig.job(.key) == nil)
    }

    @Test func REQ08_AC03_AC04_값은_저장_실패_취소_직원_바꾸기_뒤에도_상태와_UserDefaults에_없다() async {
        let rig = await make()
        rig.hub.edit { $0.failures["saveKey"] = M1.serverFailure }
        await save(rig)
        #expect(!rig.leaks("tok_example_m1_marker"))
        let epoch = rig.detail?.draftEpoch ?? -1

        // 쓰던 값이 있는 채로 직원을 바꾸면 먼저 묻고, 취소하면 그대로다.
        await rig.send(.draftChanged(id: "key:IMAGE_KEY", dirty: true))
        await rig.send(.selectStaff(profile: "nova"))
        #expect(rig.state.prompt == .discardDraft)
        #expect(rig.state.selectedStaff?.profile == "atlas")
        await rig.send(.cancelPrompt)
        #expect(rig.state.prompt == nil)
        #expect(rig.state.selectedStaff?.profile == "atlas")
        #expect(rig.detail?.draftEpoch == epoch)

        // 확인하면 입력칸을 새로 만들게 해 값을 메모리에서 지운다.
        await rig.send(.selectStaff(profile: "nova"))
        await rig.send(.confirmPrompt)
        #expect(rig.state.selectedStaff?.profile == "nova")
        #expect((rig.detail?.draftEpoch ?? -1) > epoch)
        #expect(!rig.leaks("tok_example_m1_marker"))
        #expect(rig.defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("hejo.skills") } == [])
    }

    @Test func REQ08_AC03_연결이_바뀌면_묻지_않고_비운다() async {
        let rig = await make()
        await rig.send(.draftChanged(id: "key:IMAGE_KEY", dirty: true))
        let counter = rig.model.draftCounter
        rig.model.connect(rig.hub, connectionID: "c2")
        #expect(rig.state.prompt == nil)
        #expect(rig.detail == nil)
        #expect(rig.model.dirty.isEmpty)
        #expect(rig.model.draftCounter > counter)
        await rig.model.settled()
        await rig.open(M1.sketch)
        #expect((rig.detail?.draftEpoch ?? -1) > counter)
    }

    @Test func REQ09_잃지_않기_새로고침과_직원_목록_갱신에도_열린_키_칸과_창이_그대로다() async {
        let rig = await make()
        await rig.send(.draftChanged(id: "key:IMAGE_KEY", dirty: true))
        await rig.send(.openCreate)
        await rig.send(.draftChanged(id: "sheet", dirty: true))
        let epoch = rig.detail?.draftEpoch
        rig.hub.edit { $0.agents.append(AgentSummary(profile: "luna", displayName: "루나")) }
        await rig.send(.reload)
        rig.model.appear()
        await rig.model.settled()
        #expect(rig.state.staff.count == 3)
        #expect(rig.state.prompt == nil)
        #expect(rig.key(keyName) == .open)
        #expect(rig.detail?.draftEpoch == epoch)
        #expect(rig.state.sheet?.kind == .create)
        #expect(rig.model.dirty == ["key:IMAGE_KEY", "sheet"])
    }
}
