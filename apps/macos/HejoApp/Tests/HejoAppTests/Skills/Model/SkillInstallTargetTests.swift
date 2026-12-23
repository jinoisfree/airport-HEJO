// T4: 설치 식별자와 공식과 이름이 같은 스킬(핸드오프 6.3절, REQ-SC-01 AC-05).
import Foundation
import HejoCore
import Testing
@testable import HejoApp

@Suite("스킬 장터 모델: 설치 식별자")
@MainActor
struct SkillInstallTargetTests {
    /// ClawHub 줄. 목록의 식별자는 짧은 이름이다.
    private static let claw = HubSkill(identifier: "voice-notes", name: "Voice Notes", description: "Record notes.", source: "clawhub", trustLevel: "community")
    private static let github = HubSkill(identifier: "example/skills/voice-notes", name: "voice-notes", description: "Other notes.", source: "github", trustLevel: "trusted")
    /// 공식 스킬과 끝 이름이 같은 외부 줄.
    private static let twin = HubSkill(identifier: "stocks", name: "stocks", description: "Not the official one.", source: "clawhub", trustLevel: "community")
    private static let reason = "같은 이름의 공식 스킬이 있어 여기서는 설치할 수 없어요"

    private func make(_ skill: HubSkill, _ setup: (inout M1Script) -> Void = { _ in }) async -> M1Rig {
        let rig = M1Rig(M1FakeHub {
            $0.catalogSkills = [skill]
            setup(&$0)
        })
        await rig.start()
        return rig
    }

    // MARK: 1차 판정 표를 전체 목록의 줄로 다시

    struct Judgement: CustomTestStringConvertible, Sendable {
        let testDescription: String
        let setup: @Sendable (inout M1Script) -> Void
        let primary: SkillPrimary
        let mark: SkillInstallMark
        let installs: Int
    }

    nonisolated static let job = "skills-install-voice-notes"
    nonisolated static let table: [Judgement] = [
        Judgement(testDescription: "모두 만족", setup: { $0.effects["install"] = M1.installs("clawhub/voice-notes", name: "voice-notes") },
                  primary: .ready, mark: .installed, installs: 1),
        Judgement(testDescription: "종료 코드 0인데 장부에 없음", setup: { _ in },
                  primary: .retry("설치가 끝났다고 했지만 설치 기록에 없어요"), mark: .none, installs: 1),
        Judgement(testDescription: "짧은 이름으로 장부에 생김", setup: { $0.effects["install"] = M1.installs("voice-notes", name: "voice-notes") },
                  primary: .disabled("다른 출처의 같은 이름 스킬이에요"), mark: .conflict, installs: 1),
        Judgement(testDescription: "꺼져 있음", setup: { $0.effects["install"] = M1.installs("clawhub/voice-notes", name: "voice-notes", enabled: false) },
                  primary: .enable, mark: .disabled, installs: 1),
        Judgement(testDescription: "직원 목록에 없음", setup: { $0.effects["install"] = M1.installs("clawhub/voice-notes", name: "voice-notes", listed: false) },
                  primary: .recheck("설치했지만 목록에서 확인하지 못했어요"), mark: .checking, installs: 1),
        Judgement(testDescription: "종료 코드 1", setup: { $0.statuses[job] = [M1.status(job, exit: 1, lines: ["boom"])] },
                  primary: .retry("boom"), mark: .none, installs: 1),
        Judgement(testDescription: "pid 다름", setup: { $0.statuses[job] = [M1.status(job, pid: 7)] },
                  primary: .retry("설치되지 않았어요"), mark: .none, installs: 1),
        Judgement(testDescription: "직원이 익힌 같은 이름", setup: { $0.installed["atlas"] = [InstalledSkill(name: "Voice-Notes", provenance: "agent")] },
                  primary: .disabled("같은 이름의 스킬이 이미 있어요"), mark: .conflict, installs: 0),
        Judgement(testDescription: "검사에서 막힘", setup: {
            $0.scans["clawhub/voice-notes"] = HubScan(name: "voice-notes", identifier: "clawhub/voice-notes", verdict: "dangerous", policy: "block")
        }, primary: .disabled("검사에서 위험한 내용이 나와 설치할 수 없어요"), mark: .blocked, installs: 0),
    ]

