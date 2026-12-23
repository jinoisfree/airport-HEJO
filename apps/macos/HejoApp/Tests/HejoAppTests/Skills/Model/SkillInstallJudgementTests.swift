// T3: 설치·제거 판정(핸드오프 4.1절). 기대값은 4.1절 표와 8절 표에서 가져온다.
import Foundation
import HejoCore
import Testing
@testable import HejoApp

@Suite("스킬 장터 모델: 설치 판정")
@MainActor
struct SkillInstallJudgementTests {
    private let stocksID = M1.hubID(M1.stocks)

    private func make(_ setup: (inout M1Script) -> Void = { _ in }) async -> M1Rig {
        let rig = M1Rig(M1FakeHub(setup))
        await rig.start()
        await rig.open(M1.stocks)
        return rig
    }

    // MARK: 완료 판정 표

    @Test func REQ03_AC01_설치_버튼_정상_판정_셋을_모두_만족하면_설치_완료() async {
        let rig = await make {
            $0.effects["install"] = M1.installs(M1.stocks, name: "stocks")
            $0.statuses[M1.stocksJob] = [M1.status(running: true), M1.status(lines: ["Installed: finance/stocks"])]
        }
        #expect(rig.detail?.primary == .install)
        await rig.send(.install(itemID: stocksID))

        let calls = rig.hub.calls
        #expect(rig.hub.calls("install") == ["install official/finance/stocks atlas"])
        // 사전 확인 → 검사 → 설치 요청 → 1초마다 상태 → 장부와 목록.
        let install = calls.firstIndex(of: "install official/finance/stocks atlas") ?? -1
        #expect((calls.lastIndex(of: "content stocks atlas") ?? .max) < install)
        #expect((calls.lastIndex(of: "scan official/finance/stocks atlas") ?? .max) < install)
        #expect(rig.hub.calls("status") == ["status skills-install-stocks", "status skills-install-stocks"])
        #expect(rig.clock.durations == [.seconds(1), .seconds(1)])
        #expect(calls.suffix(2) == ["sources atlas", "installed atlas"])

        let job = rig.job(.install)
        #expect(job?.phase == .departed)
        #expect(job?.phase.word == "DEPARTED")
        #expect(job?.detail == "설치 완료")
        #expect(job?.staffName == "아틀라스")
        #expect(rig.detail?.primary == .ready)
        #expect(rig.browseItem(M1.stocks)?.mark == .installed)
    }

    @Test func REQ03_AC01_AC04_종료코드_0인데_장부에_없으면_설치_실패() async {
        let rig = await make()
        await rig.send(.install(itemID: stocksID))
        #expect(rig.hub.count("install") == 1)
        #expect(rig.job(.install)?.phase == .delayed)
        #expect(rig.job(.install)?.detail.hasPrefix("설치 실패") == true)
        guard case .retry = rig.detail?.primary else { Issue.record("다시 설치가 보여야 한다: \(String(describing: rig.detail?.primary))"); return }
        #expect(rig.browseItem(M1.stocks)?.mark == SkillInstallMark.none)
    }

    @Test func REQ03_AC04_이름은_같고_식별자가_다르면_성공이_아니다() async {
        let rig = await make {
            $0.effects["install"] = M1.installs("skills-sh/example/skills/stocks", name: "stocks")
        }
        await rig.send(.install(itemID: stocksID))
        #expect(rig.job(.install)?.phase == .delayed)
        #expect(rig.job(.install)?.detail == "다른 출처의 같은 이름 스킬이에요")
        #expect(rig.detail?.primary == .disabled("다른 출처의 같은 이름 스킬이에요"))
        #expect(rig.browseItem(M1.stocks)?.mark == .conflict)
    }

    @Test func REQ03_AC04_설치했지만_꺼져_있으면_켜기를_보인다() async {
        let rig = await make { $0.effects["install"] = M1.installs(M1.stocks, name: "stocks", enabled: false) }
        await rig.send(.install(itemID: stocksID))
        #expect(rig.job(.install)?.phase == .delayed)
        #expect(rig.job(.install)?.detail == "설치했지만 꺼져 있어요")
        #expect(rig.detail?.primary == .enable)
        #expect(rig.browseItem(M1.stocks)?.mark == .disabled)

        await rig.send(.setEnabled(itemID: stocksID, true))
        #expect(rig.hub.calls("setSkill") == ["setSkill stocks true atlas"])
        #expect(rig.detail?.primary == .ready)
    }

