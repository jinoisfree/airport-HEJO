// 다섯 칸 창과 견본: 열기, 선택지, 저장. 쓰는 글은 화면이 들고 있고 여기서는 저장할 때만 받는다.
import Foundation
import HejoCore

extension ScheduleModel {
    // MARK: 열기

    /// 빈 창. 맡길 직원을 정하지 않았으면 고른 직원, 헤드, 첫 직원 순서로 채운다.
    func newSchedule(text: String, profile: String?) {
        var draft = ScheduleDraft()
        draft.text = text
        let scope = scope
        work { [self] in
            // 헤드와 받을 대화를 알아야 기본값을 정할 수 있다.
            await readTopics()
            guard scope == self.scope else { return }
            draft.profile = profile ?? state.staffFilter ?? raw.topics.first(where: \.isHead)?.members.first
                ?? raw.staff.first?.profile ?? ""
            draft.destination = destination(for: draft.profile)
            openNew(draft)
        }
    }

    /// 결과를 HEJO 대화로 받는 것이 기본이다. 헤드는 관제실, 다른 직원은 그 직원이 있는 프로젝트의 새 대화.
    private func destination(for profile: String) -> ScheduleDraft.Destination {
        let head = raw.topics.first(where: \.isHead)
        if let head, head.members.contains(profile) { return .topic(head.id) }
        if let project = host.projects().first(where: { $0.members.contains(profile) }) { return .newTopic(projectID: project.id) }
        return head.map { .topic($0.id) } ?? .none
    }

    func openNew(_ draft: ScheduleDraft) {
        guard state.editor == nil else { return }
        // 견본에서 만들다 멈춘 예약이 있으면 그것으로 이어 간다.
        let making = raw.template.flatMap { $0.draft == draft ? $0.making : nil } ?? ScheduleMaking()
        raw.template = nil
        open(.create, .basic, localized(draft), making)
        state.editor?.canContinue = making.canContinue
    }

    func edit(_ id: ScheduleID, _ tab: ScheduleEditorState.Tab) {
        guard state.editor == nil, let entry = entry(id), entry.isEditable, let job = entry.job, !isBusy(id) else { return }
        let draft = ScheduleFields.draft(of: job, link: entry.link)
        // 끝난 예약의 일정은 고칠 수 없다. 같은 내용으로 새 예약을 쓴다.
        if entry.isFinished { return open(.create, tab, draft, ScheduleMaking()) }
        open(.edit(id), tab, draft, ScheduleMaking(job, link: entry.link))
        state.editor?.paused = !job.enabled
        state.editor?.toolsCannotInherit = job.enabledToolsets == []
    }

    private func open(_ mode: ScheduleEditorState.Mode, _ tab: ScheduleEditorState.Tab, _ draft: ScheduleDraft, _ making: ScheduleMaking) {
        raw.making = making
        raw.dirty = false
        state.editor = ScheduleEditorState(
            session: UUID(), mode: mode, tab: tab, initial: draft, topics: topicChoices(including: draft.destination),
            projects: host.projects(), choiceSupported: raw.choiceSupported)
        loadChoices(draft.profile)
    }

    /// 시간대를 정하지 않은 새 예약은 이 Mac의 시간대로 저장한다.
    private func localized(_ draft: ScheduleDraft) -> ScheduleDraft {
        var draft = draft
        draft.rule.timeZone = draft.rule.timeZone ?? calendar.timeZone.identifier
        return draft
    }

    /// 최근 목록에 없어도 연결된 대화는 고를 수 있어야 한다.
    func topicChoices(including destination: ScheduleDraft.Destination) -> [ScheduleTopicChoice] {
        guard case .topic(let id) = destination, !raw.topics.contains(where: { $0.id == id }), let topic = raw.otherTopics[id].flatMap(\.self)
        else { return raw.topics }
        return raw.topics + [topic]
    }

    func dropEditor() {
        state.editor = nil
        raw.making = nil
        raw.dirty = false
        choicesEpoch += 1
    }

    // MARK: 선택지

