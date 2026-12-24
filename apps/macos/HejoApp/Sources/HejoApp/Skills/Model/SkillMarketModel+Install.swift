// 설치·제거·업데이트와 그 판정(핸드오프 4.1절). 설치 완료를 말하는 곳은 이 파일뿐이다.
import Foundation
import HejoCore

/// 설치 한 건을 가리키는 값. 시작할 때 고정하고 화면에서 직원을 바꿔도 바뀌지 않는다.
struct InstallKey: Hashable {
    let connectionID: String
    let profile: String
    let identifier: String
}

struct InstallRun {
    enum Outcome: Equatable {
        /// 4.1절 판정 셋을 모두 만족.
        case installed
        /// 요청하기 전에 이미 장부에 있었고 켜져 있다.
        case already
        /// 장부에 있지만 꺼져 있다.
        case disabled
        /// 장부에 있지만 직원 목록에서 확인하지 못했다.
        case unlisted
        /// 설치 뒤 이름은 있는데 이 식별자의 것이 아니다.
        case otherSource
        /// 같은 이름의 스킬이 이미 있어 요청하지 않았다.
        case conflict
        /// 검사에서 막혀 요청하지 않았다.
        case blocked(String)
        case failed(String)
        /// 결과를 모르는 채로 다시 확인했더니 장부에 없다.
        case notInstalled
        /// 설치 요청 뒤 장부와 목록을 읽지 못했다. 성공도 실패도 아니다.
        case unverified
    }

    enum Stage: Equatable {
        case running, checking
        case done(Outcome)
    }

    let jobID: UUID
    /// 식별자와 출처.
    let skill: HubSkill
    let staffName: String
    /// 작업 이름과 pid. 설치 요청의 응답으로 고정한다.
    var action: HubAction?
    var previewName: String?
    var stage: Stage = .running

    var active: Bool { stage == .running || stage == .checking }
}

/// 뒤에서 도는 작업이 어떻게 끝났는가.
enum SkillActionEnd {
    /// 같은 이름·pid의 작업이 끊김 없이 끝났다.
    case exited(code: Int, lines: [String])
    /// 끊김, Hermes 재시작(종료 코드 없음), pid나 이름이 다름. 종료 코드를 믿지 않는다.
    case uncertain
    /// 연결이 바뀌었거나 기록이 지워졌다.
    case abandoned
}

extension SkillMarketModel {
    // MARK: 공통

    func hubSkill(itemID: String) -> HubSkill? {
        if let hub = detailContext?.hub, detailContext?.itemID == itemID { return hub }
        guard itemID.hasPrefix("hub:") else { return nil }
        let identifier = String(itemID.dropFirst(4))
        return raw.official.skill(identifier) ?? raw.catalog.lines.skill(identifier) ?? raw.hermes.skill(identifier)
            ?? [detailContext?.hub, selectedSkill].compactMap(\.self).first { $0.identifier == identifier }
    }

    func isCurrent(_ key: InstallKey) -> Bool {
        key.connectionID == connectionID && key.profile == state.selectedStaff?.profile
    }

    func addJob(_ kind: SkillJob.Kind, title: String, staffName: String, detail: String) -> UUID {
        let job = SkillJob(id: UUID(), kind: kind, title: title, staffName: staffName, phase: .boarding, detail: detail)
        state.jobs.insert(job, at: 0)
        return job.id
    }

    func updateJob(_ id: UUID, _ phase: SkillJob.Phase, _ detail: String) {
        guard let index = state.jobs.firstIndex(where: { $0.id == id }) else { return }
        state.jobs[index].phase = phase
        state.jobs[index].detail = detail
    }

    func setStage(_ key: InstallKey, _ stage: InstallRun.Stage) {
        guard var run = runs[key], run.stage != stage else { return }
        run.stage = stage
        runs[key] = run
        if stage == .checking { updateJob(run.jobID, .checking, "확인 중") }
        render()
    }

    /// 제거의 열쇠. ClawHub 스킬은 둘러보기에서 `voice-notes`, 설치됨에서 `clawhub/voice-notes`라 장부의 이름으로 맞춘다.
    func removeKey(_ hub: HubSkill) -> InstallKey? {
        guard let connectionID, let profile = state.selectedStaff?.profile else { return nil }
        return InstallKey(connectionID: connectionID, profile: profile, identifier: SkillLedger.key(identifier: hub.identifier, source: hub.source))
    }