    @Test func REQ03_AC01_장부에_있고_직원_목록에_없으면_다시_확인() async {
        let rig = await make { $0.effects["install"] = M1.installs(M1.stocks, name: "stocks", listed: false) }
        await rig.send(.install(itemID: stocksID))
        #expect(rig.job(.install)?.phase == .delayed)
        #expect(rig.job(.install)?.detail == "설치했지만 목록에서 확인하지 못했어요")
        #expect(rig.detail?.primary == .recheck("설치했지만 목록에서 확인하지 못했어요"))

        rig.hub.edit { $0.installed["atlas"] = [InstalledSkill(name: "stocks", provenance: "hub")] }
        await rig.send(.recheckInstall)
        #expect(rig.detail?.primary == .ready)
        #expect(rig.hub.count("install") == 1)
    }

    @Test func REQ03_AC04_이미_장부에_있으면_요청하지_않고_설치_완료라고_하지_않는다() async {
        let rig = await make()
        // 화면을 연 뒤 다른 곳에서 설치됐다. Hermes는 이때도 종료 코드 0을 준다.
        rig.hub.edit { M1.preinstall(&$0, M1.stocks, name: "stocks") }
        await rig.send(.install(itemID: stocksID))
        #expect(rig.hub.count("install") == 0)
        #expect(rig.hub.count("scan") == 0)
        #expect(rig.job(.install)?.detail == "이미 설치돼 있어요")
        #expect(rig.detail?.primary == .ready)
    }

    @Test func REQ03_AC04_이미_있지만_꺼져_있으면_켜기를_보이고_요청하지_않는다() async {
        let rig = await make()
        rig.hub.edit { M1.preinstall(&$0, M1.stocks, name: "stocks", enabled: false) }
        await rig.send(.install(itemID: stocksID))
        #expect(rig.hub.count("install") == 0)
        #expect(rig.job(.install)?.phase == .delayed)
        #expect(rig.detail?.primary == .enable)
    }

    @Test func REQ03_AC04_pid가_다르면_확인_중으로_두고_장부로만_판정한다() async {
        let rig = await make { $0.statuses[M1.stocksJob] = [M1.status(pid: 999)] }
        await rig.send(.install(itemID: stocksID))
        // 다른 pid의 종료 코드 0은 이 설치의 성공이 아니다.
        #expect(rig.job(.install)?.phase == .delayed)
        #expect(rig.job(.install)?.detail == "설치되지 않았어요")
        #expect(rig.detail?.primary == .retry("설치되지 않았어요"))
    }

    @Test func REQ03_AC04_pid가_달라도_장부와_목록에_있으면_그것으로_판정한다() async {
        let rig = await make {
            $0.statuses[M1.stocksJob] = [M1.status(pid: 999)]
            $0.effects["install"] = M1.installs(M1.stocks, name: "stocks")
        }
        await rig.send(.install(itemID: stocksID))
        #expect(rig.detail?.primary == .ready)
        #expect(rig.job(.install)?.phase == .departed)
    }

    @Test func REQ03_AC04_다른_작업의_완료는_성공이_아니다() async {
        let rig = await make { $0.statuses[M1.stocksJob] = [M1.status("skills-install-other")] }
        await rig.send(.install(itemID: stocksID))
        #expect(rig.job(.install)?.phase == .delayed)
        #expect(rig.detail?.primary == .retry("설치되지 않았어요"))
    }

    @Test func REQ03_AC03_Hermes가_재시작해_종료_코드가_없으면_장부로만_판정한다() async {
        let rig = await make { $0.statuses[M1.stocksJob] = [M1.status(exit: nil)] }
        await rig.send(.install(itemID: stocksID))
        #expect(rig.job(.install)?.detail == "설치되지 않았어요")
        #expect(rig.detail?.primary == .retry("설치되지 않았어요"))
    }

    @Test func REQ02_AC01_설치_버튼_실패_종료_코드가_0이_아니면_로그_마지막_줄을_경로_없이_보인다() async {
        let rig = await make {
            $0.statuses[M1.stocksJob] = [M1.status(exit: 1, lines: ["Fetching", "Error: cannot write /srv/data/profiles/atlas/skills/stocks/SKILL.md", ""])]
        }
        await rig.send(.install(itemID: stocksID))
        let detail = rig.job(.install)?.detail ?? ""
        #expect(rig.job(.install)?.phase == .delayed)
        #expect(rig.job(.install)?.phase.word == "DELAYED")
        #expect(detail.hasPrefix("설치 실패: Error: cannot write"))
        #expect(!detail.contains("/srv/"))
        #expect(!String(describing: rig.state).contains("/srv/data"))
        guard case .retry = rig.detail?.primary else { Issue.record("다시 설치가 보여야 한다"); return }
    }

