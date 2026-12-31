import Foundation
import HejoCore

/// 아티팩트 화면과 대화의 연결. 오른쪽 대화 칸은 금융 창처럼 일반 채팅 모델이 그 주제를 고른 상태다.
extension TerminalModel {
    // MARK: 화면 드나들기

    /// 아티팩트 화면을 연다. 보던 대화는 나갈 때 되돌린다.
    func openArtifacts() {
        guard ensureFullMode(), !navigation.showingArtifacts else { return }
        navigation.leave { [weak self] in
            guard let self else { return }
            deskReturn = (selectedProjectID, selectedTopicID)
            navigation.show(.artifacts)
            Task {
                await self.artifacts.refresh()
                // 나갔다 온 사이 다른 대화를 골랐을 수 있다. 열려 있던 결과물의 대화로 다시 맞춘다.
                if self.navigation.showingArtifacts, let topicID = self.artifacts.opened?.artifact.topicID { _ = await self.showArtifactTopic(topicID) }
            }
        }
    }

    /// 아티팩트 화면을 나가며 들어오기 전에 보던 대화로 되돌린다.
    func leaveArtifacts() {
        guard navigation.showingArtifacts else { return }
        leaveDesk()
    }

    func leaveSchedule() {
        guard navigation.showingSchedule else { return }
        leaveDesk()
    }

    private func leaveDesk() {
        navigation.showChat()
        restoreDeskReturn()
        deskReturn = nil
    }

    /// 들어오기 전에 보던 대화를 다시 고른다.
    func restoreDeskReturn() {
        let back = deskReturn
        guard let projectID = back?.projectID,
              projectID == headProject?.id || projects.items.contains(where: { $0.id == projectID }) else { return }
        selectProject(projectID, topic: back?.topicID)
    }

    /// 다른 대화로 가려고 아티팩트나 예약 화면을 나간다. 들어오기 전 대화로는 되돌리지 않는다.
    func stayInChat() {
        guard navigation.showingArtifacts || navigation.showingSchedule else { return }
        deskReturn = nil
        navigation.showChat()
    }

    /// 채팅의 결과물 칩을 눌렀다.
    func openArtifact(_ id: String, version: Int) {
        guard overlay == nil else { return }
        openArtifacts()
        guard navigation.showingArtifacts else { return }
        Task { await artifacts.open(id, version: version) }
    }

    func syncArtifactConnection() {
        Task { await artifacts.connectionChanged() }
    }

    // MARK: 삭제 확인창

    nonisolated static let keptArtifactsUnknown = "고정한 아티팩트는 남아요. 개수는 확인하지 못했어요."

    /// 주제들을 지워도 남는 고정 아티팩트 안내. 없거나 서버가 이 기능을 모르면 `nil`.
    func keptArtifactsText(topicIDs: [String]) async -> String? {
        let chunks = stride(from: 0, to: topicIDs.count, by: 100).map { Array(topicIDs[$0..<min($0 + 100, topicIDs.count)]) }
        return await keptArtifactsText(chunks.map { ArtifactQuery(topicIDs: $0, scope: .pinned) })
    }

    func keptArtifactsText(projectID: String) async -> String? {
        await keptArtifactsText([ArtifactQuery(projectID: projectID, scope: .pinned)])
    }

    private func keptArtifactsText(_ queries: [ArtifactQuery]) async -> String? {
        await Self.keptArtifactsText(queries, plugin: pluginClient)
    }

    /// 개발실처럼 터미널 모델 밖의 삭제 확인창도 같은 줄을 쓴다.
    static func keptArtifactsText(_ queries: [ArtifactQuery], plugin: PluginClient?) async -> String? {
        guard let plugin else { return keptArtifactsUnknown }
        // 답이 늦거나 취소가 먹지 않아도 확인창은 2초 넘게 기다리지 않는다.
        let (answers, answer) = AsyncStream.makeStream(of: Result<Int, HejoError>?.self)
        let work = Task {
            do {
                var total = 0
                for query in queries { total += try await plugin.artifacts(query, limit: 1).total }
                answer.yield(.success(total))
            } catch {
                answer.yield(.failure((error as? HejoError) ?? .unexpected(String(describing: type(of: error)))))
            }
        }
        let timer = Task {
            try? await Task.sleep(for: .seconds(2))
            answer.yield(nil)
        }
        var first = answers.makeAsyncIterator()
        let count = await first.next() ?? nil
        work.cancel()
        timer.cancel()
        switch count {
        case .success(0): return nil
        case .success(let count): return "고정한 아티팩트 \(count)개는 남아요."
        case .failure(let error) where error.isUnsupportedByServer: return nil
        case .failure, nil: return keptArtifactsUnknown
        }
    }
}

extension TerminalModel: ArtifactHost {
    var artifactServer: (any ArtifactServing)? { pluginClient }
    /// 주소가 바뀔 때만 다른 서버로 본다. 로그인이 풀리거나 끊겼다 이어져도 고치던 글이 남는다.
    var artifactServerKey: String? { currentAddress }

    var isArtifactOnline: Bool {
        guard phase.isConnected else { return false }
        switch eventStream {
        case .idle, .live: return true
        default: return false
        }
    }

    var artifactGates: [ArtifactGate] {
        let general = projects.items.filter { !$0.kind.isBuiltIn }
        return ([headProject].compactMap { $0 } + general).map { ArtifactGate(id: $0.id, code: gateLabel(of: $0.id), name: $0.name) }
    }

    func artifactPeople(in projectID: String) -> [ArtifactPerson] {
        artifactProject(projectID)?.members.map { ArtifactPerson(profile: $0.profile, name: $0.displayNameOrProfile) } ?? []
    }

