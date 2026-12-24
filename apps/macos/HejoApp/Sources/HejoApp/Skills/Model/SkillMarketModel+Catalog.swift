// 전체 목록의 이어 불러오기, 판 교체, 준비 중 다시 묻기(핸드오프 6.3절)와 만 줄이 넘는 목록 줄을 다루는 법.
import Foundation
import HejoCore

// MARK: 목록 줄

/// 줄의 설치 표시를 찾는 열쇠. 줄을 더할 때 한 번만 만든다.
struct SkillLineKey {
    let ledger: String
    /// 식별자 끝 이름과 스킬 이름(소문자).
    let names: [String]

    init(_ skill: HubSkill) {
        ledger = SkillLedger.key(identifier: skill.identifier, source: skill.source)
        names = [SkillLedger.tail(skill.identifier).lowercased(), skill.name.lowercased()]
    }
}

/// 목록 줄에서 직원·설치·AI 설명에 따라 바뀌는 부분 전부. 이 값이 같으면 줄을 다시 만들지 않는다.
struct SkillLineStatus: Equatable {
    var mark = SkillInstallMark.none
    var enabled: Bool?
    var locked = false
    var hasUpdate = false
    var toggling = false
    var note: SkillExplanation?
}

/// 줄의 표시를 다시 볼 까닭이 생겼는지 가리는 값.
struct SkillLineBasis: Equatable {
    let revision: Int
    let labelRevision: Int
    let language: SkillLanguage
    /// 장부에 이름이 없는 스킬은 열린 상세의 미리보기 이름으로 찾는다.
    let previewName: String?
}

/// 같은 식별자가 한 번만 든 스킬들과 그 화면 줄. 줄은 더할 때와 표시가 바뀐 때만 만든다.
struct SkillLines {
    private(set) var skills: [HubSkill] = []
    private(set) var items: [SkillItem] = []
    private var keys: [SkillLineKey] = []
    private var statuses: [SkillLineStatus] = []
    private var index: [String: Int] = [:]

    var count: Int { skills.count }
    func contains(_ identifier: String) -> Bool { index[identifier] != nil }
    func skill(_ identifier: String) -> HubSkill? { index[identifier].map { skills[$0] } }

    @MainActor mutating func append(_ more: [HubSkill], by model: SkillMarketModel) {
        for skill in more where index[skill.identifier] == nil {
            let key = SkillLineKey(skill)
            let status = model.lineStatus(skill, key)
            index[skill.identifier] = skills.count
            skills.append(skill)
            keys.append(key)
            statuses.append(status)
            items.append(model.makeItem(skill, status))
            model.madeLines += 1
        }
    }

    /// 표시가 달라진 줄만 다시 만든다. `all`이면(언어가 바뀜) 모두 만든다.
    @MainActor mutating func refresh(all: Bool, by model: SkillMarketModel) {
        for position in skills.indices {
            let status = model.lineStatus(skills[position], keys[position])
            guard all || status != statuses[position] else { continue }
            statuses[position] = status
            items[position] = model.makeItem(skills[position], status)
            model.madeLines += 1
        }
    }
}

// MARK: 전체 목록

/// 전체 목록을 부르는 조건.
struct SkillCatalogKey: Equatable {
    var groups: [[String]] = []
    var source: String?
}

/// 지금까지 불러온 전체 목록. 직원을 바꿔도 버리지 않는다.
struct SkillCatalogListing {
    enum Phase: Equatable {
        case idle, ready, preparing
        case failed(String)
        /// 플러그인이 예전 판이라 경로가 없다.
        case unsupported
    }

    /// `lines`를 찾은 조건.
    var key = SkillCatalogKey()
    var phase = Phase.idle
    var lines = SkillLines()
    var total = 0
    var next: String?
    var generatedAt: String?
    /// 첫 쪽을 읽거나 준비를 기다리는 조건. 다 읽으면 `nil`.
    var opening: SkillCatalogKey?
    var loadingMore = false
    /// 다음 쪽을 읽지 못한 이유. 불러온 줄은 그대로 있다.
    var moreFailure: String?
}