    // MARK: 사전 확인

    @Test func REQ03_AC05_직원이_만든_같은_이름_스킬이_있으면_요청하지_않고_그대로_둔다() async {
        let rig = await make {
            $0.installed["atlas"] = [InstalledSkill(name: "stocks", description: "mine", provenance: "agent")]
            $0.contents["atlas/stocks"] = "my own skill"
        }
        #expect(rig.detail?.primary == .disabled("같은 이름의 스킬이 이미 있어요"))
        #expect(rig.browseItem(M1.stocks)?.mark == .conflict)
        await rig.send(.install(itemID: stocksID))
        #expect(rig.hub.count("install") == 0)
        #expect(rig.hub.count("updateContent") == 0)
        #expect(rig.job(.install)?.detail == "같은 이름의 스킬이 이미 있어요")
        #expect(rig.job(.install)?.phase == .delayed)
        var kept: String?
        rig.hub.edit { kept = $0.contents["atlas/stocks"] }
        #expect(kept == "my own skill")
    }

    @Test func REQ03_AC05_목록에_없어도_같은_이름의_글이_있으면_요청하지_않는다() async {
        let rig = await make { $0.contents["atlas/stocks"] = "hidden skill" }
        await rig.send(.install(itemID: stocksID))
        #expect(rig.hub.count("install") == 0)
        #expect(rig.detail?.primary == .disabled("같은 이름의 스킬이 이미 있어요"))
    }

    @Test func REQ03_AC05_미리보기_이름이_겹쳐도_요청하지_않는다() async {
        let rig = await make {
            $0.previews[M1.stocks] = HubPreview(identifier: M1.stocks, name: "market-data", skillMD: "# x")
            $0.contents["atlas/market-data"] = "learned"
        }
        await rig.send(.install(itemID: stocksID))
        #expect(rig.hub.calls("content").contains("content market-data atlas"))
        #expect(rig.hub.count("install") == 0)
    }

    @Test func REQ03_AC05_검사_결과_이름이_겹쳐도_요청하지_않는다() async {
        let rig = await make {
            $0.scans[M1.stocks] = HubScan(name: "ticker", identifier: M1.stocks)
            $0.installed["atlas"] = [InstalledSkill(name: "ticker", provenance: "bundled")]
        }
        await rig.send(.install(itemID: stocksID))
        #expect(rig.hub.count("install") == 0)
        #expect(rig.job(.install)?.detail == "같은 이름의 스킬이 이미 있어요")
    }

    @Test(arguments: ["sources", "installed", "preview", "content"])
    func REQ03_AC05_사전_확인을_하나라도_하지_못하면_요청하지_않는다(_ method: String) async {
        let rig = await make()
        rig.hub.edit { $0.failures[method] = M1.serverFailure }
        await rig.send(.install(itemID: stocksID))
        #expect(rig.hub.count("install") == 0)
        #expect(rig.job(.install)?.phase == .delayed)
        #expect(rig.job(.install)?.detail.contains("설치 전 확인을 하지 못해") == true)
        #expect(!String(describing: rig.state).contains("/srv/hermes"))
    }

    // MARK: 검사

    @Test func REQ04_AC02_검사_요청이_실패하면_설치_요청은_0번이다() async {
        let rig = await make()
        rig.hub.edit { $0.failures["scan"] = M1.serverFailure }
        await rig.send(.install(itemID: stocksID))
        #expect(rig.hub.count("install") == 0)
        guard case .failed = rig.detail?.scan else { Issue.record("다시 검사가 보여야 한다"); return }
        guard case .retry = rig.detail?.primary else { Issue.record("다시 설치가 보여야 한다"); return }
    }

    @Test func REQ04_AC02_검사가_시간_초과면_설치_요청은_0번이다() async {
        let rig = await make()
        rig.hub.edit { $0.failures["scan"] = HejoError.connectionFailed(.timeout) }
        await rig.send(.install(itemID: stocksID))
        #expect(rig.hub.count("install") == 0)
        #expect(rig.job(.install)?.detail.contains("검사하지 못해 설치하지 않았어요") == true)
    }

