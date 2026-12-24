// 상세: 원문, 쉬운 설명(4.3절), 검사, 준비물과 키 규칙(4.2절), 스킬 도구.
import Foundation
import HejoCore

/// 열려 있는 상세의 화면 밖 자료.
struct DetailContext {
    let itemID: String
    /// 장터 식별자가 있는 스킬. 직원이 익혔거나 다른 폴더의 스킬이면 `nil`이고, 그때는 `explain`을 부르지 않는다.
    var hub: HubSkill?
    /// 직원의 목록에서 연 스킬의 이름.
    var ownName: String?
    /// 머리말을 포함한 원문. 준비물 해석에만 보낸다.
    var skillMD: String?
    var previewName: String?
    var requirements: SkillRequirements?
    /// 서버가 이 스킬 대신 이름이 같은 공식 스킬을 줬다(6.3절). 원문·검사를 보이지 않고 설치도 열지 않는다.
    var sameAsOfficial = false
    /// 한국어로 볼 때의 설명 상태.
    var note: SkillExplanationState = .none
}

extension SkillMarketModel {
    // MARK: 열기와 닫기

    func openDetail(itemID: String) {
        guard let staff = state.selectedStaff else { return }
        var ctx = DetailContext(itemID: itemID)
        let item: SkillItem
        if itemID.hasPrefix("own:") {
            let name = String(itemID.dropFirst(4))
            guard let own = raw.installed.first(where: { $0.name == name }) else { return }
            ctx.ownName = name
            item = ownItem(own)
            if item.origin == .hub, let identifier = item.identifier {
                // 직원이 가진 장터 스킬은 장부로 이름 → 식별자를 찾는다.
                // 목록에서 찾은 것은 장부의 열쇠까지 같을 때만 쓴다(출처가 다른 짧은 이름과 섞이지 않게).
                let known = [raw.official.skill(identifier), raw.catalog.lines.skill(identifier), raw.hermes.skill(identifier)]
                ctx.hub = known.compactMap(\.self).first { SkillInstallTarget.identifier($0) == identifier }
                    ?? HubSkill(identifier: identifier, name: name, description: own.description,
                                source: identifier.hasPrefix("official/") ? "official" : "", trustLevel: "community")
            } else if item.origin == .bundled, let text = texts.bundledSkill(name) {
                ctx.note = .ready(text, byAI: false)
            }
        } else {
            guard let skill = hubSkill(itemID: itemID) else { return }
            ctx.hub = skill
            item = hubItem(skill)
        }
        if let hub = ctx.hub {
            if let text = officialText(hub.identifier) {
                ctx.note = .ready(text, byAI: false)
            } else if let note = raw.notes[hub.identifier] {
                ctx.note = .ready(note, byAI: true)
            }
        }
        detailEpoch += 1
        documentEpoch += 1
        keysEpoch += 1
        detailContext = ctx
        dirty = dirty.filter { !$0.hasPrefix("key:") }
        var detail = SkillDetailState(item: item, staff: staff, language: state.language)
        detail.scan = ctx.ownName == nil ? .notScanned : nil
        detail.draftEpoch = draftCounter
        state.detail = detail
        if ctx.ownName == nil {
            state.browse.selectedID = itemID
            selectedSkill = ctx.hub
        } else {
            state.library.selectedID = itemID
        }
        renderDetail()
        loadDocument()
        loadExplanation(force: false)
    }

    func closeDetail() {
        detailEpoch += 1
        documentEpoch += 1
        keysEpoch += 1
        detailContext = nil
        state.detail = nil
        dirty = dirty.filter { !$0.hasPrefix("key:") }
    }

    /// 이 직원에게 설치가 끝났는가. 키 칸은 그때만 연다.
    private func detailInstalled() -> Bool {
        guard raw.listsLoaded, let ctx = detailContext else { return false }
        if let name = ctx.ownName { return raw.installed.contains { $0.name == name } }
        return ctx.hub.flatMap(installedEntry(for:)) != nil
    }