    /// 제거의 열쇠와 같은 스킬을 가리키는 설치 기록들.
    private func runKeys(removing key: InstallKey) -> [InstallKey] {
        runs.filter { other, run in
            other.connectionID == key.connectionID && other.profile == key.profile
                && SkillLedger.key(identifier: run.skill.identifier, source: run.skill.source) == key.identifier
        }.map(\.key)
    }

    func clearFinishedRuns() {
        for (key, run) in runs where isCurrent(key) && !run.active { runs[key] = nil }
    }

    /// 작업 상태를 1초마다 묻는다. 이름과 pid가 시작 때와 같고 끊김이 없었을 때만 종료 코드를 돌려준다.
    func follow(_ action: HubAction, connectionID: String, alive: @MainActor () -> Bool,
                onChecking: @MainActor () -> Void) async -> SkillActionEnd {
        var interrupted = false
        while true {
            do { try await sleep(.seconds(1)) } catch { return .abandoned }
            guard alive() else { return .abandoned }
            if service == nil || self.connectionID != connectionID {
                interrupted = true
                if self.connectionID == connectionID { onChecking() }
            }
            guard let service = await liveService(for: connectionID) else { return .abandoned }
            guard alive() else { return .abandoned }
            do {
                let status = try await service.actionStatus(name: action.name)
                guard status.name == action.name, status.pid == action.pid else { return .uncertain }
                if status.running { continue }
                guard let code = status.exitCode else { return .uncertain }
                return interrupted ? .uncertain : .exited(code: code, lines: status.lines)
            } catch {
                guard SkillServerText.isConnectionProblem(error) else { return .uncertain }
                interrupted = true
                onChecking()
            }
        }
    }

    /// 장부의 이름을 가진 `hub` 출처 줄. 장부에 이름이 없을 때만 미리보기 이름, 그것도 없으면 식별자 끝 이름으로 찾는다.
    /// 장부에 이름이 있는데 목록에 없으면 다른 이름으로 찾지 않는다(다른 스킬을 이 스킬로 잘못 보지 않게).
    static func ledgerMatch(_ entry: HubInstalledEntry, previewName: String?, identifier: String, in list: [InstalledSkill]) -> InstalledSkill? {
        let name: String
        if let ledgerName = entry.name, !ledgerName.isEmpty {
            name = ledgerName
        } else if let previewName, !previewName.isEmpty {
            name = previewName
        } else {
            name = SkillLedger.tail(identifier)
        }
        return list.first { $0.provenance == "hub" && $0.name == name }
    }

    // MARK: 설치

    func startInstall(itemID: String) {
        guard let service, let connectionID, let staff = state.selectedStaff, let skill = hubSkill(itemID: itemID) else { return }
        let key = InstallKey(connectionID: connectionID, profile: staff.profile, identifier: skill.identifier)
        // 두 번 눌러도 한 번만.
        if let run = runs[key] {
            if run.active { return }
            state.jobs.removeAll { $0.id == run.jobID }
        }
        let jobID = addJob(.install, title: hubItem(skill).title, staffName: staff.name, detail: "설치 중")
        runs[key] = InstallRun(jobID: jobID, skill: skill, staffName: staff.name)
        state.detail?.error = nil
        render()
        spawn {
            let outcome = await self.runInstall(key, jobID: jobID, service)
            self.finishInstall(key, jobID: jobID, outcome)
        }
    }

    private func alive(_ key: InstallKey, _ jobID: UUID) -> Bool { runs[key]?.jobID == jobID }

    private func applyIfCurrent(_ key: InstallKey, _ sources: HubSourcesState, _ list: [InstalledSkill]) {
        if isCurrent(key) { applyLists(sources: sources, installed: list) }
    }

    /// 목록에 있거나 그 이름의 글이 있으면 참. 확인하지 못하면 던진다.
    private func taken(_ names: [String], in list: [InstalledSkill], _ service: any SkillHubService, profile: String) async throws -> Bool {
        for name in names {
            if list.contains(where: { SkillLedger.sameName($0.name, name) }) { return true }
            if try await service.content(name: name, profile: profile) != nil { return true }
        }
        return false
    }

    private func showScan(_ key: InstallKey, _ scan: SkillScanState) {
        guard showsDetail(key), detailContext?.sameAsOfficial == false else { return }
        state.detail?.scan = scan
    }