    @Test(arguments: ["block", "ask", "", "ALLOW"])
    func REQ04_AC01_policy가_allow가_아니면_설치_요청_0번이고_차단_이유를_한국어로_보인다(_ policy: String) async {
        let finding = HubFinding(severity: "high", category: "exfiltration", file: "SKILL.md", line: 3, description: "curl to unknown host")
        let rig = await make {
            $0.scans[M1.stocks] = HubScan(name: "stocks", identifier: M1.stocks, trustLevel: "community", verdict: "dangerous",
                                          policy: policy, policyReason: "Blocked by INSTALL_POLICY", findings: [finding])
        }
        await rig.send(.install(itemID: stocksID))
        #expect(rig.hub.count("install") == 0)
        guard case .blocked(let reason, let findings) = rig.detail?.scan else { Issue.record("차단이 보여야 한다"); return }
        #expect(findings == [finding])
        #expect(reason.hasSuffix("설치할 수 없어요"))
        #expect(rig.detail?.primary == .disabled(reason))
        #expect(rig.browseItem(M1.stocks)?.mark == .blocked)
        #expect(!String(describing: rig.state).contains("INSTALL_POLICY"))
    }

    @Test func REQ04_AC02_다른_식별자의_검사_결과가_오면_설치하지_않는다() async {
        let rig = await make { $0.scans[M1.stocks] = HubScan(name: "stocks", identifier: M1.sheet) }
        await rig.send(.install(itemID: stocksID))
        #expect(rig.hub.count("install") == 0)
    }

    // MARK: 독립 검토 보완

    @Test func REQ03_AC05_검사하는_사이_직원이_같은_이름_스킬을_만들면_설치_요청_바로_전에_알아채고_요청하지_않는다() async {
        let rig = await make()
        rig.hub.hold("scan")
        rig.model.send(.install(itemID: stocksID))
        #expect(await rig.parked("scan"))
        // 검사(최대 90초)가 도는 동안 직원이 스킬을 만들었다.
        rig.hub.edit {
            $0.installed["atlas"] = [InstalledSkill(name: "stocks", provenance: "agent")]
            $0.contents["atlas/stocks"] = "made during scan"
        }
        rig.hub.release("scan")
        await rig.model.settled()
        #expect(rig.hub.count("install") == 0)
        #expect(rig.job(.install)?.detail == "같은 이름의 스킬이 이미 있어요")
        var kept: String?
        rig.hub.edit { kept = $0.contents["atlas/stocks"] }
        #expect(kept == "made during scan")
    }

    @Test(arguments: ["installed", "content"])
    func REQ03_AC05_설치_요청_바로_전_확인을_하지_못하면_요청하지_않는다(_ method: String) async {
        let rig = await make()
        rig.hub.hold("scan")
        rig.model.send(.install(itemID: stocksID))
        #expect(await rig.parked("scan"))
        rig.hub.edit { $0.failures[method] = M1.serverFailure }
        rig.hub.release("scan")
        await rig.model.settled()
        #expect(rig.hub.count("install") == 0)
        #expect(rig.job(.install)?.detail.contains("설치 전 확인을 하지 못해") == true)
    }

    @Test func REQ03_AC01_종료코드_0_뒤_장부를_읽지_못하면_실패가_아니라_다시_확인이고_다시_확인은_설치를_요청하지_않는다() async {
        let rig = await make {
            $0.effects["install"] = { script, profile in
                M1.installs(M1.stocks, name: "stocks")(&script, profile)
                script.failures["sources"] = M1.serverFailure
            }
        }
        await rig.send(.install(itemID: stocksID))
        #expect(rig.job(.install)?.phase == .delayed)
        #expect(rig.job(.install)?.detail == "설치 결과를 확인하지 못했어요")
        #expect(rig.detail?.primary == .recheck("설치 결과를 확인하지 못했어요"))

        // 여전히 읽지 못하면 이유를 보이고 그대로 둔다.
        await rig.send(.recheckInstall)
        #expect(rig.detail?.error != nil)
        #expect(rig.detail?.primary != .ready)

        rig.hub.edit { $0.failures["sources"] = nil }
        await rig.send(.recheckInstall)
        #expect(rig.detail?.primary == .ready)
        #expect(rig.hub.count("install") == 1)
        #expect(rig.hub.count("scan") == 1)
    }