    func renderDetail() {
        guard let ctx = detailContext, var detail = state.detail, let staff = state.selectedStaff else { return }
        if let name = ctx.ownName {
            if let own = raw.installed.first(where: { $0.name == name }) { detail.item = ownItem(own) }
        } else if let hub = ctx.hub {
            detail.item = hubItem(hub)
        }
        detail.staff = staff
        detail.language = state.language
        detail.explanation = state.language == .korean ? ctx.note : .none
        var say: String?
        if case .ready(let text, _) = ctx.note { say = text.say }
        detail.tryPhrase = SkillRequestText.tryPhrase(say: say, name: detail.item.name)
        detail.primary = primary(ctx)
        detail.skillToolOff = skillToolOff

        let own = ctx.ownName.flatMap { name in raw.installed.first { $0.name == name } } ?? ctx.hub.flatMap(installedEntry(for:))
        detail.canEdit = own.map { $0.provenance != "external" } ?? false
        if let hub = ctx.hub, inLedger(hub) {
            detail.canRemove = true
            detail.removeBlockedReason = nil
        } else {
            detail.canRemove = false
            detail.removeArmed = false
            detail.removeBlockedReason = own == nil ? nil : (own?.provenance == "hub"
                ? "설치 기록을 찾지 못해 여기서 제거할 수 없어요" : "장터에서 받은 스킬만 여기서 제거할 수 있어요")
        }
        detail.removing = ctx.hub.flatMap(removeKey).map(removing.contains) ?? false
        state.detail = detail
    }

    private func primary(_ ctx: DetailContext) -> SkillPrimary {
        guard raw.listsLoaded else { return .disabled("직원의 스킬 목록을 읽는 중이에요") }
        if let name = ctx.ownName {
            guard let own = raw.installed.first(where: { $0.name == name }) else { return .recheck("직원의 목록에서 찾지 못했어요") }
            return own.enabled ? .ready : .enable
        }
        guard let hub = ctx.hub else { return .disabled("스킬을 찾지 못했어요") }
        let run = runKey(hub).flatMap { runs[$0] }
        if run?.stage == .running { return .installing }
        if run?.stage == .checking { return .checking }
        if inLedger(hub) {
            guard let own = installedEntry(for: hub) else { return .recheck("설치했지만 목록에서 확인하지 못했어요") }
            return own.enabled ? .ready : .enable
        }
        if case .done(let outcome) = run?.stage {
            switch outcome {
            case .conflict: return .disabled("같은 이름의 스킬이 이미 있어요")
            case .otherSource: return .disabled("다른 출처의 같은 이름 스킬이에요")
            case .blocked(let reason): return .disabled(reason)
            case .failed(let reason): return .retry(reason)
            case .notInstalled: return .retry("설치되지 않았어요")
            case .unverified: return .recheck("설치 결과를 확인하지 못했어요")
            case .installed, .already, .disabled, .unlisted: return .recheck("설치 기록을 다시 확인해 주세요")
            }
        }
        if case .blocked(let reason, _) = state.detail?.scan { return .disabled(reason) }
        if nameTaken(hub) { return .disabled("같은 이름의 스킬이 이미 있어요") }
        if ctx.sameAsOfficial { return .disabled(SkillInstallTarget.sameNameReason) }
        return .install
    }

    /// 열린 상세에서 공식 스킬로 바뀐 자료를 모두 비운다. 상세와 설치 전 확인이 함께 쓴다.
    /// 이미 떠 있던 검사·준비물의 답은 `sameAsOfficial`과 `documentEpoch`로 버린다.
    func showSameAsOfficial() {
        documentEpoch += 1
        keysEpoch += 1
        detailContext?.sameAsOfficial = true
        detailContext?.skillMD = nil
        detailContext?.previewName = nil
        detailContext?.requirements = nil
        state.detail?.scan = nil
        state.detail?.document = ""
        state.detail?.files = []
        state.detail?.keys = []
        state.detail?.commands = []
        state.detail?.documentPhase = .failed(SkillInstallTarget.sameNameReason)
        state.detail?.requirementsPhase = .idle
        dirty = dirty.filter { !$0.hasPrefix("key:") }
        renderDetail()
    }