extension SkillMarketModel {
    static let catalogPageSize = 100
    /// 목록 판이 바뀌었을 때 한 번에 다시 읽는 줄 수의 한도.
    static let catalogRenewLimit = 1000
    static let preparingInterval = Duration.seconds(3)
    /// 3초마다 2분.
    static let preparingRetries = 40

    /// 지금 칸과 검색에 맞는 전체 목록의 조건. 분류 칸과 주소 찾기에서는 목록을 보이지 않아 `nil`이다.
    var wantedCatalog: SkillCatalogKey? {
        guard !search.isAddress else { return nil }
        switch state.browse.section {
        case .all: return SkillCatalogKey(groups: search.groups)
        case .source(let id): return SkillCatalogKey(groups: search.groups, source: id)
        case .category: return nil
        }
    }

    /// 화면을 떠났거나 `설치됨` 탭이면 준비 중인 목록을 다시 묻지 않는다.
    var catalogVisible: Bool { !away && state.tab == .browse }

    /// 바라는 목록이 아직 없으면 첫 쪽을 읽는다. 이미 있거나 읽는 중이면 아무것도 보내지 않는다.
    func openCatalogIfNeeded() {
        let listing = raw.catalog
        // 검색어 풀이의 답이 오면 그때의 묶음으로 읽는다.
        guard listing.phase != .unsupported, search.answered else { return }
        let key: SkillCatalogKey
        if let wanted = wantedCatalog {
            key = wanted
        } else {
            // 목록을 보이지 않는 칸이어도 왼쪽의 출처와 수를 위해 한 번은 읽는다.
            guard raw.catalogSources.isEmpty, listing.phase == .idle || listing.phase == .preparing else { return }
            key = SkillCatalogKey()
        }
        if listing.opening == key || (listing.opening == nil && listing.phase == .ready && listing.key == key) { return }
        openCatalog(key)
    }

    /// 직원의 목록을 읽었거나 둘러보기로 돌아왔을 때 전체 목록을 맞춘다. 둘러보기가 보이지 않으면 돌아올 때까지 미룬다.
    /// 화면을 열었거나 새로고침한 뒤 한 번만 판을 확인하고 실패를 다시 시도한다. 그 밖에는 아직 받지 못한 목록만 읽는다.
    func freshenCatalog() {
        guard catalogVisible else { return }
        guard catalogUnchecked else {
            if raw.catalog.phase == .idle || raw.catalog.phase == .preparing { openCatalogIfNeeded() }
            return
        }
        catalogUnchecked = false
        if raw.catalog.phase == .unsupported { raw.catalog.phase = .idle }
        checkCatalogVersion()
        openCatalogIfNeeded()
    }

    private func isLive(_ id: Int, _ epoch: Int) -> Bool { id == listingID && epoch == searchEpoch }

