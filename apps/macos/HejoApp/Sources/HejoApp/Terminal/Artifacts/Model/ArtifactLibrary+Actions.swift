import Foundation
import HejoCore

/// 처리(지우기·고정·묶음), 만들기, 다른 대화에서 쓰기. 화면은 서버의 답을 받은 뒤에만 바뀐다.
extension ArtifactLibrary {
    // MARK: 여러 개 처리

    func perform(_ action: ArtifactBatchAction, ids: [String], collectionID: String?) async {
        guard !ids.isEmpty else { return }
        // 고치던 것을 지우면 쓰던 글도 사라지므로 먼저 묻는다.
        if action == .trash, let id = opened?.artifact.id, ids.contains(id),
           postponed({ await $0.process(action, ids: ids, collectionID: collectionID) }) { return }
        await process(action, ids: ids, collectionID: collectionID)
    }

    private func process(_ action: ArtifactBatchAction, ids: [String], collectionID: String?, closesSelection: Bool = true) async {
        guard let server = connectedServer else { return tell(ArtifactLibraryText.offline) }
        let epoch = epoch
        let (done, error) = await send(action, ids: ids, collectionID: collectionID, to: server)
        guard epoch == self.epoch else { return }
        if let error {
            // 못 한 것만 고른 채로 두어 바로 다시 할 수 있게 한다.
            if closesSelection { selection?.subtract(done) }
            tell(ArtifactLibraryText.failure(error, ArtifactLibraryText.failed(action)))
            if !done.isEmpty || ArtifactLibraryText.code(error) != nil { await refresh() }
            return
        }
        if closesSelection { selection = nil }
        if done.isEmpty, action != .open, action != .dismiss {
            tell(ArtifactLibraryText.missing)
        } else if let text = ArtifactLibraryText.done(action, count: done.count) {
            var next = ArtifactNotice(text)
            if action == .trash {
                next.undo = { [weak self] in
                    // 되돌리는 사이 새로 고르던 것은 그대로 둔다.
                    guard let self, epoch == self.epoch else { return }
                    await self.process(.restore, ids: done, collectionID: nil, closesSelection: false)
                }
            }
            notice = next
        }
        let isOpened = opened.map { done.contains($0.artifact.id) } ?? false
        if action == .trash, isOpened { clearOpened() }
        await refresh()
        if action != .trash, isOpened { await reloadOpened() }
    }

    /// 서버 한도씩 나눠 보낸다. 중간에 실패하면 그때까지 처리한 것과 오류를 함께 준다.
    private func send(
        _ action: ArtifactBatchAction, ids: [String], collectionID: String?, to server: any ArtifactServing
    ) async -> (done: [String], error: (any Error)?) {
        var seen: Set<String> = []
        let ids = ids.filter { seen.insert($0).inserted }
        let epoch = epoch
        var done: [String] = []
        for start in stride(from: 0, to: ids.count, by: ArtifactLimits.batch) {
            guard epoch == self.epoch else { return (done, CancellationError()) }
            let part = Array(ids[start..<min(start + ArtifactLimits.batch, ids.count)])
            do {
                done += try await server.batchArtifacts(action, ids: part, collectionID: collectionID)
            } catch {
                return (done, error)
            }
        }
        return (done, nil)
    }

    func acknowledgeAll() async {
        guard let server = connectedServer else { return tell(ArtifactLibraryText.offline) }
        let epoch = epoch
        let finished = requests.filter { $0.state != .working }.map(\.messageID)
        do {
            var ids = unread.map(\.id)
            if counts.unread > ids.count {
                // 벨트에는 앞의 40개만 있다. 처리하기 전에 나머지를 끝까지 읽는다.
                var after: String?
                ids = []
                repeat {
                    let page = try await server.artifacts(ArtifactQuery(scope: .unread), limit: Self.pageSize, after: after)
                    ids += page.items.map(\.id)
                    after = page.page.after
                } while after != nil && epoch == self.epoch
            }
            guard epoch == self.epoch else { return }
            let opened = await send(.open, ids: ids, collectionID: nil, to: server)
            guard epoch == self.epoch else { return }
            dropUnread(Set(opened.done))
            if let error = opened.error { throw error }
            if let error = await send(.dismiss, ids: finished, collectionID: nil, to: server).error { throw error }
        } catch {
            guard epoch == self.epoch else { return }
            tell(ArtifactLibraryText.failure(error, ArtifactLibraryText.failed(.open)))
        }
        guard epoch == self.epoch else { return }
        await refresh()
    }