    // MARK: 원문과 준비물

    func loadDocument() {
        guard let ctx = detailContext, let service, let profile = state.selectedStaff?.profile else { return }
        // 다시 읽기를 누르면 앞서 떠 있던 원문·준비물의 답은 버린다.
        documentEpoch += 1
        let epoch = documentEpoch
        state.detail?.documentPhase = .loading
        state.detail?.requirementsPhase = .loading
        spawn {
            var markdown: String?
            var files: [String] = []
            var previewName: String?
            var failure: String?
            if let hub = ctx.hub {
                do {
                    let preview = try await service.preview(identifier: SkillInstallTarget.identifier(hub), profile: profile)
                    if SkillInstallTarget.replacedByOfficial(hub, preview) {
                        guard ctx.ownName != nil else {
                            if epoch == self.documentEpoch { self.showSameAsOfficial() }
                            return
                        }
                        // 이미 가진 스킬이면 공식 원문 대신 아래에서 직원의 글을 읽는다.
                    } else {
                        markdown = preview.skillMD
                        files = preview.files
                        previewName = preview.name
                    }
                } catch {
                    failure = SkillServerText.korean(error)
                }
            }
            // 장터 스킬이 아닌 직원 스킬의 원문은 직원의 글을 읽는다(장터 원문을 받지 못한 설치된 스킬도).
            if markdown == nil, let name = ctx.ownName {
                do {
                    markdown = try await service.content(name: name, profile: profile)
                    failure = markdown == nil ? "스킬 글을 찾지 못했어요" : nil
                } catch {
                    failure = SkillServerText.korean(error)
                }
            }
            guard epoch == self.documentEpoch else { return }
            guard let markdown else {
                self.state.detail?.documentPhase = .failed("원문을 읽지 못했어요. " + (failure ?? ""))
                self.state.detail?.requirementsPhase = .failed("원문을 읽지 못해 준비물을 확인하지 못했어요")
                return
            }
            self.detailContext?.skillMD = markdown
            self.detailContext?.previewName = previewName
            self.state.detail?.document = SkillDocument.body(markdown)
            self.state.detail?.files = files
            self.state.detail?.documentPhase = .ready
            self.renderDetail()
            // 준비물은 설명과 다른 길이다. AI가 실패해도 영향이 없다.
            do {
                let requirements = try await service.requirements(agent: profile, skillMD: markdown)
                guard epoch == self.documentEpoch else { return }
                self.detailContext?.requirements = requirements
                self.state.detail?.commands = requirements.commands
                self.state.detail?.requirementsPhase = .ready
                self.refreshKeys()
            } catch {
                guard epoch == self.documentEpoch else { return }
                self.state.detail?.requirementsPhase = .failed("준비물을 확인하지 못했어요. " + SkillServerText.korean(error))
            }
        }
    }

    // MARK: 쉬운 설명