    /// 직원의 스킬·모델·도구·받을 곳. 하나를 읽지 못해도 나머지는 보인다.
    func loadChoices(_ profile: String) {
        guard let editor = state.editor else { return }
        choicesEpoch += 1
        let turn = choicesEpoch, host = host, service = service
        let editing: ScheduleID? = if case .edit(let id) = editor.mode { id } else { nil }
        var choices = ScheduleChoices(profile: profile, phase: .loading)
        choices.jobs = (raw.jobs[profile] ?? []).filter { ScheduleID($0) != editing }.map { .init(id: $0.id, name: $0.name) }
        state.editor?.choices = choices
        guard !profile.isEmpty else {
            state.editor?.choices.phase = .idle
            return
        }
        work { [self] in
            async let targets = Self.attempt { try await service?.targets(profile: profile) }
            async let skills = Self.attempt { try await host.skills(profile) }
            async let models = Self.attempt { try await host.models(profile) }
            async let tools = Self.attempt { try await host.toolsets(profile) }
            let replies = await (targets, skills, models, tools)
            guard turn == choicesEpoch, state.editor != nil else { return }
            var failures: [any Error] = []
            func value<T>(_ reply: Result<T, any Error>) -> T? {
                switch reply {
                case .success(let value): return value
                case .failure(let error):
                    failures.append(error)
                    return nil
                }
            }
            choices.targets = value(replies.0).flatMap(\.self) ?? raw.targets[profile] ?? []
            choices.skills = value(replies.1) ?? []
            choices.models = value(replies.2) ?? []
            choices.tools = value(replies.3) ?? []
            if !choices.targets.isEmpty { raw.targets[profile] = choices.targets }
            choices.phase = failures.count == 4 ? .failed(ScheduleErrorText.korean(failures[0])) : .ready
            state.editor?.choices = choices
        }
    }

    // MARK: 저장

    func save(_ draft: ScheduleDraft, paused: Bool) {
        guard let editor = state.editor, !editor.saving, let making = raw.making else { return }
        if case .edit(let id) = editor.mode, raw.links[id]?.signal != nil || entry(id)?.source == .signal {
            state.editor?.error = "예약을 바꾸려면 헤드에게 요청하세요."
            return
        }
        if let reason = refusal(draft, making, was: editor.initial.rule) {
            state.editor?.error = reason
            return
        }
        let session = editor.session, wasExisting = making.existing
        let editing: ScheduleID? = if case .edit(let id) = editor.mode { id } else { nil }
        state.editor?.saving = true
        state.editor?.error = nil
        if let editing { raw.busy.insert(editing) }
        let scope = scope
        work { [self] in
            let reply = await saved(draft, making, paused: paused, spellsTools: editor.toolsCannotInherit)
            guard scope == self.scope else { return }
            if let editing { raw.busy.remove(editing) }
            guard state.editor?.session == session else { return refresh() }
            switch reply {
            case .success(let job):
                dropEditor()
                show(ScheduleID(job))
                say(wasExisting ? "예약을 고쳤어요." : created(job))
            case .failure(let error):
                state.editor?.saving = false
                state.editor?.error = ScheduleErrorText.korean(error)
                state.editor?.canContinue = making.canContinue
                render()
            }
            refresh()
        }
    }

    private func saved(
        _ draft: ScheduleDraft, _ making: ScheduleMaking, paused: Bool, spellsTools: Bool
    ) async -> Result<ScheduleJob, any Error> {
        do {
            var fields = ScheduleFields.all(draft)
            // 비어 있던 도구 목록은 `null`로 되돌아가지 않는다. 그 직원의 켜진 도구를 모두 적는다.
            if spellsTools, draft.tools == .inherit, making.profile == draft.profile {
                let tools = try await stay(await host.toolsets(draft.profile)).filter(\.enabled)
                fields[.enabledToolsets] = .array(tools.map { .string($0.name) })
            }
            return .success(try await build(
                making, profile: draft.profile, fields: fields,
                // 스크립트만 실행하는 예약에는 대화로 넣을 기록이 없다.
                destination: draft.scriptOnly ? .none : draft.destination, choiceOnly: draft.choiceOnly, paused: paused))
        } catch {
            return .failure(error)
        }
    }

    private func created(_ job: ScheduleJob) -> String {
        guard job.enabled else { return "멈춘 채로 저장했어요. 켜면 그때부터 실행해요." }
        return job.nextRunAt.map { "예약했어요. \(text.full($0))에 처음 실행해요." } ?? "예약했어요."
    }