    @Test(arguments: table)
    func REQ01_AC05_전체_목록의_줄도_1차와_같은_표로_판정한다(_ row: Judgement) async {
        let rig = await make(Self.claw, row.setup)
        await rig.open("voice-notes")
        await rig.send(.install(itemID: M1.hubID("voice-notes")))
        #expect(rig.detail?.primary == row.primary)
        #expect(rig.browseItem("voice-notes")?.mark == row.mark)
        #expect(rig.hub.count("install") == row.installs)
    }

    /// Hermes는 끝 이름이 공식과 같은 외부 식별자의 미리보기로 공식 스킬을 준다.
    private static func official(_ script: inout M1Script) {
        script.previews["clawhub/stocks"] = HubPreview(identifier: M1.stocks, name: "stocks", source: "official", skillMD: "# OFFICIAL_BODY", files: ["SKILL.md"])
        script.requirements = SkillRequirements(keys: [SkillKeyRequirement(name: "STOCK_KEY")], commands: ["curl"])
    }

    private func expectBlocked(_ rig: M1Rig, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(rig.detail?.primary == .disabled(Self.reason), sourceLocation: sourceLocation)
        #expect(rig.detail?.scan == nil, sourceLocation: sourceLocation)
        #expect(rig.detail?.documentPhase == .failed(Self.reason), sourceLocation: sourceLocation)
        #expect(rig.detail?.requirementsPhase == .idle, sourceLocation: sourceLocation)
        #expect(rig.detail?.document == "", sourceLocation: sourceLocation)
        #expect(rig.detail?.files == [], sourceLocation: sourceLocation)
        #expect(rig.detail?.keys == [], sourceLocation: sourceLocation)
        #expect(rig.detail?.commands == [], sourceLocation: sourceLocation)
    }

    // MARK: 식별자

    @Test func REQ01_AC05_ClawHub의_짧은_이름만_출처를_붙인다() {
        #expect(SkillInstallTarget.identifier(Self.claw) == "clawhub/voice-notes")
        #expect(SkillInstallTarget.identifier(HubSkill(identifier: "team/notes", name: "n", source: "clawhub")) == "team/notes")
        #expect(SkillInstallTarget.identifier(HubSkill(identifier: "notes", name: "n", source: "lobehub")) == "notes")
        #expect(SkillInstallTarget.identifier(Self.github) == Self.github.identifier)
        #expect(SkillInstallTarget.identifier(M1.catalog[0]) == M1.stocks)
    }

    @Test func REQ01_AC05_ClawHub_줄의_세_요청은_clawhub을_붙여_보내고_줄과_장부_판정은_그대로다() async {
        let rig = await make(Self.claw) { $0.effects["install"] = M1.installs("clawhub/voice-notes", name: "voice-notes") }
        await rig.open("voice-notes")
        #expect(rig.detail?.documentPhase == .ready)
        await rig.send(.scan)
        #expect(rig.detail?.scan == .safe)
        await rig.send(.install(itemID: M1.hubID("voice-notes")))
        #expect(rig.hub.calls("preview") == ["preview clawhub/voice-notes atlas", "preview clawhub/voice-notes atlas"])
        #expect(rig.hub.calls("scan") == ["scan clawhub/voice-notes atlas", "scan clawhub/voice-notes atlas"])
        #expect(rig.hub.calls("install") == ["install clawhub/voice-notes atlas"])
        #expect(rig.job(.install)?.detail == "설치 완료")
        #expect(rig.detail?.primary == .ready)
        #expect(rig.detail?.item.identifier == "voice-notes")
        #expect(rig.browseItem("voice-notes")?.id == M1.hubID("voice-notes"))
        #expect(rig.browseItem("voice-notes")?.mark == .installed)
        #expect(rig.model.runs.keys.map(\.identifier) == ["voice-notes"])
    }