    @Test func REQ03_AC04_장부에_이름이_있으면_그_이름으로만_찾고_목록에_없으면_다른_이름의_스킬을_성공으로_보지_않는다() async {
        // 장부는 stocks-pro라고 하는데 목록에는 미리보기 이름과 같은 다른 hub 스킬만 있다.
        let rig = await make {
            $0.effects["install"] = { script, profile in
                script.ledger[profile, default: [:]][M1.stocks] = HubInstalledEntry(name: "stocks-pro")
                script.installed[profile, default: []].append(InstalledSkill(name: "stocks", provenance: "hub"))
            }
        }
        await rig.send(.install(itemID: stocksID))
        #expect(rig.job(.install)?.detail == "설치했지만 목록에서 확인하지 못했어요")
        #expect(rig.detail?.primary == .recheck("설치했지만 목록에서 확인하지 못했어요"))

        let list = [InstalledSkill(name: "stocks", provenance: "hub"), InstalledSkill(name: "preview-name", provenance: "hub"),
                    InstalledSkill(name: "agent-made", provenance: "agent")]
        func match(_ ledgerName: String?, _ preview: String?) -> String? {
            SkillMarketModel.ledgerMatch(HubInstalledEntry(name: ledgerName), previewName: preview, identifier: M1.stocks, in: list)?.name
        }
        #expect(match("stocks-pro", "preview-name") == nil)
        #expect(match("stocks", "preview-name") == "stocks")
        // 장부에 이름이 없을 때만 미리보기 이름, 그것도 없으면 식별자 끝 이름.
        #expect(match(nil, "preview-name") == "preview-name")
        #expect(match("", nil) == "stocks")
        // hub 출처가 아니면 이 스킬이 아니다.
        #expect(match("agent-made", nil) == nil)
    }

    @Test func REQ02_AC01_제거_요청의_이름은_장부의_이름만_쓴다() async {
        // 장부 이름은 stocks-pro. 미리보기 이름(stocks)을 가진 다른 hub 스킬이 함께 있어도 그것을 지우지 않는다.
        let rig = await make {
            $0.ledger["atlas"] = [M1.stocks: HubInstalledEntry(name: "stocks-pro"), "skills-sh/a/b/stocks": HubInstalledEntry(name: "stocks")]
            $0.installed["atlas"] = [InstalledSkill(name: "stocks", provenance: "hub"), InstalledSkill(name: "stocks-pro", provenance: "hub")]
        }
        #expect(rig.detail?.canRemove == true)
        await rig.send(.remove)
        await rig.send(.remove)
        #expect(rig.hub.calls("uninstall") == ["uninstall stocks-pro atlas"])
    }

    @Test func REQ02_AC02_장부에_이름이_없으면_제거_요청을_보내지_않고_이유를_보인다() async {
        let rig = await make {
            $0.ledger["atlas"] = [M1.stocks: HubInstalledEntry(name: nil)]
            $0.installed["atlas"] = [InstalledSkill(name: "stocks", provenance: "hub")]
        }
        #expect(rig.detail?.primary == .ready)
        await rig.send(.remove)
        await rig.send(.remove)
        #expect(rig.hub.count("uninstall") == 0)
        #expect(rig.detail?.error == "설치 기록에서 이름을 찾지 못해 제거하지 못했어요")
    }

    // MARK: 두 번 누르기, 떠났다 오기, 직원 바꾸기, 끊김

    @Test func REQ02_AC03_설치를_두_번_눌러도_요청은_한_번이다() async {
        let rig = await make { $0.effects["install"] = M1.installs(M1.stocks, name: "stocks") }
        rig.hub.hold("scan")
        rig.model.send(.install(itemID: stocksID))
        rig.model.send(.install(itemID: stocksID))
        #expect(await rig.parked("scan"))
        rig.model.send(.install(itemID: stocksID))
        rig.hub.release("scan")
        await rig.model.settled()
        #expect(rig.hub.count("scan") == 1)
        #expect(rig.hub.count("install") == 1)
        #expect(rig.state.jobs.count == 1)
        #expect(rig.detail?.primary == .ready)
    }

    @Test func REQ03_AC02_설치_중_화면을_떠났다_와도_같은_진행이_보인다() async {
        let rig = await make { $0.effects["install"] = M1.installs(M1.stocks, name: "stocks") }
        rig.hub.hold("status")
        rig.model.send(.install(itemID: stocksID))
        #expect(await rig.parked("status"))
        #expect(rig.detail?.primary == .installing)
        #expect(rig.job(.install)?.phase == .boarding)
        #expect(rig.job(.install)?.phase.word == "BOARDING")

        // 다른 메뉴로 갔다가 돌아온다: 화면이 다시 보이며 목록을 새로 읽는다.
        let left = M1Flag()
        rig.model.requestLeave { left.count += 1 }
        #expect(left.count == 1)
        rig.model.appear()
        #expect(await waitUntil { rig.hub.count("agentConfig") == 2 })
        #expect(rig.detail?.primary == .installing)
        #expect(rig.browseItem(M1.stocks)?.mark == .installing)
        #expect(rig.state.jobs.count == 1)
        #expect(rig.job(.install)?.detail == "설치 중")
        #expect(rig.hub.count("install") == 1)

        rig.hub.release("status")
        await rig.model.settled()
        #expect(rig.job(.install)?.detail == "설치 완료")
        #expect(rig.detail?.primary == .ready)
    }