    /// 보내기 전에 아는 거절. Hermes가 받지 않거나 잘못 저장하는 값을 막는다.
    private func refusal(_ draft: ScheduleDraft, _ making: ScheduleMaking, was rule: ScheduleRuleDraft?) -> String? {
        func blank(_ text: String) -> Bool { text.allSatisfy(\.isWhitespace) }
        guard raw.staff.contains(where: { $0.profile == draft.profile }) else { return "맡길 직원을 골라 주세요." }
        if let problem = choiceRefusal(draft, making) { return problem }
        if draft.scriptOnly, blank(draft.script) { return "스크립트만 실행하려면 스크립트 파일 이름을 적어 주세요." }
        if blank(draft.ask), blank(draft.script), draft.skills.isEmpty { return "할 일을 적어 주세요." }
        if case .url(let url) = draft.monitor, blank(url) { return "바뀌었는지 볼 주소를 적어 주세요." }
        if case .script(let script) = draft.monitor, blank(script) { return "바뀌었는지 볼 스크립트를 적어 주세요." }
        let isNew = !making.existing || making.profile != draft.profile
        if isNew || draft.rule != rule, let problem = ScheduleRule.problem(draft.rule, now: now()) { return problem + "." }
        if let times = draft.repeatTimes, draft.rule.kind != .once {
            let done = isNew ? 0 : making.job?.repeatCompleted ?? 0
            if times <= done { return done == 0 ? "실행 횟수는 1번 이상으로 적어 주세요." : "이미 \(done)번 실행했어요. 횟수를 더 크게 적어 주세요." }
        }
        if isNew, draft.references.contains(where: { jobName($0, profile: draft.profile) == nil }) {
            return "이 직원에게 없는 예약의 결과를 참고하고 있어요. 먼저 빼 주세요."
        }
        guard making.existing, let current = making.job.flatMap({ entry(ScheduleID($0)) }) else { return nil }
        if current.isFinished, draft.rule != rule { return "그사이 끝난 예약이라 일정을 바꿀 수 없어요. 창을 닫고 ‘다시 예약’을 눌러 주세요." }
        return current.isRunning && isNew ? "실행 중에는 직원을 바꿀 수 없어요. 실행이 끝난 뒤에 해 주세요." : nil
    }

    func choiceRefusal(_ draft: ScheduleDraft, _ making: ScheduleMaking) -> String? {
        guard draft.choiceOnly || making.choiceOnly != false else { return nil }
        guard raw.choiceSupported else { return "이 서버에서는 고르기 카드를 설정할 수 없어요." }
        let canDisconnect = making.existing && making.choiceOnly == true && making.profile == draft.profile
        return draft.choiceProblem(topics: topicChoices(including: draft.destination), projects: host.projects(), canDisconnect: canDisconnect)
    }

    // MARK: 견본

    func createFromTemplate(_ draft: ScheduleDraft) {
        guard !state.templates.saving else { return }
        let making = raw.template.flatMap { $0.draft == draft ? $0.making : nil } ?? ScheduleMaking()
        let local = localized(draft)
        if let reason = refusal(local, making, was: nil) {
            state.templates.error = reason
            return
        }
        raw.template = (draft, making)
        state.templates.saving = true
        state.templates.error = nil
        let scope = scope
        work { [self] in
            let reply = await saved(local, making, paused: false, spellsTools: false)
            guard scope == self.scope else { return }
            state.templates.saving = false
            switch reply {
            case .success(let job):
                raw.template = nil
                if state.tab == .templates { show(ScheduleID(job)) }
                say(created(job))
            case .failure(let error):
                state.templates.error = ScheduleErrorText.korean(error)
                    + (making.canContinue ? " 멈춘 예약이 남아 있어요. 다시 누르면 이어서 저장해요." : "")
            }
            refresh()
        }
    }

    func loadTemplates() {
        guard let service, let profile = raw.staff.first?.profile, state.templates.phase != .loading else { return }
        state.templates.phase = .loading
        work { [self] in
            do {
                state.templates.blueprints = try await stay(await service.blueprints(profile: profile))
                state.templates.phase = .ready
            } catch is CancellationError {
                return
            } catch {
                state.templates.phase = .failed(ScheduleErrorText.korean(error))
            }
        }
    }
}