    /// 첫 쪽을 읽는다. 답이 올 때까지 앞의 줄은 그대로 보인다. 준비 중이면 3초마다 다시 묻는다.
    private func openCatalog(_ key: SkillCatalogKey) {
        guard let service else { return }
        listingID += 1
        let id = listingID
        let epoch = searchEpoch
        raw.catalog.opening = key
        raw.catalog.loadingMore = false
        raw.catalog.moreFailure = nil
        if case .failed = raw.catalog.phase { raw.catalog.phase = .idle }
        renderBrowse()
        spawn {
            var asked = 0
            while true {
                do {
                    let page = try await service.catalog(groups: key.groups, source: key.source, cursor: nil, limit: Self.catalogPageSize)
                    guard self.isLive(id, epoch) else { return }
                    switch page.state {
                    case .ready:
                        self.showPage(key, page, page.items)
                        return
                    case .unavailable:
                        self.showNoPage(key, .failed("전체 스킬 목록을 받지 못했어요"))
                        return
                    case .preparing:
                        guard asked < Self.preparingRetries else {
                            self.showNoPage(key, .failed("전체 스킬 목록을 아직 받고 있어요. 잠시 뒤에 다시 시도해 주세요"))
                            return
                        }
                        asked += 1
                        self.showNoPage(key, .preparing)
                        guard self.catalogVisible else { return }
                        self.raw.catalog.opening = key
                    }
                } catch {
                    guard self.isLive(id, epoch) else { return }
                    let missing = error as? SkillHubError == .catalogUnavailable
                    self.showNoPage(key, missing ? .unsupported : .failed("전체 스킬 목록을 읽지 못했어요. " + SkillServerText.korean(error)))
                    return
                }
                try? await self.sleep(Self.preparingInterval)
                guard self.isLive(id, epoch) else { return }
                guard self.catalogVisible else {
                    // 돌아오면 `openCatalogIfNeeded`가 다시 묻는다.
                    self.raw.catalog.opening = nil
                    return
                }
            }
        }
    }

    private func showPage(_ key: SkillCatalogKey, _ page: SkillCatalogPage, _ skills: [HubSkill]) {
        var listing = SkillCatalogListing(key: key, phase: .ready, total: page.total, next: page.next, generatedAt: page.generatedAt)
        listing.lines.append(skills, by: self)
        raw.catalog = listing
        raw.catalogSources = page.sources
        renderBrowse()
    }

    private func showNoPage(_ key: SkillCatalogKey, _ phase: SkillCatalogListing.Phase) {
        raw.catalog = SkillCatalogListing(key: key, phase: phase)
        renderBrowse()
    }

    /// 다른 조건의 줄을 치운다. 예전 플러그인이거나 준비 중이라는 사실은 남긴다.
    func clearCatalogLines() {
        let phase = raw.catalog.phase
        raw.catalog = SkillCatalogListing(phase: phase == .unsupported || phase == .preparing ? phase : .idle)
    }

    /// 검색어·칸이 바뀌거나 연결이 끊겨 떠 있던 요청의 답을 쓰지 않는다. 불러온 줄은 둔다.
    func dropCatalogRequests() {
        listingID += 1
        raw.catalog.opening = nil
        raw.catalog.loadingMore = false
    }

    // MARK: 다음 쪽

    func loadMore() {
        let listing = raw.catalog
        guard listing.phase == .ready, listing.opening == nil, !listing.loadingMore, listing.moreFailure == nil,
              !search.pending, listing.key == wantedCatalog, let cursor = listing.next else { return }
        readNext(cursor)
    }

    func retryCatalog() {
        let listing = raw.catalog
        guard listing.opening == nil, !listing.loadingMore else { return }
        if listing.phase == .ready, listing.moreFailure != nil, let cursor = listing.next { return readNext(cursor) }
        openCatalogIfNeeded()
    }

    private func readNext(_ cursor: String) {
        guard let service else { return }
        let key = raw.catalog.key
        let id = listingID
        let epoch = searchEpoch
        raw.catalog.loadingMore = true
        raw.catalog.moreFailure = nil
        renderBrowse()
        spawn {
            do {
                let page = try await service.catalog(groups: key.groups, source: key.source, cursor: cursor, limit: Self.catalogPageSize)
                guard self.isLive(id, epoch) else { return }
                guard page.state == .ready else { return self.failMore("전체 스킬 목록을 다시 받고 있어요. 잠시 뒤에 다시 시도해 주세요") }
                // 줄을 잠시 꺼내 두고 더한다(만드는 동안 모델이 `raw`를 읽는다).
                var lines = self.raw.catalog.lines
                self.raw.catalog.lines = SkillLines()
                lines.append(page.items, by: self)
                self.raw.catalog.lines = lines
                self.raw.catalog.total = page.total
                self.raw.catalog.next = page.next
                self.raw.catalog.loadingMore = false
                self.renderBrowse()
            } catch HejoError.invalidCursor {
                guard self.isLive(id, epoch) else { return }
                await self.renewCatalog(service, key, id, epoch)
            } catch {
                guard self.isLive(id, epoch) else { return }
                self.failMore("다음 스킬을 불러오지 못했어요. " + SkillServerText.korean(error))
            }
        }
    }