    /// 앱 묶음 설명이 없는 장터 스킬에만 부른다. 보내는 것은 식별자와 이름뿐이다.
    func loadExplanation(force: Bool) {
        guard state.language == .korean, let ctx = detailContext, let hub = ctx.hub, let service else { return }
        guard officialText(hub.identifier) == nil else { return }
        switch ctx.note {
        case .ready, .loading: return
        case .unavailable: if !force { return }
        case .none: break
        }
        detailContext?.note = .loading
        renderDetail()
        let epoch = detailEpoch
        spawn {
            var result: SkillExplanationState
            // 공개 원문을 받지 못했거나 요청이 실패했을 때만 전에 저장된 설명을 한 번 더 묻는다.
            var askSaved = false
            do {
                let reply = try await service.explain(identifier: hub.identifier, name: hub.name, generate: true)
                if let text = reply.explanation {
                    self.raw.notes[hub.identifier] = text
                    result = .ready(text, byAI: true)
                } else {
                    switch reply.reason {
                    case .notPublic: result = .unavailable("공개 원문을 확인하지 못해 쉬운 설명을 만들지 않았어요", retryable: false)
                    case .unreachable:
                        result = .unavailable("공개 원문을 받아 오지 못해 쉬운 설명을 만들지 못했어요", retryable: true)
                        askSaved = true
                    case nil: result = .unavailable("쉬운 설명을 만들지 못했어요", retryable: true)
                    }
                }
            } catch {
                result = .unavailable("쉬운 설명을 만들지 못했어요. 원문은 그대로 볼 수 있어요", retryable: true)
                askSaved = true
            }
            if askSaved, let saved = try? await service.explain(identifier: hub.identifier, name: hub.name, generate: false),
               let text = saved.explanation {
                self.raw.notes[hub.identifier] = text
                result = .ready(text, byAI: true)
            }
            guard epoch == self.detailEpoch else { return }
            self.detailContext?.note = result
            self.render()
        }
    }

    // MARK: 검사

    func scanDetail() {
        guard let ctx = detailContext, ctx.ownName == nil, !ctx.sameAsOfficial, let hub = ctx.hub, let service,
              let profile = state.selectedStaff?.profile, state.detail?.scan != .scanning else { return }
        state.detail?.scan = .scanning
        let epoch = detailEpoch
        spawn {
            let result: SkillScanState
            do {
                let scan = try await service.scan(identifier: SkillInstallTarget.identifier(hub), profile: profile)
                // 원문보다 검사가 먼저 와도 공식 스킬의 검사 결과를 이 스킬의 것으로 보이지 않는다.
                if SkillInstallTarget.replacedByOfficial(hub, source: "", identifier: scan.identifier) {
                    if epoch == self.detailEpoch { self.showSameAsOfficial() }
                    return
                }
                result = Self.scanState(scan)
            } catch {
                result = .failed("검사하지 못했어요. " + SkillServerText.korean(error))
            }
            guard epoch == self.detailEpoch else { return }
            // 그 사이 설치 흐름이 검사 결과를 적었으면 그대로 둔다.
            if self.state.detail?.scan == .scanning { self.state.detail?.scan = result }
            self.renderDetail()
        }
    }

    // MARK: 키 (4.2절)

    static func keyBlockText(_ block: SkillKeyRequirement.Block) -> String {
        switch block {
        case .reserved: "실행 환경을 바꾸는 이름이라 넣을 수 없어요"
        case .referenced: "직원 설정이 쓰고 있는 이름이라 넣을 수 없어요"
        case .unverified: "이름을 확인하지 못해 넣을 수 없어요"
        }
    }

    static let keyLookupFailed = "키 상태를 확인하지 못해 넣을 수 없어요"

    /// 3~5단계. 목록에 없는 이름은 여기까지 지나야 새 키다.
    static func keyVerdict(_ name: String, messaging: Set<String>, env: [String: HubKeyState]) -> SkillKeyState {
        if messaging.contains(name) { return .blocked("메신저가 쓰는 키라 여기서 넣을 수 없어요") }
        if let key = env[name] {
            if key.ownedByProvider || key.channelManaged { return .blocked("Hermes 로그인 키라 여기서 넣을 수 없어요") }
            // Hermes는 목록에 없는 이름이 `.env`에 있으면 `custom`으로 돌려준다(이 화면에서 넣은 키도 그렇다).
            // 이미 있으면 `설정됨`으로만 보이고, 저장을 여는 조건은 넓히지 않는다.
            if key.category == "custom" {
                return key.isSet ? .alreadySet : .blocked(keyBlockText(.unverified))
            }
            if !["skill", "tool"].contains(key.category) { return .blocked("Hermes 로그인 키라 여기서 넣을 수 없어요") }
            if key.isSet { return .alreadySet }
        }
        return .open
    }