    /// 이 설치의 스킬이 지금 직원의 장터 상세로 열려 있는가.
    private func showsDetail(_ key: InstallKey) -> Bool {
        guard isCurrent(key), let ctx = detailContext else { return false }
        return ctx.ownName == nil && ctx.hub?.identifier == key.identifier
    }

    private func runInstall(_ key: InstallKey, jobID: UUID, _ service: any SkillHubService) async -> InstallRun.Outcome? {
        guard let run = runs[key] else { return nil }
        let identifier = key.identifier
        let profile = key.profile
        let ledgerKey = SkillLedger.key(identifier: identifier, source: run.skill.source)
        // 요청에는 줄의 식별자가 아니라 이 값을 보낸다(ClawHub의 짧은 이름, 6.3절).
        let target = SkillInstallTarget.identifier(run.skill)
        let unverified = "설치 전 확인을 하지 못해 설치하지 않았어요. "

        // 사전 확인 1: 장부에 이미 있으면 요청하지 않는다.
        let list: [InstalledSkill]
        let preview: HubPreview
        do {
            let sources = try await service.sources(profile: profile)
            list = try await service.installedSkills(profile: profile)
            guard alive(key, jobID) else { return nil }
            if let entry = sources.installed[ledgerKey] {
                applyIfCurrent(key, sources, list)
                guard let own = Self.ledgerMatch(entry, previewName: nil, identifier: identifier, in: list) else { return .unlisted }
                return own.enabled ? .already : .disabled
            }
            preview = try await service.preview(identifier: target, profile: profile)
        } catch {
            return .failed(unverified + SkillServerText.korean(error))
        }
        guard alive(key, jobID) else { return nil }
        if SkillInstallTarget.replacedByOfficial(run.skill, preview) {
            // 이대로 요청하면 고른 스킬이 아니라 공식 스킬이 설치된다. 검사도 설치도 요청하지 않는다.
            if showsDetail(key) { showSameAsOfficial() }
            let mine = [SkillLedger.tail(identifier), preview.name]
            return list.contains { own in mine.contains { SkillLedger.sameName($0, own.name) } } ? .conflict : .blocked(SkillInstallTarget.sameNameReason)
        }
        runs[key]?.previewName = preview.name

        // 사전 확인 2: 같은 이름의 스킬이 있으면 Hermes가 덮어쓰므로 요청하지 않는다.
        var names: [String] = []
        for name in [SkillLedger.tail(identifier), preview.name] where !name.isEmpty && !names.contains(name) { names.append(name) }
        do {
            if try await taken(names, in: list, service, profile: profile) { return .conflict }
        } catch {
            return .failed(unverified + SkillServerText.korean(error))
        }
        guard alive(key, jobID) else { return nil }

        // 검사: 실패하거나 allow가 아니면 요청하지 않는다.
        showScan(key, .scanning)
        let scan: HubScan
        do {
            scan = try await service.scan(identifier: target, profile: profile)
        } catch {
            let reason = "검사하지 못해 설치하지 않았어요. " + SkillServerText.korean(error)
            showScan(key, .failed(reason))
            return .failed(reason)
        }
        guard alive(key, jobID) else { return nil }
        guard scan.identifier == identifier || scan.identifier == ledgerKey else {
            let reason = "다른 스킬의 검사 결과가 와서 설치하지 않았어요. 다시 검사해 주세요"
            showScan(key, .failed(reason))
            return .failed(reason)
        }
        showScan(key, Self.scanState(scan))
        guard scan.isAllowed else { return .blocked(Self.blockReason(scan)) }
        if !scan.name.isEmpty, !names.contains(scan.name) {
            do {
                if try await taken([scan.name], in: list, service, profile: profile) { return .conflict }
            } catch {
                return .failed(unverified + SkillServerText.korean(error))
            }
            names.append(scan.name)
        }
        // 검사는 오래 걸릴 수 있다(최대 90초). 그 사이 직원이 같은 이름의 스킬을 만들었는지 요청 바로 전에 다시 본다.
        do {
            let fresh = try await service.installedSkills(profile: profile)
            if try await taken(names, in: fresh, service, profile: profile) { return .conflict }
        } catch {
            return .failed(unverified + SkillServerText.korean(error))
        }
        guard alive(key, jobID) else { return nil }

        // 설치 요청. 응답의 작업 이름과 pid를 고정한다.
        let action: HubAction
        do {
            action = try await service.install(identifier: target, profile: profile)
        } catch {
            // 요청이 갔는지 모른다. 장부와 목록으로만 판정한다.
            guard SkillServerText.isConnectionProblem(error) else { return .failed("설치를 시작하지 못했어요. " + SkillServerText.korean(error)) }
            setStage(key, .checking)
            return await judge(key, jobID: jobID, names: names, certain: false)
        }
        runs[key]?.action = action
        let end = await follow(action, connectionID: key.connectionID, alive: { self.alive(key, jobID) }, onChecking: { self.setStage(key, .checking) })
        switch end {
        case .abandoned:
            return nil
        case .exited(let code, let lines) where code != 0:
            return .failed(SkillServerText.lastLogLine(lines) ?? "설치 작업이 실패했어요(종료 코드 \(code))")
        case .exited:
            return await judge(key, jobID: jobID, names: names, certain: true)
        case .uncertain:
            setStage(key, .checking)
            return await judge(key, jobID: jobID, names: names, certain: false)
        }
    }