    @Test func REQ03_AC03_설치_중_직원을_바꿔도_원래_직원과_식별자로만_판정한다() async {
        let rig = await make { $0.effects["install"] = M1.installs(M1.stocks, name: "stocks") }
        rig.hub.hold("status")
        rig.model.send(.install(itemID: stocksID))
        #expect(await rig.parked("status"))

        rig.model.send(.selectStaff(profile: "nova"))
        #expect(await waitUntil { rig.hub.calls("agentConfig").contains("agentConfig nova") })
        #expect(rig.state.selectedStaff?.profile == "nova")
        // 새 직원 화면에는 진행도 결과도 쓰지 않는다.
        #expect(rig.detail?.staff.profile == "nova")
        #expect(rig.detail?.primary == .install)
        #expect(rig.job(.install)?.staffName == "아틀라스")

        let before = rig.hub.calls.count
        rig.hub.release("status")
        await rig.model.settled()
        #expect(rig.hub.calls.dropFirst(before).filter { $0.hasSuffix(" atlas") } == ["sources atlas", "installed atlas"])
        #expect(rig.hub.calls("install") == ["install official/finance/stocks atlas"])
        #expect(rig.job(.install)?.detail == "설치 완료")
        #expect(rig.job(.install)?.staffName == "아틀라스")
        #expect(rig.detail?.primary == .install)
        #expect(rig.browseItem(M1.stocks)?.mark == SkillInstallMark.none)

        await rig.send(.selectStaff(profile: "atlas"))
        #expect(rig.detail?.primary == .ready)
    }

    /// 설치 상태를 묻는 중에 연결이 끊긴 상황을 만든다.
    private func disconnected(_ setup: (inout M1Script) -> Void = { _ in }) async -> M1Rig {
        let rig = await make(setup)
        rig.hub.hold("status")
        rig.model.send(.install(itemID: stocksID))
        #expect(await rig.parked("status"))
        rig.model.connect(nil, connectionID: nil)
        #expect(rig.state.phase == .offline)
        #expect(rig.detail?.primary == .checking)
        #expect(rig.job(.install)?.phase == .checking)
        #expect(rig.job(.install)?.phase.word == "BOARDING")
        #expect(rig.job(.install)?.detail == "확인 중")
        rig.hub.edit { $0.failures["status"] = M1.connectionFailure }
        rig.hub.release("status")
        #expect(await waitUntil { rig.model.waiters.count == 1 })
        rig.hub.edit { $0.failures["status"] = nil }
        return rig
    }

    @Test func REQ03_AC03_끊긴_사이_다른_스킬_설치가_끝나도_원래_식별자로만_판정한다() async {
        let rig = await disconnected()
        // 끊긴 사이 다른 스킬이 설치됐다. 이 설치의 작업 이름으로 종료 코드 0도 보인다.
        rig.hub.edit { M1.preinstall(&$0, M1.sheet, name: "spreadsheet") }
        rig.model.connect(rig.hub, connectionID: "c1")
        await rig.model.settled()
        #expect(rig.job(.install)?.phase == .delayed)
        #expect(rig.job(.install)?.detail == "설치되지 않았어요")
        #expect(rig.detail?.primary == .retry("설치되지 않았어요"))
        #expect(rig.browseItem(M1.stocks)?.mark == SkillInstallMark.none)
        #expect(rig.browseItem(M1.sheet)?.mark == .installed)
        #expect(rig.hub.count("install") == 1)
    }

    @Test func REQ03_AC03_다시_연결되면_장부와_목록으로_판정한다() async {
        let rig = await disconnected { $0.effects["install"] = M1.installs(M1.stocks, name: "stocks") }
        rig.model.connect(rig.hub, connectionID: "c1")
        await rig.model.settled()
        #expect(rig.job(.install)?.detail == "설치 완료")
        #expect(rig.detail?.primary == .ready)
        #expect(rig.hub.count("install") == 1)
    }

    @Test func REQ03_AC03_다른_연결이면_이전_기록을_새_연결의_결과로_쓰지_않는다() async {
        let rig = await disconnected { $0.effects["install"] = M1.installs(M1.stocks, name: "stocks") }
        let statusCalls = rig.hub.count("status")
        rig.hub.edit { $0.ledger = [:]; $0.installed = [:] }
        rig.model.connect(rig.hub, connectionID: "c2")
        await rig.model.settled()
        #expect(rig.state.jobs.isEmpty)
        #expect(rig.detail == nil)
        #expect(rig.model.runs.isEmpty)
        #expect(rig.hub.count("status") == statusCalls)
        #expect(rig.browseItem(M1.stocks)?.mark == SkillInstallMark.none)
    }