    private func failMore(_ reason: String) {
        raw.catalog.loadingMore = false
        raw.catalog.moreFailure = reason
        renderBrowse()
    }

    /// 목록 판이 바뀌었다. 보이는 줄을 그대로 둔 채 새 판을 불러온 줄 수만큼 읽어 한 번에 바꾼다.
    private func renewCatalog(_ service: any SkillHubService, _ key: SkillCatalogKey, _ id: Int, _ epoch: Int) async {
        let wanted = min(max(raw.catalog.lines.count, 1), Self.catalogRenewLimit)
        // 읽는 사이 판이 또 바뀔 수 있다. 몇 번만 처음부터 다시 읽는다.
        for _ in 0..<3 {
            do {
                var skills: [HubSkill] = []
                var cursor: String?
                while true {
                    let page = try await service.catalog(groups: key.groups, source: key.source, cursor: cursor,
                                                         limit: min(Self.catalogPageSize, wanted - skills.count))
                    guard isLive(id, epoch) else { return }
                    guard page.state == .ready else { return failMore("전체 스킬 목록을 다시 받고 있어요. 잠시 뒤에 다시 시도해 주세요") }
                    skills += page.items
                    cursor = page.next
                    if cursor == nil || page.items.isEmpty || skills.count >= wanted { return showPage(key, page, skills) }
                }
            } catch HejoError.invalidCursor {
                guard isLive(id, epoch) else { return }
            } catch {
                guard isLive(id, epoch) else { return }
                return failMore("새 스킬 목록을 불러오지 못했어요. " + SkillServerText.korean(error))
            }
        }
        failMore("스킬 목록이 바뀌는 중이에요. 잠시 뒤에 다시 시도해 주세요")
    }

    /// 화면을 다시 열었을 때 목록 판만 확인한다. 이 요청이 하루 지난 목록을 새로 받는 계기이고, 판이 그대로면 줄을 건드리지 않는다.
    func checkCatalogVersion() {
        let listing = raw.catalog
        guard let service, listing.phase == .ready, listing.opening == nil, !listing.loadingMore else { return }
        let id = listingID
        let epoch = searchEpoch
        spawn {
            guard let page = try? await service.catalog(groups: listing.key.groups, source: listing.key.source, cursor: nil, limit: 1),
                  self.isLive(id, epoch), page.state == .ready, page.generatedAt != self.raw.catalog.generatedAt,
                  self.raw.catalog.opening == nil, !self.raw.catalog.loadingMore else { return }
            self.raw.catalog.loadingMore = true
            self.raw.catalog.moreFailure = nil
            self.renderBrowse()
            await self.renewCatalog(service, listing.key, id, epoch)
        }
    }

    /// 목록 맨 아래에 보일 것.
    func catalogTail(searching: Bool) -> SkillListTail {
        guard wantedCatalog != nil else { return .none }
        let listing = raw.catalog
        switch listing.phase {
        case .preparing: return .preparing
        case .unsupported: return .unsupported
        case .failed(let reason): return .failed(reason)
        case .idle, .ready: break
        }
        // 검색 중의 첫 쪽은 `searching`이 알린다.
        if listing.opening != nil { return searching ? .none : .loading }
        guard listing.phase == .ready, listing.key == wantedCatalog else { return .none }
        if listing.loadingMore { return .loading }
        if let reason = listing.moreFailure { return .failed(reason) }
        return listing.next == nil ? .end : .none
    }
}