    /// 완료 판정 2·3: 장부에 이 식별자가 있고, 그 이름이 같은 직원의 목록에 `hub` 출처로 켜져 있다.
    /// `certain`은 같은 이름·pid의 작업이 종료 코드 0으로 끝난 것을 본 경우다.
    private func judge(_ key: InstallKey, jobID: UUID, names: [String], certain: Bool) async -> InstallRun.Outcome? {
        guard let skill = runs[key]?.skill else { return nil }
        let ledgerKey = SkillLedger.key(identifier: key.identifier, source: skill.source)
        while true {
            guard alive(key, jobID), let service = await liveService(for: key.connectionID), alive(key, jobID) else { return nil }
            do {
                let sources = try await service.sources(profile: key.profile)
                let list = try await service.installedSkills(profile: key.profile)
                guard alive(key, jobID) else { return nil }
                applyIfCurrent(key, sources, list)
                if let entry = sources.installed[ledgerKey] {
                    guard let own = Self.ledgerMatch(entry, previewName: runs[key]?.previewName, identifier: key.identifier, in: list) else { return .unlisted }
                    return own.enabled ? .installed : .disabled
                }
                guard certain else { return .notInstalled }
                if list.contains(where: { own in names.contains { SkillLedger.sameName($0, own.name) } }) { return .otherSource }
                return .failed("설치가 끝났다고 했지만 설치 기록에 없어요")
            } catch {
                // 결과를 모른다. 실패라고 하지 않고 다시 확인하게 한다(다시 확인은 장부와 목록만 읽는다).
                guard SkillServerText.isConnectionProblem(error) else { return .unverified }
                setStage(key, .checking)
                do { try await sleep(.seconds(1)) } catch { return nil }
            }
        }
    }

    private func finishInstall(_ key: InstallKey, jobID: UUID, _ outcome: InstallRun.Outcome?) {
        guard let outcome, alive(key, jobID) else { return }
        runs[key]?.stage = .done(outcome)
        switch outcome {
        case .installed: updateJob(jobID, .departed, "설치 완료")
        case .already: updateJob(jobID, .departed, "이미 설치돼 있어요")
        case .disabled: updateJob(jobID, .delayed, "설치했지만 꺼져 있어요")
        case .unlisted: updateJob(jobID, .delayed, "설치했지만 목록에서 확인하지 못했어요")
        case .otherSource: updateJob(jobID, .delayed, "다른 출처의 같은 이름 스킬이에요")
        case .conflict: updateJob(jobID, .delayed, "같은 이름의 스킬이 이미 있어요")
        case .blocked(let reason): updateJob(jobID, .delayed, "설치할 수 없어요: " + reason)
        case .failed(let reason): updateJob(jobID, .delayed, "설치 실패: " + reason)
        case .notInstalled: updateJob(jobID, .delayed, "설치되지 않았어요")
        case .unverified: updateJob(jobID, .delayed, "설치 결과를 확인하지 못했어요")
        }
        render()
        if isCurrent(key) { refreshKeys() }
    }

    /// `다시 확인`: 끝난 기록의 안내를 지우고 장부와 목록을 다시 읽어 판정한다.
    func recheckInstall() {
        let key = detailContext?.hub.flatMap(removeKey)
        state.detail?.error = nil
        let epoch = detailEpoch
        spawn {
            let failure = await self.reloadStaffLists()
            // 읽지 못했으면 앞의 안내를 그대로 둔다. 읽었으면 끝난 기록을 지우고 장부와 목록으로만 보인다.
            if failure == nil, let key {
                for old in self.runKeys(removing: key) where self.runs[old]?.active == false { self.runs[old] = nil }
            }
            guard epoch == self.detailEpoch else { return }
            if let failure { self.state.detail?.error = failure }
            self.render()
        }
    }