    /// 준비물의 키 줄을 다시 만든다. 열려 있는 입력칸은 확인이 끝날 때까지 그대로 둔다(쓰던 값을 잃지 않게).
    func refreshKeys() {
        guard let ctx = detailContext, let requirements = ctx.requirements, let detail = state.detail else { return }
        let installed = detailInstalled()
        var old: [String: SkillKeyState] = [:]
        for row in detail.keys { old[row.name] = row.state }
        var rows: [SkillKeyRow] = []
        var names = Set<String>()
        var blockedByName = Set<String>()
        for key in requirements.keys where names.insert(key.name).inserted {
            let rowState: SkillKeyState
            if let block = key.blocked {
                rowState = .blocked(Self.keyBlockText(block))
                blockedByName.insert(key.name)
            } else if !installed {
                rowState = old[key.name] == .saving ? .saving : .waitingInstall
            } else {
                switch old[key.name] {
                case .open?, .saving?, .failed?, .alreadySet?, .blocked?: rowState = old[key.name] ?? .checking
                default: rowState = .checking
                }
            }
            let help = key.help.flatMap(URL.init(string:)).flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
            rows.append(SkillKeyRow(name: key.name, prompt: key.prompt, help: help, optional: key.optional, state: rowState))
        }
        state.detail?.keys = rows
        keysEpoch += 1
        let keysEpoch = self.keysEpoch
        let epoch = detailEpoch
        let needsLookup = rows.contains { !blockedByName.contains($0.name) && $0.state != .waitingInstall && $0.state != .saving }
        guard needsLookup else { return }
        guard let service, let profile = state.selectedStaff?.profile else {
            applyKeyLookup(nil, blockedByName)
            return
        }
        spawn {
            var lookup: (Set<String>, [String: HubKeyState])?
            do {
                let messaging = try await service.messagingKeyNames(profile: profile)
                let env = try await service.keys(profile: profile)
                lookup = (messaging, env)
            } catch {
                lookup = nil
            }
            guard keysEpoch == self.keysEpoch, epoch == self.detailEpoch else { return }
            self.applyKeyLookup(lookup, blockedByName)
        }
    }

    private func applyKeyLookup(_ lookup: (Set<String>, [String: HubKeyState])?, _ blockedByName: Set<String>) {
        guard var detail = state.detail else { return }
        for index in detail.keys.indices {
            let row = detail.keys[index]
            if blockedByName.contains(row.name) || row.state == .waitingInstall || row.state == .saving { continue }
            // 어느 조회든 실패하면 막는다.
            let verdict = lookup.map { Self.keyVerdict(row.name, messaging: $0.0, env: $0.1) } ?? .blocked(Self.keyLookupFailed)
            if verdict == .open, case .failed = row.state { continue }
            detail.keys[index].state = verdict
            if !verdict.showsField { dirty.remove("key:" + row.name) }
        }
        state.detail = detail
    }

    private func setKeyState(_ name: String, _ keyState: SkillKeyState) {
        guard let index = state.detail?.keys.firstIndex(where: { $0.name == name }) else { return }
        state.detail?.keys[index].state = keyState
        if !keyState.showsField { dirty.remove("key:" + name) }
    }