    /// 둘러보기의 열쇠는 `voice-notes`, 설치됨 탭의 열쇠는 `clawhub/voice-notes`다.
    @Test func REQ02_AC01_둘러보기에서_설치한_ClawHub_스킬을_설치됨에서_제거하면_설치_기록도_지워진다() async {
        let rig = await make(Self.claw) {
            $0.effects["install"] = M1.installs("clawhub/voice-notes", name: "voice-notes")
            $0.effects["uninstall"] = { script, profile in
                script.ledger[profile] = [:]
                script.installed[profile] = []
            }
        }
        await rig.open("voice-notes")
        await rig.send(.install(itemID: M1.hubID("voice-notes")))
        #expect(rig.detail?.primary == .ready)
        await rig.send(.selectTab(.library))
        let own = rig.libraryItem("voice-notes")
        await rig.send(.select(itemID: own?.id ?? ""))
        #expect(rig.detail?.canRemove == true)
        await rig.send(.remove)
        await rig.send(.remove)
        #expect(rig.job(.uninstall)?.detail == "제거 완료")
        #expect(rig.model.runs.isEmpty)
        await rig.send(.selectTab(.browse))
        #expect(rig.browseItem("voice-notes")?.mark == SkillInstallMark.none)
        #expect(rig.detail?.primary == .install)
    }

    @Test func REQ01_AC05_검사_결과가_짧은_이름으로_와도_같은_스킬로_본다() async {
        let rig = await make(Self.claw) {
            $0.scans["clawhub/voice-notes"] = HubScan(name: "voice-notes", identifier: "voice-notes")
            $0.effects["install"] = M1.installs("clawhub/voice-notes", name: "voice-notes")
        }
        await rig.send(.install(itemID: M1.hubID("voice-notes")))
        #expect(rig.job(.install)?.detail == "설치 완료")
    }

    @Test func REQ01_AC05_다른_출처의_식별자는_바꾸지_않는다() async {
        let rig = await make(Self.github) { $0.effects["install"] = M1.installs(Self.github.identifier, name: "voice-notes") }
        await rig.open(Self.github.identifier)
        await rig.send(.install(itemID: M1.hubID(Self.github.identifier)))
        #expect(rig.hub.calls("install") == ["install example/skills/voice-notes atlas"])
        #expect(rig.detail?.primary == .ready)
    }

    // MARK: 공식과 같은 이름

    @Test(arguments: [("official", "stocks"), ("", M1.stocks), ("official", M1.stocks)])
    func REQ01_AC05_출처나_식별자가_공식이면_바뀐_것으로_본다(_ source: String, _ identifier: String) {
        #expect(SkillInstallTarget.replacedByOfficial(Self.twin, HubPreview(identifier: identifier, name: "stocks", source: source)))
        // 처음부터 공식인 줄에는 해당하지 않는다.
        #expect(!SkillInstallTarget.replacedByOfficial(M1.catalog[0], HubPreview(identifier: identifier, name: "stocks", source: source)))
        #expect(!SkillInstallTarget.replacedByOfficial(Self.twin, HubPreview(identifier: "stocks", name: "stocks", source: "clawhub")))
    }

    @Test func REQ01_AC05_공식으로_바뀌어_오면_원문과_검사를_보이지_않고_이유를_버튼_자리에_보인다() async {
        let rig = await make(Self.twin, Self.official)
        await rig.open("stocks")
        expectBlocked(rig)
        await rig.send(.scan)
        #expect(rig.hub.count("scan") == 0)
        #expect(rig.hub.count("requirements") == 0)
        expectBlocked(rig)
        #expect(!String(describing: rig.state).contains("OFFICIAL_BODY"))
        // 공식 줄 자체는 그대로 열리고 설치할 수 있다.
        await rig.open(M1.stocks)
        #expect(rig.detail?.primary == .install)
        #expect(rig.detail?.scan == .notScanned)
    }

    @Test func REQ01_AC05_목록에서_바로_설치해도_검사와_설치_요청이_0번이고_이유가_보인다() async {
        let rig = await make(Self.twin, Self.official)
        await rig.send(.install(itemID: M1.hubID("stocks")))
        #expect(rig.hub.count("scan") == 0)
        #expect(rig.hub.count("install") == 0)
        #expect(rig.job(.install)?.phase == .delayed)
        #expect(rig.job(.install)?.detail.contains(Self.reason) == true)
        #expect(rig.browseItem("stocks")?.mark == .blocked)
        await rig.open("stocks")
        expectBlocked(rig)
    }

    @Test func REQ01_AC05_상세를_연_뒤_이름이_같은_공식_스킬이_생기면_설치_전_확인이_상세까지_바꾼다() async {
        let rig = await make(Self.twin)
        await rig.open("stocks")
        await rig.send(.scan)
        #expect(rig.detail?.scan == .safe)
        #expect(rig.detail?.primary == .install)
        rig.hub.edit(Self.official)
        await rig.send(.install(itemID: M1.hubID("stocks")))
        #expect(rig.hub.count("scan") == 1)
        #expect(rig.hub.count("install") == 0)
        expectBlocked(rig)
    }