    static func scanState(_ scan: HubScan) -> SkillScanState {
        guard scan.isAllowed else { return .blocked(blockReason(scan), scan.findings) }
        return scan.findings.isEmpty && scan.verdict == "safe" ? .safe : .caution(scan.findings)
    }

    /// 차단 이유. Hermes의 영어 이유는 옮기지 않는다.
    static func blockReason(_ scan: HubScan) -> String {
        switch scan.policy {
        case "block": "검사에서 위험한 내용이 나와 설치할 수 없어요"
        case "ask": "검사에서 확인이 필요한 내용이 나와 여기서는 설치할 수 없어요"
        default: "검사 결과를 알 수 없어 설치할 수 없어요"
        }
    }

    // MARK: 제거

    /// 첫 번째는 확인 준비, 두 번째에 제거한다. 장터에서 받은 스킬만.
    func remove() {
        guard let detail = state.detail, detail.canRemove, !detail.removing,
              let hub = detailContext?.hub, let key = removeKey(hub), let service, let staff = state.selectedStaff else { return }
        guard detail.removeArmed else {
            state.detail?.removeArmed = true
            return
        }
        state.detail?.removeArmed = false
        // 제거할 이름은 장부의 이름만 쓴다. 다른 이름으로 짐작하면 엉뚱한 스킬을 지울 수 있다.
        guard let name = raw.ledger[key.identifier]?.name, !name.isEmpty else {
            state.detail?.error = "설치 기록에서 이름을 찾지 못해 제거하지 못했어요"
            return
        }
        guard !removing.contains(key), !runKeys(removing: key).contains(where: { runs[$0]?.active == true }) else { return }
        removing.insert(key)
        state.detail?.error = nil
        let jobID = addJob(.uninstall, title: detail.item.title, staffName: staff.name, detail: "제거 중")
        let epoch = detailEpoch
        render()
        spawn {
            let failure = await self.runRemove(key, name: name, jobID: jobID, service)
            self.removing.remove(key)
            guard self.connectionID == key.connectionID else { return }
            if let failure {
                self.updateJob(jobID, .delayed, failure)
            } else {
                self.updateJob(jobID, .departed, "제거 완료")
                for old in self.runKeys(removing: key) { self.runs[old] = nil }
            }
            if epoch == self.detailEpoch {
                if let failure {
                    self.state.detail?.error = failure
                } else if self.detailContext?.ownName != nil {
                    self.state.library.selectedID = nil
                    self.closeDetail()
                }
            }
            self.render()
            if self.isCurrent(key) { self.refreshKeys() }
        }
    }

    /// 실패 이유를 돌려준다. 장부에서 식별자가 사라져야 성공(`nil`)이다.
    private func runRemove(_ key: InstallKey, name: String, jobID: UUID, _ service: any SkillHubService) async -> String? {
        let action: HubAction
        do {
            action = try await service.uninstall(name: name, profile: key.profile)
        } catch {
            guard SkillServerText.isConnectionProblem(error) else { return "제거를 시작하지 못했어요. " + SkillServerText.korean(error) }
            updateJob(jobID, .checking, "확인 중")
            return await confirmRemoved(key, jobID: jobID)
        }
        let end = await follow(action, connectionID: key.connectionID, alive: { true }, onChecking: { self.updateJob(jobID, .checking, "확인 중") })
        switch end {
        case .abandoned: return "연결이 바뀌어 제거 결과를 확인하지 못했어요"
        case .exited(let code, let lines) where code != 0:
            return "제거 실패: " + (SkillServerText.lastLogLine(lines) ?? "종료 코드 \(code)")
        case .exited, .uncertain:
            return await confirmRemoved(key, jobID: jobID)
        }
    }

    private func confirmRemoved(_ key: InstallKey, jobID: UUID) async -> String? {
        while true {
            guard let service = await liveService(for: key.connectionID) else { return "연결이 바뀌어 제거 결과를 확인하지 못했어요" }
            do {
                let sources = try await service.sources(profile: key.profile)
                let list = try await service.installedSkills(profile: key.profile)
                applyIfCurrent(key, sources, list)
                return sources.installed[key.identifier] == nil ? nil : "제거하지 못했어요. 스킬이 그대로 남아 있어요"
            } catch {
                guard SkillServerText.isConnectionProblem(error) else { return "제거 결과를 확인하지 못했어요. 다시 확인해 주세요" }
                updateJob(jobID, .checking, "확인 중")
                do { try await sleep(.seconds(1)) } catch { return "제거 결과를 확인하지 못했어요" }
            }
        }
    }