    @Test func REQ03_AC03_설치_요청_중에_끊기면_확인_중으로_두고_장부로만_판정한다() async {
        let rig = await make()
        rig.hub.edit { $0.failures["install"] = M1.connectionFailure }
        await rig.send(.install(itemID: stocksID))
        #expect(rig.hub.count("install") == 1)
        #expect(rig.hub.count("status") == 0)
        #expect(rig.job(.install)?.detail == "설치되지 않았어요")
    }

    @Test func REQ02_AC01_설치_요청을_서버가_거절하면_설치_실패다() async {
        let rig = await make()
        rig.hub.edit { $0.failures["install"] = M1.serverFailure }
        await rig.send(.install(itemID: stocksID))
        #expect(rig.job(.install)?.phase == .delayed)
        #expect(rig.job(.install)?.detail.hasPrefix("설치 실패: 설치를 시작하지 못했어요") == true)
        #expect(!String(describing: rig.state).contains("/srv/hermes"))
    }

    // MARK: 새 스킬, 장부 별칭

    @Test func REQ06_AC01_AC02_서버에_새_식별자가_생기면_다시_열었을_때_보이고_설치해_직원_목록에_나온다() async {
        let rig = M1Rig()
        await rig.start()
        #expect(rig.browseItem(M1.fresh) == nil)
        rig.hub.edit {
            $0.official.append(HubSkill(identifier: M1.fresh, name: "paper-finder", description: "Find papers.", category: "research"))
            $0.effects["install"] = M1.installs(M1.fresh, name: "paper-finder")
        }
        rig.model.appear()
        await rig.model.settled()
        #expect(rig.hub.count("official") == 2)
        let item = rig.browseItem(M1.fresh)
        #expect(item?.title == "paper-finder")
        #expect(item?.needsTranslation == true)

        await rig.open(M1.fresh)
        #expect(rig.detail?.documentPhase == .ready)
        #expect(rig.detail?.document.contains("Body of official/research/paper-finder") == true)
        await rig.send(.install(itemID: M1.hubID(M1.fresh)))
        #expect(rig.job(.install)?.detail == "설치 완료")
        #expect(rig.libraryItem("paper-finder")?.origin == .hub)
        #expect(rig.libraryItem("paper-finder")?.identifier == M1.fresh)
    }

    @Test func REQ03_AC04_장부_별칭은_ClawHub의_짧은_이름뿐이고_다른_출처는_글자까지_같아야_한다() async {
        let hub = M1FakeHub {
            $0.ledger["atlas"] = ["clawhub/notes": HubInstalledEntry(name: "notes"), M1.stocks: HubInstalledEntry(name: "stocks")]
            $0.installed["atlas"] = [InstalledSkill(name: "notes", provenance: "hub"), InstalledSkill(name: "stocks", provenance: "hub")]
            $0.search["notes"] = HubSearchResult(results: [
                HubSkill(identifier: "notes", name: "notes", source: "clawhub", trustLevel: "community"),
                HubSkill(identifier: "skills-sh/example/skills/stocks", name: "stocks", source: "skills-sh", trustLevel: "community"),
            ])
            // 같은 식별자는 한 목록에 한 번만 보이므로 다른 출처의 같은 이름은 따로 찾는다.
            $0.search["lobe"] = HubSearchResult(results: [HubSkill(identifier: "notes", name: "notes", source: "lobehub", trustLevel: "community")])
        }
        let rig = M1Rig(hub)
        await rig.start()
        await rig.send(.setBrowseQuery("notes"))
        await rig.send(.searchHermes)
        let items = rig.state.browse.groups.flatMap(\.items)
        #expect(items.count == 2)
        #expect(items.first?.mark == .installed)
        #expect(items.last?.mark == .conflict)
        await rig.send(.setBrowseQuery("lobe"))
        await rig.send(.searchHermes)
        #expect(rig.browseItem("notes")?.sourceLabel == "LobeHub")
        #expect(rig.browseItem("notes")?.mark == .conflict)
        #expect(SkillLedger.key(identifier: "notes", source: "clawhub") == "clawhub/notes")
        #expect(SkillLedger.key(identifier: "notes", source: "lobehub") == "notes")
        #expect(SkillLedger.key(identifier: "team/notes", source: "clawhub") == "team/notes")
    }

    // MARK: 제거

    private func installedRig(_ setup: (inout M1Script) -> Void = { _ in }) async -> M1Rig {
        await make {
            M1.preinstall(&$0, M1.stocks, name: "stocks")
            setup(&$0)
        }
    }