    // MARK: 이름과 매일 갱신

    func rename(_ id: String, to title: String) async -> Bool {
        guard let title = checked(title, limit: ArtifactLimits.title) else { return false }
        return await write("이름을 바꾸지 못했어요") { server in
            let detail = try await server.updateArtifact(id: id, title: title, daily: nil)
            return { $0.adoptWritten(detail); $0.tell("이름을 바꿨어요") }
        }
    }

    func setDaily(_ id: String, on: Bool) async {
        _ = await write(on ? "매일 새로 만들기를 켜지 못했어요" : "매일 새로 만들기를 끄지 못했어요") { server in
            let detail = try await server.updateArtifact(id: id, title: nil, daily: on)
            return {
                $0.adoptWritten(detail)
                $0.tell(on ? "매일 새로 만들기를 켰어요. 예약 화면에서 일정을 확인하세요." : "매일 새로 만들기를 껐어요")
            }
        }
    }

    // MARK: 묶음

    func makeCollection(_ name: String, adding ids: [String]) async -> Bool {
        guard let name = checked(name, limit: ArtifactLimits.collectionName) else { return false }
        guard let server = connectedServer else {
            tell(ArtifactLibraryText.offline)
            return false
        }
        let epoch = epoch
        do {
            let collection = try await server.createArtifactCollection(name: name)
            guard epoch == self.epoch else { return false }
            if ids.isEmpty {
                tell("묶음을 만들었어요")
            } else {
                let (done, error) = await send(.collect, ids: ids, collectionID: collection.id, to: server)
                guard epoch == self.epoch else { return false }
                if error != nil {
                    selection?.subtract(done)
                    // 묶음은 이미 생겼다. 실패로 돌려주면 다시 눌러 같은 묶음이 또 생긴다.
                    tell("묶음은 만들었지만 넣지 못했어요. 다시 넣어 주세요")
                } else {
                    selection = nil
                    tell(ArtifactLibraryText.done(.collect, count: ids.count) ?? "")
                }
            }
            refreshLater()
            if let id = opened?.artifact.id, ids.contains(id) { await reloadOpened() }
            return true
        } catch {
            guard epoch == self.epoch else { return false }
            tell(ArtifactLibraryText.failure(error, "묶음을 만들지 못했어요"))
            return false
        }
    }

    func renameCollection(_ id: String, to name: String) async -> Bool {
        guard let name = checked(name, limit: ArtifactLimits.collectionName) else { return false }
        return await write("묶음 이름을 바꾸지 못했어요") { server in
            _ = try await server.renameArtifactCollection(id: id, name: name)
            return { $0.tell("묶음 이름을 바꿨어요") }
        }
    }

    func deleteCollection(_ id: String) async {
        let isGone = await write("묶음을 지우지 못했어요") { server in
            _ = try await server.deleteArtifactCollection(id: id)
            return { $0.tell("묶음을 지웠어요") }
        }
        // 지운 묶음을 보고 있었으면 전체로 돌아간다.
        if isGone, query.collectionID == id { query.collectionID = nil }
        if isGone, opened?.artifact.collectionIDs.contains(id) == true { await reloadOpened() }
    }

