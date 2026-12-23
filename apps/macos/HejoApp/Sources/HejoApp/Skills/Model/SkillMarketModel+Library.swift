// 설치됨 탭의 스위치와 창(새로 만들기·고치기·가르치기), 새 대화에서 써 보기.
import Foundation
import HejoCore

extension SkillMarketModel {
    // MARK: 검색

    /// 바로 간단한 묶음으로 거르고, 글이 0.4초 그대로면 낱말표로 푼 묶음으로 다시 거른다. AI는 부르지 않는다.
    func libraryQueryChanged() {
        librarySearch += 1
        let id = librarySearch
        let text = SkillSearch.clean(state.library.query)
        libraryGroups = SkillSearch.simpleGroups(text)
        render()
        guard !text.isEmpty, !SkillSearch.isTooLong(text), !SkillSearch.isAddress(text) else { return }
        spawn {
            try? await self.sleep(Self.filterDelay)
            guard id == self.librarySearch, let service = self.service,
                  let terms = try? await service.terms(query: text, generate: false), id == self.librarySearch else { return }
            self.libraryGroups = terms.groups
            self.render()
        }
    }

    // MARK: 켜기·끄기, 계속 보관

    /// 목록 줄(`own:`)이나 장터 줄(`hub:`)이 가리키는 직원 스킬의 이름.
    private func installedName(itemID: String) -> String? {
        if itemID.hasPrefix("own:") {
            let name = String(itemID.dropFirst(4))
            return raw.installed.contains { $0.name == name } ? name : nil
        }
        return hubSkill(itemID: itemID).flatMap(installedEntry(for:))?.name
    }

    private func report(_ message: String?) {
        state.library.error = message
        state.detail?.error = message
    }

    private func setInstalled(_ name: String, _ change: (inout InstalledSkill) -> Void) {
        guard let index = raw.installed.firstIndex(where: { $0.name == name }) else { return }
        change(&raw.installed[index])
    }

    func setEnabled(itemID: String, _ on: Bool) {
        guard let service, let profile = state.selectedStaff?.profile, let name = installedName(itemID: itemID),
              let before = raw.installed.first(where: { $0.name == name })?.enabled,
              before != on, !raw.toggling.contains(name) else { return }
        raw.toggling.insert(name)
        setInstalled(name) { $0.enabled = on }
        report(nil)
        render()
        let scope = self.scope
        spawn {
            do {
                // 응답의 다시 읽은 값을 쓴다.
                let result = try await service.setSkill(profile: profile, name: name, enabled: on)
                guard scope == self.scope else { return }
                self.setInstalled(name) { $0.enabled = result.enabled }
                if result.enabled != on { self.report(on ? "스킬이 켜지지 않았어요" : "스킬이 꺼지지 않았어요") }
            } catch {
                guard scope == self.scope else { return }
                self.setInstalled(name) { $0.enabled = before }
                self.report((on ? "스킬을 켜지 못했어요. " : "스킬을 끄지 못했어요. ") + SkillServerText.korean(error))
            }
            self.raw.toggling.remove(name)
            self.render()
            self.refreshKeys()
        }
    }

    func setLocked(itemID: String, _ on: Bool) {
        guard let service, let profile = state.selectedStaff?.profile, let name = installedName(itemID: itemID),
              let before = raw.installed.first(where: { $0.name == name })?.locked,
              before != on, !raw.locking.contains(name) else { return }
        raw.locking.insert(name)
        setInstalled(name) { $0.locked = on }
        report(nil)
        render()
        let scope = self.scope
        spawn {
            do {
                try await service.setLocked(name: name, locked: on, profile: profile)
                // 직원 목록의 `locked`를 다시 읽어 확인한다.
                let list = try await service.installedSkills(profile: profile)
                guard scope == self.scope else { return }
                self.raw.installed = list
                if list.first(where: { $0.name == name })?.locked != on { self.report("계속 보관 설정이 바뀌지 않았어요") }
            } catch {
                guard scope == self.scope else { return }
                self.setInstalled(name) { $0.locked = before }
                self.report("계속 보관 설정을 바꾸지 못했어요. " + SkillServerText.korean(error))
            }
            self.raw.locking.remove(name)
            self.render()
        }
    }

    // MARK: 창

    func openSheet(_ kind: SkillSheetState.Kind) {
        guard let staff = state.selectedStaff, state.sheet == nil else { return }
        sheetEpoch += 1
        state.sheet = SkillSheetState(kind: kind, staffName: staff.name)
    }

    func openEdit() {
        guard let detail = state.detail, detail.canEdit, state.sheet == nil,
              let service, let staff = state.selectedStaff,
              let name = detailContext?.ownName ?? detailContext?.hub.flatMap(installedEntry(for:))?.name else { return }
        sheetEpoch += 1
        let epoch = sheetEpoch
        state.sheet = SkillSheetState(kind: .edit(name: name, title: detail.item.title, fromHub: detail.item.origin == .hub),
                                      staffName: staff.name, loadPhase: .loading)
        spawn {
            let phase: SkillLoadPhase
            var original = ""
            do {
                if let text = try await service.content(name: name, profile: staff.profile) {
                    original = text
                    phase = .ready
                } else {
                    phase = .failed("스킬 글을 찾지 못했어요")
                }
            } catch {
                phase = .failed("스킬 글을 읽지 못했어요. " + SkillServerText.korean(error))
            }
            guard epoch == self.sheetEpoch else { return }
            self.state.sheet?.original = original
            self.state.sheet?.loadPhase = phase
        }
    }

