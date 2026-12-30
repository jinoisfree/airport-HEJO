import Foundation
import HejoCore

/// 예약 화면과 터미널의 연결. 오른쪽 대화 칸은 아티팩트처럼 일반 채팅 모델이 그 대화를 고른 상태다.
extension TerminalModel {
    /// 예약 화면을 연다. 보던 대화는 나갈 때 되돌린다.
    func openSchedule(_ id: ScheduleID? = nil) {
        guard overlay == nil, ensureFullMode() else { return }
        if navigation.showingSchedule {
            if let id { schedules.reveal(id) }
            return
        }
        navigation.leave { [weak self] in
            guard let self else { return }
            deskReturn = (selectedProjectID, selectedTopicID)
            navigation.show(.schedule)
            if let id { schedules.reveal(id) }
        }
    }

    /// 결과 글의 `예약 · 이름`을 눌렀다.
    func openSchedule(of mark: MessageSchedule) {
        openSchedule(.job(profile: mark.profile, jobID: mark.jobID))
    }

    func connectSchedules() {
        guard let clients else { return }
        schedules.connect(ScheduleClient(hermes: clients.hermes), links: ScheduleLinkClient(plugin: clients.plugin),
                          serverID: clients.plugin.studioServerID)
    }

    /// 처음 한 번 건다.
    func hostSchedules() {
        var host = ScheduleHost()
        host.staff = { [weak self] in
            guard let self, let plugin = pluginClient else { throw HejoError.unexpected("연결되어 있지 않음") }
            return try await plugin.agents().map { ScheduleStaff(profile: $0.profile, name: $0.displayName) }
        }
        host.topics = { [weak self] in await self?.scheduleTopics() ?? [] }
        host.projects = { [weak self] in
            self?.projects.items.filter { !$0.kind.isBuiltIn }
                .map { ScheduleProjectChoice(id: $0.id, name: $0.name, members: $0.members.map(\.profile)) } ?? []
        }
        host.topic = { [weak self] id in
            guard let self, let topic = try? await pluginClient?.topic(id: id) else { return nil }
            return scheduleChoice(topic)
        }
        host.makeTopic = { [weak self] projectID, title in
            guard let plugin = self?.pluginClient else { throw HejoError.unexpected("연결되어 있지 않음") }
            return try await plugin.createTopic(projectID: projectID, title: title).id
        }
        host.skills = { [weak self] profile in
            guard let clients = self?.clients else { return [] }
            return try await SkillHubClient(hermes: clients.hermes, plugin: clients.plugin)
                .installedSkills(profile: profile).filter(\.enabled).map(\.name)
        }
        host.models = { [weak self] in try await self?.pluginClient?.models(agent: $0).models ?? [] }
        host.toolsets = { [weak self] in try await self?.pluginClient?.agentConfig(profile: $0).toolsets ?? [] }
        host.dailyArtifacts = { [weak self] in
            guard let plugin = self?.pluginClient else { return [] }
            do {
                var items: [Artifact] = [], seen: Set<String> = []
                var after: String?
                repeat {
                    let page = try await plugin.artifacts(ArtifactQuery(scope: .daily), limit: 40, after: after)
                    items += page.items
                    after = page.page.after
                    if let after, !seen.insert(after).inserted { throw HejoError.unexpected("예약 목록의 쪽이 반복돼요.") }
                } while after != nil
                return items
            } catch let error as HejoError where error.isUnsupportedByServer {
                return []
            }
        }
        host.turnOffDaily = { [weak self] id in _ = try await self?.pluginClient?.updateArtifact(id: id, daily: false) }
        host.waitingAnswers = { [weak self] in
            Set(self?.pending.items.map { ScheduleHost.Answer(topicID: $0.topicID, profile: $0.profile) } ?? [])
        }
        host.openArtifact = { [weak self] id in
            guard let self else { return }
            openArtifacts()
            guard navigation.showingArtifacts else { return }
            Task { await self.artifacts.open(id, version: nil) }
        }
        host.openHire = { [weak self] in self?.navigation.openSettings(.agents) }
        host.reconnect = { [weak self] in self?.reconnect() }
        host.showTalk = { [weak self] in self?.openScheduleTalk($0) }
        schedules.host = host
    }

    // MARK: 오른쪽 대화 칸

    /// 예약 화면에 머문 채 그 대화를 고른다. `nil`이면 들어오기 전 대화로 되돌린다.
    func openScheduleTalk(_ talk: ScheduleTalk?) {
        scheduleTalkFailed = false
        guard navigation.showingSchedule else { return }
        switch talk {
        case nil: restoreDeskReturn()
        case .head:
            guard let project = headProject else {
                scheduleTalkFailed = true
                return
            }
            selectProject(project.id)
        case .topic(let id, _):
            guard selectedTopicID != id, let plugin = pluginClient else { return }
            Task { [weak self] in
                let topic = try? await plugin.topic(id: id)
                guard let self, navigation.showingSchedule, schedules.state.talk == talk,
                      pluginClient?.connectionID == plugin.connectionID else { return }
                guard let topic else {
                    scheduleTalkFailed = true
                    return
                }
                selectProject(topic.projectID)
                selectTopic(topic.id, known: topic)
            }
        }
    }

    /// 오른쪽 칸에 채팅을 그려도 되는가. 고른 대화가 이 칸의 대화일 때만 참이다.
    func showsScheduleTalk(_ talk: ScheduleTalk) -> Bool {
        switch talk {
        case .head: headProject != nil && selectedProjectID == headProject?.id
        case .topic(let id, _): selectedTopicID == id
        }
    }

    // MARK: 선택지

    /// 관제실과 일반 게이트의 최근 대화. 고객·개발·시크릿·보관한 대화는 결과를 받을 수 없다.
    private func scheduleTopics() async -> [ScheduleTopicChoice] {
        guard let plugin = pluginClient else { return [] }
        let gates = ([headProject].compactMap { $0 } + projects.items.filter { !$0.kind.isBuiltIn }).prefix(20)
        let pages = await withTaskGroup(of: (Int, [Topic]).self) { group in
            for (index, gate) in gates.enumerated() {
                group.addTask { (index, (try? await plugin.topics(projectID: gate.id, limit: 20).items) ?? []) }
            }
            var pages: [(Int, [Topic])] = []
            for await page in group { pages.append(page) }
            return pages.sorted { $0.0 < $1.0 }
        }
        return pages.flatMap(\.1).filter { !$0.archived && !$0.secret && $0.origin == nil }.compactMap(scheduleChoice)
    }

    private func scheduleChoice(_ topic: Topic) -> ScheduleTopicChoice? {
        let head = headProject?.id == topic.projectID
        guard let project = head ? headProject : projects.items.first(where: { $0.id == topic.projectID }) else { return nil }
        return ScheduleTopicChoice(
            id: topic.id, projectID: topic.projectID, flightCode: topic.flightCode, title: topic.title,
            projectName: head ? "관제실" : project.name, isHead: head, members: project.members.map(\.profile),
            acceptsCards: project.kind == .general && !topic.archived && !topic.secret && topic.origin == nil)
    }
}