    @Test func REQ01_AC05_원문보다_늦게_온_검사_결과가_막은_상태를_덮지_않는다() async {
        let rig = await make(Self.twin) {
            Self.official(&$0)
            $0.scans["clawhub/stocks"] = HubScan(name: "stocks", identifier: "clawhub/stocks", verdict: "dangerous", policy: "block")
        }
        rig.hub.hold("preview")
        rig.hub.hold("scan")
        rig.model.send(.select(itemID: M1.hubID("stocks")))
        rig.model.send(.scan)
        #expect(await rig.parked("preview"))
        #expect(await rig.parked("scan"))
        rig.hub.release("preview")
        #expect(await waitUntil { rig.detail?.scan == nil })
        rig.hub.release("scan")
        await rig.model.settled()
        expectBlocked(rig)
    }

    @Test func REQ01_AC05_검사가_먼저_공식_스킬의_결과를_주면_안전이라고_보이지_않는다() async {
        let rig = await make(Self.twin) {
            Self.official(&$0)
            $0.scans["clawhub/stocks"] = HubScan(name: "stocks", identifier: M1.stocks)
        }
        rig.hub.hold("preview")
        rig.model.send(.select(itemID: M1.hubID("stocks")))
        #expect(await rig.parked("preview"))
        rig.model.send(.scan)
        #expect(await waitUntil { rig.detail?.scan == nil })
        expectBlocked(rig)
        rig.hub.release("preview")
        await rig.model.settled()
        expectBlocked(rig)
    }

    @Test func REQ01_AC05_앞서_떠_있던_준비물과_설명의_늦은_답이_막은_상태를_덮지_않는다() async {
        let rig = await make(Self.twin) { $0.explainGenerated = SkillExplainReply(explanation: M1.texts.entries[M1.sheet]) }
        rig.hub.hold("requirements")
        rig.hub.hold("explain")
        rig.model.send(.select(itemID: M1.hubID("stocks")))
        #expect(await rig.parked("requirements"))
        #expect(await rig.parked("explain"))
        // 준비물을 기다리는 사이 다시 읽었더니 공식 스킬이 왔다.
        rig.hub.edit(Self.official)
        rig.model.send(.retryDocument)
        #expect(await waitUntil { rig.detail?.scan == nil })
        rig.hub.release("requirements")
        rig.hub.release("explain")
        await rig.model.settled()
        expectBlocked(rig)
    }

    // MARK: 1차 판정은 그대로

    @Test func REQ01_AC05_같은_공식_스킬이_설치돼_있으면_1차처럼_이름이_겹친다고_보인다() async {
        let rig = await make(Self.twin) {
            Self.official(&$0)
            M1.preinstall(&$0, M1.stocks, name: "stocks")
        }
        #expect(rig.browseItem("stocks")?.mark == .conflict)
        await rig.open("stocks")
        #expect(rig.detail?.primary == .disabled("같은 이름의 스킬이 이미 있어요"))
        await rig.send(.install(itemID: M1.hubID("stocks")))
        #expect(rig.hub.count("scan") == 0)
        #expect(rig.hub.count("install") == 0)
        #expect(rig.job(.install)?.detail == "같은 이름의 스킬이 이미 있어요")
    }

    @Test func REQ01_AC05_이_식별자가_장부에_있으면_이미_설치된_것으로_보인다() async {
        let rig = await make(Self.twin) {
            Self.official(&$0)
            M1.preinstall(&$0, "clawhub/stocks", name: "stocks")
            $0.contents["atlas/stocks"] = "---\nname: stocks\ndescription: d\n---\n\nMINE"
        }
        await rig.open("stocks")
        #expect(rig.detail?.primary == .ready)
        #expect(rig.detail?.canRemove == true)
        // `설치됨` 탭에서는 공식 원문 대신 직원이 가진 글을 보인다.
        await rig.send(.selectTab(.library))
        await rig.send(.select(itemID: SkillItem.ownID("stocks")))
        #expect(rig.detail?.document == "MINE")
        #expect(rig.detail?.primary == .ready)
    }
}