    /// 머리말 `name`·`description`을 가진 SKILL.md를 만들어 보낸다. 실패하면 쓴 글은 창에 그대로 있다.
    func create(_ draft: SkillCreateDraft) {
        guard let sheet = state.sheet, sheet.kind == .create, !sheet.saving,
              let service, let profile = state.selectedStaff?.profile else { return }
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = draft.description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            state.sheet?.error = "이름을 적어 주세요"
            return
        }
        guard !description.isEmpty else {
            state.sheet?.error = "설명을 적어 주세요"
            return
        }
        let category = draft.category.trimmingCharacters(in: .whitespacesAndNewlines)
        let content = SkillDocument.make(name: name, description: description, body: draft.body)
        state.sheet?.saving = true
        state.sheet?.error = nil
        let epoch = sheetEpoch
        let scope = self.scope
        spawn {
            var failure: String?
            do {
                try await service.createSkill(name: name, content: content, category: category.isEmpty ? nil : category, profile: profile)
                let list = try await service.installedSkills(profile: profile)
                if scope == self.scope {
                    self.raw.installed = list
                    self.render()
                }
                if !list.contains(where: { $0.name == name }) { failure = "만들었지만 목록에서 확인하지 못했어요. 새로고침해 주세요" }
            } catch {
                failure = "만들지 못했어요. " + SkillServerText.korean(error)
            }
            guard epoch == self.sheetEpoch else { return }
            if let failure {
                self.state.sheet?.saving = false
                self.state.sheet?.error = failure
            } else {
                self.dropSheet()
            }
        }
    }

    /// 저장한 뒤 다시 읽어 같은 글인지 확인한다.
    func saveEdit(_ text: String) {
        guard let sheet = state.sheet, case .edit(let name, _, _) = sheet.kind, !sheet.saving, sheet.loadPhase == .ready,
              let service, let profile = state.selectedStaff?.profile else { return }
        state.sheet?.saving = true
        state.sheet?.error = nil
        let epoch = sheetEpoch
        let detailEpoch = self.detailEpoch
        spawn {
            var failure: String?
            do {
                try await service.updateContent(name: name, content: text, profile: profile)
                let saved = try await service.content(name: name, profile: profile)
                if saved.map({ SkillDocument.sameContent($0, text) }) != true { failure = "저장한 글과 다시 읽은 글이 달라요. 다시 저장해 주세요" }
            } catch {
                failure = "저장하지 못했어요. " + SkillServerText.korean(error)
            }
            guard epoch == self.sheetEpoch else { return }
            if let failure {
                self.state.sheet?.saving = false
                self.state.sheet?.error = failure
                return
            }
            self.dropSheet()
            if detailEpoch == self.detailEpoch { self.loadDocument() }
        }
    }

    // MARK: 새 대화 카드

    /// 폴더·주소·글을 모아 요청문을 새 대화 카드에 채운다. 보내지 않는다.
    func teach(_ draft: SkillTeachDraft) {
        guard state.sheet?.kind == .teach, let request = SkillRequestText.teach(draft) else { return }
        state.sheet?.error = nil
        openTopic(request, fromSheet: true)
    }

    func tryInNewTopic() {
        guard let detail = state.detail, detail.primary == .ready else { return }
        state.detail?.error = nil
        openTopic(detail.tryPhrase ?? SkillRequestText.tryPhrase(say: nil, name: detail.item.name), fromSheet: false)
    }

    private func openTopic(_ text: String, fromSheet: Bool) {
        guard let staff = state.selectedStaff else { return }
        let topic = PendingTopic(profile: staff.profile, text: "@\(staff.profile) " + text, fromSheet: fromSheet)
        finishTopic(host.openNewTopic(topic.profile, topic.text, false), topic)
    }

    func finishTopic(_ result: SkillMarketHost.TopicResult, _ topic: PendingTopic) {
        switch result {
        case .opened:
            if topic.fromSheet { dropSheet() }
        case .hasDraft:
            // 새 대화 카드에 쓰던 글을 덮지 않고 묻는다.
            pendingTopic = topic
            pendingMove = nil
            state.prompt = .replaceTopicText
        case .noProject:
            let name = state.staff.first { $0.profile == topic.profile }?.name ?? topic.profile
            let message = "\(name) 직원이 들어 있는 프로젝트가 없어요. 프로젝트 구성원으로 추가한 뒤에 다시 해 주세요"
            if topic.fromSheet { state.sheet?.error = message } else { state.detail?.error = message }
        }
    }
}