    // MARK: 업데이트

    func updateKey(_ connectionID: String, _ profile: String) -> String { connectionID + "\n" + profile }

    func checkUpdates() {
        guard let service, let profile = state.selectedStaff?.profile else { return }
        guard state.library.updates != .checking, state.library.updates != .updating else { return }
        state.library.updates = .checking
        let scope = self.scope
        spawn {
            do {
                let list = try await service.updates(profile: profile)
                guard scope == self.scope else { return }
                self.raw.updates = list
                self.state.library.updates = .checked(list.count)
            } catch {
                guard scope == self.scope else { return }
                self.state.library.updates = .failed("새 판을 확인하지 못했어요. " + SkillServerText.korean(error))
            }
            self.render()
        }
    }

    /// Hermes에는 하나씩 업데이트하는 기능이 없다. 끝나면 새 판 목록을 다시 읽어 남은 수를 보인다.
    func updateAll() {
        guard let service, let connectionID, let staff = state.selectedStaff else { return }
        let key = updateKey(connectionID, staff.profile)
        guard !updating.contains(key) else { return }
        updating.insert(key)
        state.library.updates = .updating
        let jobID = addJob(.update, title: "모두 업데이트", staffName: staff.name, detail: "업데이트 중")
        let profile = staff.profile
        spawn {
            let result = await self.runUpdate(connectionID: connectionID, profile: profile, jobID: jobID, service)
            self.updating.remove(key)
            guard self.connectionID == connectionID else { return }
            let current = profile == self.state.selectedStaff?.profile
            switch result {
            case .success(let left):
                let tail = left.isEmpty ? "" : " · 새 판 \(left.count)개가 남았어요(직접 고친 스킬은 건너뛰어요)"
                self.updateJob(jobID, .departed, "업데이트 완료" + tail)
                if current {
                    self.raw.updates = left
                    self.state.library.updates = .checked(left.count)
                }
            case .failure(let reason):
                self.updateJob(jobID, .delayed, reason.text)
                if current { self.state.library.updates = .failed(reason.text) }
            }
            self.render()
            if current { await self.reloadStaffLists() }
        }
    }

    struct UpdateFailure: Error { let text: String }

    private func runUpdate(connectionID: String, profile: String, jobID: UUID, _ service: any SkillHubService) async -> Result<[HubUpdate], UpdateFailure> {
        // 업데이트 작업은 이름(`skills-update`)을 함께 쓴다. 다른 업데이트가 돌고 있으면 끝날 때까지 기다린다.
        while let status = try? await service.actionStatus(name: "skills-update"), status.running {
            updateJob(jobID, .boarding, "다른 업데이트가 끝나기를 기다리는 중")
            do { try await sleep(.seconds(1)) } catch { return .failure(UpdateFailure(text: "업데이트를 시작하지 못했어요")) }
            guard self.connectionID == connectionID else { return .failure(UpdateFailure(text: "연결이 바뀌었어요")) }
        }
        updateJob(jobID, .boarding, "업데이트 중")
        let action: HubAction
        do {
            action = try await service.updateAll(profile: profile)
        } catch {
            return .failure(UpdateFailure(text: "업데이트를 시작하지 못했어요. " + SkillServerText.korean(error)))
        }
        let end = await follow(action, connectionID: connectionID, alive: { true }, onChecking: { self.updateJob(jobID, .checking, "확인 중") })
        switch end {
        case .abandoned:
            return .failure(UpdateFailure(text: "연결이 바뀌어 업데이트 결과를 확인하지 못했어요"))
        case .uncertain:
            return .failure(UpdateFailure(text: "업데이트 결과를 확인하지 못했어요. 업데이트 확인을 다시 눌러 주세요"))
        case .exited(let code, let lines) where code != 0:
            return .failure(UpdateFailure(text: "업데이트 실패: " + (SkillServerText.lastLogLine(lines) ?? "종료 코드 \(code)")))
        case .exited:
            do {
                return .success(try await service.updates(profile: profile))
            } catch {
                return .failure(UpdateFailure(text: "업데이트는 끝났지만 남은 새 판을 확인하지 못했어요. " + SkillServerText.korean(error)))
            }
        }
    }
}