    func artifactPersonName(_ profile: String) -> String {
        for project in [headProject].compactMap({ $0 }) + projects.items {
            if let member = project.members.first(where: { $0.profile == profile }) { return member.displayNameOrProfile }
        }
        return profile
    }

    private func artifactProject(_ id: String) -> Project? {
        headProject?.id == id ? headProject : projects.items.first { $0.id == id }
    }

    /// 게이트마다 최근 대화 몇 개를 읽어 새 순서로 섞는다. 읽지 못한 게이트는 빠진다.
    func artifactTopicChoices() async -> [ArtifactTopicChoice] {
        guard let plugin = pluginClient else { return [] }
        let gates = artifactGates.prefix(12)
        let topics = await withTaskGroup(of: [Topic].self) { group in
            for gate in gates {
                group.addTask { (try? await plugin.topics(projectID: gate.id, limit: 8).items) ?? [] }
            }
            var all: [Topic] = []
            for await page in group { all += page }
            return all
        }
        return topics.filter { !$0.archived && !$0.secret && $0.origin == nil }  // 시크릿 대화에는 붙일 수 없다
            .sorted { ($0.lastMessageAt ?? $0.createdAt) > ($1.lastMessageAt ?? $1.createdAt) }
            .prefix(20)
            .map { topic in
                ArtifactTopicChoice(id: topic.id, projectID: topic.projectID, flightCode: topic.flightCode, title: topic.title,
                                    projectName: gates.first { $0.id == topic.projectID }?.name ?? "")
            }
    }

    func showArtifactTopic(_ topicID: String) async -> Bool {
        // 읽는 사이 다른 결과물을 열거나 연결이 바뀌었으면 늦게 온 대화로 바꾸지 않는다.
        guard wantsArtifactTopic(topicID), let plugin = pluginClient else { return false }
        artifactTopicFailed = false
        if selectedTopicID == topicID { return true }
        let topic = try? await plugin.topic(id: topicID)
        guard wantsArtifactTopic(topicID), pluginClient?.connectionID == plugin.connectionID, !Task.isCancelled else { return false }
        if let topic {
            selectProject(topic.projectID)
            selectTopic(topic.id, known: topic, markRead: false)
        }
        artifactTopicFailed = selectedTopicID != topicID
        return !artifactTopicFailed
    }

    private func wantsArtifactTopic(_ topicID: String) -> Bool {
        presentation.mode == .full && navigation.showingArtifacts && artifacts.opened?.artifact.topicID == topicID
    }

    /// 오른쪽 대화 칸에 채팅을 그려도 되는가. 고른 대화가 열어 둔 결과물의 대화일 때만 참이다.
    var showsArtifactTopic: Bool {
        guard let topicID = artifacts.opened?.artifact.topicID else { return false }
        return selectedTopicID == topicID
    }

    /// 이벤트만 끊겼을 때는 스스로 다시 잇는다. 그때 새로 연결하면 보던 화면을 처음부터 다시 읽는다.
    func reconnectArtifacts() {
        guard phase.isConnected else { return reconnect() }
        artifacts.notice = ArtifactNotice("연결을 다시 잇고 있어요. 잠시만 기다려 주세요")
    }

    func leaveToTopic(_ topicID: String) async -> Bool { await openTopic(id: topicID) }

    func startArtifactTopic(projectID: String, profile: String, text: String) async -> String? {
        guard let plugin = pluginClient else { return "연결되면 만들 수 있어요" }
        // 결과를 모른 채 같은 내용을 다시 누르면 같은 요청으로 본다(대화가 두 개 생기지 않는다).
        let key = [projectID, profile, text].joined(separator: "\u{0}")
        let previousID = artifactStart.flatMap { $0.key == key ? $0.clientMessageID : nil }
        let clientID = previousID ?? makeClientMessageID()
        artifactStart = (key, clientID)
        do {
            _ = try await plugin.startTopic(
                projectID: projectID, text: text, to: [profile], clientMessageID: clientID, artifactContext: .create,
                retryAfterUnknown: previousID != nil)
            if artifactStart?.key == key { artifactStart = nil }
            return nil
        } catch TopicStartFailure.rejected(let error) {
            artifactStart = nil
            return TerminalErrorText.text(error)
        } catch {
            return "만들기를 부탁했는지 확인하지 못했어요. 다시 누르면 같은 부탁으로 이어져요."
        }
    }

    func attachArtifact(_ file: PendingFile, to target: ArtifactUseTarget) async -> Bool {
        switch target {
        case .topic(let topic):
            guard await leaveToTopic(topic.id), selectedTopicID == topic.id else { return false }
            let before = draft.attachments.count
            await attachGenerated(file)
            // 올리지 못한 첨부는 칩이 남아도 붙인 것이 아니다.
            return draft.attachments.count > before && draft.attachments.last?.isFailed == false
        case .newTopic(let projectID):
            guard pluginClient != nil else { return false }
            guard openInChat({ $0.selectProject(projectID) }), selectedProjectID == projectID else { return false }
            overlay = .newTopic
            attachGeneratedToTopicStart(file)
            return topicStart?.hasContent == true
        }
    }

    func retryArtifactDelivery(_ deliveryID: String) async -> Bool {
        guard let plugin = pluginClient else { return false }
        return (try? await plugin.retryDelivery(id: deliveryID)) != nil
    }

    func stopArtifactReply(topicID: String, profile: String) async -> Bool {
        guard let plugin = pluginClient else { return false }
        return (try? await plugin.interrupt(topicID: topicID, profiles: [profile])) != nil
    }
}