    /// 비어 있는 새 키만 넣는다. 다섯 단계를 모두 다시 확인하고 바로 보낸다.
    /// 값은 이 함수의 인자와 뒤에서 도는 일 안에만 있고, 상태·안내판·로그·UserDefaults·오류 글에 넣지 않는다.
    func saveKey(name: String, value: String) {
        guard let service, let staff = state.selectedStaff, let ctx = detailContext,
              let row = state.detail?.keys.first(where: { $0.name == name }) else { return }
        switch row.state {
        case .open, .failed: break
        default: return
        }
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return setKeyState(name, .failed("키 값이 비어 있어요"))
        }
        guard !value.contains(where: \.isNewline) else {
            return setKeyState(name, .failed("키 값에 줄바꿈이 있어 저장하지 않았어요. 한 줄로 넣어 주세요"))
        }
        guard let skillMD = ctx.skillMD, detailInstalled() else {
            return setKeyState(name, .failed("스킬을 확인하지 못해 저장하지 않았어요. 다시 해 주세요"))
        }
        setKeyState(name, .saving)
        let profile = staff.profile
        let scope = self.scope
        let epoch = detailEpoch
        let title = state.detail?.item.title ?? name
        spawn { [value] in
            var verdict: SkillKeyState
            do {
                let requirements = try await service.requirements(agent: profile, skillMD: skillMD)
                let messaging = try await service.messagingKeyNames(profile: profile)
                let env = try await service.keys(profile: profile)
                if let key = requirements.keys.first(where: { $0.name == name }) {
                    verdict = key.blocked.map { .blocked(Self.keyBlockText($0)) } ?? Self.keyVerdict(name, messaging: messaging, env: env)
                } else {
                    verdict = .blocked(Self.keyBlockText(.unverified))
                }
            } catch {
                verdict = .failed("저장 전 확인을 하지 못해 저장하지 않았어요. 다시 해 주세요")
            }
            // 확인하는 사이 직원·연결·스킬이 바뀌었으면 보내지 않는다.
            guard scope == self.scope, epoch == self.detailEpoch else { return }
            if verdict == .open, !self.detailInstalled() { verdict = .waitingInstall }
            guard verdict == .open else { return self.setKeyState(name, verdict) }

            // 여기서부터는 시작할 때의 직원에게 그대로 끝난다. 결과는 그 직원 이름으로 안내판에 적는다.
            let jobID = self.addJob(.key, title: title, staffName: staff.name, detail: "\(name) 키 저장 중")
            let current: @MainActor () -> Bool = { scope == self.scope && epoch == self.detailEpoch }
            do {
                try await service.saveKey(name: name, value: value, profile: profile)
            } catch {
                // 서버 글은 옮기지 않는다(보낸 값이 섞여 있을 수 있다).
                let reason = SkillServerText.korean(error)
                self.updateJob(jobID, .delayed, "\(name) 키 저장 실패: " + reason)
                if current() { self.setKeyState(name, .failed("저장하지 못했어요. " + reason)) }
                return
            }
            let confirmed = (try? await service.keys(profile: profile))?[name]?.isSet == true
            if confirmed {
                self.updateJob(jobID, .departed, "\(name) 키 저장 완료")
            } else {
                self.updateJob(jobID, .delayed, "\(name) 키가 저장됐는지 확인하지 못했어요")
            }
            guard current() else { return }
            self.setKeyState(name, confirmed ? .alreadySet : .failed("저장됐는지 확인하지 못했어요. 다시 해 주세요"))
        }
    }

    // MARK: 스킬 도구

    func loadSkillTool() {
        guard let service, let profile = state.selectedStaff?.profile else { return }
        let scope = self.scope
        spawn {
            guard let config = try? await service.agentConfig(profile: profile), scope == self.scope else { return }
            // 직원 설정의 도구 묶음에서 `skills`가 꺼져 있을 때만 알린다.
            self.skillToolOff = config.toolsets.first { $0.name == "skills" }.map { !$0.enabled } ?? false
            self.state.detail?.skillToolOff = self.skillToolOff
        }
    }

    func enableSkillTool() {
        guard skillToolOff, !toolChanging, let service, let profile = state.selectedStaff?.profile else { return }
        toolChanging = true
        state.detail?.error = nil
        let scope = self.scope
        spawn {
            defer { self.toolChanging = false }
            do {
                let toolset = try await service.setToolset(profile: profile, name: "skills", enabled: true)
                guard scope == self.scope else { return }
                self.skillToolOff = !toolset.enabled
                self.state.detail?.skillToolOff = self.skillToolOff
                if !toolset.enabled { self.state.detail?.error = "스킬 도구가 켜지지 않았어요" }
            } catch {
                guard scope == self.scope else { return }
                self.state.detail?.error = "스킬 도구를 켜지 못했어요. " + SkillServerText.korean(error)
            }
        }
    }
}