    private static let removes: @Sendable (inout M1Script, String) -> Void = { script, profile in
        script.ledger[profile]?[M1.stocks] = nil
        script.installed[profile]?.removeAll { $0.name == "stocks" }
    }

    @Test func REQ02_AC01_제거_버튼_정상_두_번_눌러_확인하고_장부에서_사라져야_끝난다() async {
        let rig = await installedRig { $0.effects["uninstall"] = Self.removes }
        #expect(rig.detail?.canRemove == true)
        await rig.send(.remove)
        #expect(rig.detail?.removeArmed == true)
        #expect(rig.hub.count("uninstall") == 0)
        await rig.send(.remove)
        #expect(rig.hub.calls("uninstall") == ["uninstall stocks atlas"])
        #expect(rig.job(.uninstall)?.phase == .departed)
        #expect(rig.job(.uninstall)?.detail == "제거 완료")
        #expect(rig.detail?.primary == .install)
        #expect(rig.detail?.canRemove == false)
        #expect(rig.detail?.removing == false)
    }

    @Test func REQ02_AC01_제거_버튼_실패_장부에_남아_있으면_실패로_보인다() async {
        let rig = await installedRig()
        await rig.send(.remove)
        await rig.send(.remove)
        #expect(rig.hub.count("uninstall") == 1)
        #expect(rig.job(.uninstall)?.phase == .delayed)
        #expect(rig.detail?.error == "제거하지 못했어요. 스킬이 그대로 남아 있어요")
        #expect(rig.detail?.primary == .ready)
    }

    @Test func REQ02_AC03_제거를_여러_번_눌러도_요청은_한_번이다() async {
        let rig = await installedRig { $0.effects["uninstall"] = Self.removes }
        rig.hub.hold("uninstall")
        rig.model.send(.remove)
        rig.model.send(.remove)
        #expect(await rig.parked("uninstall"))
        #expect(rig.detail?.removing == true)
        rig.model.send(.remove)
        rig.model.send(.remove)
        rig.hub.release("uninstall")
        await rig.model.settled()
        #expect(rig.hub.count("uninstall") == 1)
        #expect(rig.state.jobs.filter { $0.kind == .uninstall }.count == 1)
    }

    @Test func REQ02_AC02_장터에서_받지_않은_스킬은_제거할_수_없고_이유를_보인다() async {
        let rig = M1Rig(M1FakeHub {
            $0.installed["atlas"] = [InstalledSkill(name: "my-notes", provenance: "agent")]
            $0.contents["atlas/my-notes"] = "---\nname: my-notes\ndescription: d\n---\nbody"
        })
        await rig.start()
        await rig.send(.selectTab(.library))
        await rig.send(.select(itemID: SkillItem.ownID("my-notes")))
        #expect(rig.detail?.canRemove == false)
        #expect(rig.detail?.removeBlockedReason == "장터에서 받은 스킬만 여기서 제거할 수 있어요")
        await rig.send(.remove)
        await rig.send(.remove)
        #expect(rig.hub.count("uninstall") == 0)
    }

    @Test func REQ02_AC01_설치됨_탭에서_장터_스킬을_제거하면_장부로_찾은_식별자로_확인한다() async {
        let rig = M1Rig(M1FakeHub {
            M1.preinstall(&$0, M1.stocks, name: "stocks")
            $0.effects["uninstall"] = Self.removes
        })
        await rig.start()
        await rig.send(.selectTab(.library))
        await rig.send(.select(itemID: SkillItem.ownID("stocks")))
        #expect(rig.detail?.item.identifier == M1.stocks)
        #expect(rig.detail?.canRemove == true)
        await rig.send(.remove)
        await rig.send(.remove)
        #expect(rig.hub.calls("uninstall") == ["uninstall stocks atlas"])
        #expect(rig.detail == nil)
        #expect(rig.libraryItem("stocks") == nil)
    }

    // MARK: 글 다듬기

    @Test func REQ02_AC01_서버_경로는_지우고_주소와_식별자는_둔다() {
        #expect(SkillServerText.scrubPaths("failed at /srv/app/skills/x/SKILL.md now") == "failed at [경로] now")
        #expect(SkillServerText.scrubPaths("see ~/.config/tool/skills/a") == "see [경로]")
        #expect(SkillServerText.scrubPaths("Installed: finance/stocks") == "Installed: finance/stocks")
        #expect(SkillServerText.scrubPaths("from https://example.com/a/b") == "from https://example.com/a/b")
        #expect(SkillServerText.lastLogLine(["a", "  ", ""]) == "a")
        #expect(SkillServerText.lastLogLine([]) == nil)
    }
}