    /// 앞뒤 공백을 떼고 길이를 본다. 맞지 않으면 까닭을 알리고 `nil`.
    private func checked(_ name: String, limit: Int) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            tell("이름을 적어 주세요")
            return nil
        }
        let over = ArtifactLimits.count(name) - limit
        if over > 0 {
            tell("이름이 \(over)자 길어요. \(limit)자까지 쓸 수 있어요")
            return nil
        }
        return name
    }

    /// 한 번 쓰고, 성공하면 `call`이 돌려준 일을 한 뒤 목록을 다시 읽는다.
    private func write(
        _ fallback: String,
        _ call: @MainActor (any ArtifactServing) async throws -> (@MainActor (ArtifactLibrary) -> Void)
    ) async -> Bool {
        guard let server = connectedServer else {
            tell(ArtifactLibraryText.offline)
            return false
        }
        let epoch = epoch
        do {
            let finish = try await call(server)
            guard epoch == self.epoch else { return false }
            finish(self)
            refreshLater()
            return true
        } catch {
            guard epoch == self.epoch else { return false }
            tell(ArtifactLibraryText.failure(error, fallback))
            // 다른 곳에서 이미 달라진 것이다.
            if ArtifactLibraryText.code(error) != nil { refreshLater() }
            return false
        }
    }

    // MARK: 만들기와 다시 쓰기

    func create(_ draft: ArtifactCreateDraft) async -> Bool {
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            tell("만들 내용을 적어 주세요")
            return false
        }
        guard let profile = draft.profile, let projectID = draft.projectID else {
            tell("직원과 게이트를 골라 주세요")
            return false
        }
        guard connectedServer != nil, let host else {
            tell(ArtifactLibraryText.offline)
            return false
        }
        let epoch = epoch
        let problem = await host.startArtifactTopic(projectID: projectID, profile: profile, text: text)
        guard epoch == self.epoch else { return false }
        if let problem {
            tell(problem)
            return false
        }
        // 거르기나 고르기가 남아 있으면 벨트의 '만드는 중'이 보이지 않는다.
        selection = nil
        Task { await self.clearFilters() }
        return true
    }

    func use(_ id: String, in target: ArtifactUseTarget) async -> Bool {
        guard let server = connectedServer, let host else {
            tell(ArtifactLibraryText.offline)
            return false
        }
        let epoch = epoch
        do {
            var source = opened.flatMap { detail in shownVersion.map { (artifact: detail.artifact, content: $0) } }
            if source?.artifact.id != id {
                let detail = try await server.artifact(id: id)
                source = (detail.artifact, detail.latest)
            }
            guard epoch == self.epoch, let source else { return false }
            guard !source.artifact.protected else {
                tell(ArtifactLibraryText.protected)
                return false
            }
            let attachment: PendingFile
            if let text = ArtifactAttachment.text(source.content, title: source.artifact.title) {
                attachment = text
            } else if source.content.kind == .file {
                let reply = try await file(id, version: source.content.version)
                attachment = ArtifactAttachment.original(reply.file, data: reply.data)
            } else {
                tell("이 앱에서 열 수 없는 결과물이에요. 앱을 업데이트해 주세요")
                return false
            }
            guard epoch == self.epoch else { return false }
            guard await host.attachArtifact(attachment, to: target) else {
                tell("대화 입력창에 붙이지 못했어요")
                return false
            }
            tell("대화 입력창에 붙였어요")
            return true
        } catch {
            guard epoch == self.epoch else { return false }
            tell(ArtifactLibraryText.failure(error, "내용을 불러오지 못했어요"))
            return false
        }
    }

    func retry(_ request: ArtifactRequest) async {
        guard connectedServer != nil, let host else { return tell(ArtifactLibraryText.offline) }
        if await !host.retryArtifactDelivery(request.deliveryID) { tell("다시 시도하지 못했어요") }
        await refresh()
    }

    func stopRevising() async {
        guard let working else { return }
        guard connectedServer != nil, let host else { return tell(ArtifactLibraryText.offline) }
        if await !host.stopArtifactReply(topicID: working.topicID, profile: working.profile) { tell("멈추지 못했어요") }
        await refresh()
        await reloadOpened()
    }

    func goToTopic(_ topicID: String) async {
        if await host?.leaveToTopic(topicID) != true { tell("대화를 열지 못했어요") }
    }

    fileprivate func tell(_ text: String) { notice = ArtifactNotice(text) }
}
