import SwiftUI
import HejoCore

enum StudioSearch {
    enum Failure: Error { case unavailable }
    static let incomplete = "원격 저장소 조회에 실패해 내장 항목과 등록된 패키지만 표시해요."

    static func unregistered(_ remote: [StudioPackage], registered: [StudioPackage]) -> [StudioPackage] {
        // 같은 이름·버전이라도 커밋이나 내용이 다르면 별개의 후보로 남긴다.
        var seen = Set(registered)
        return remote.filter { seen.insert($0).inserted }
    }

    static func combinedMatches(_ prompt: String, tools: [String], skills: [String],
                                packages: [StudioPackage], remote: [StudioPackage]?) throws -> [String] {
        let known = matches(prompt, tools: tools, skills: skills, packages: packages)
        guard let remote else {
            guard !known.isEmpty else { throw Failure.unavailable }
            return known + [incomplete]
        }
        let candidates = unregistered(remote, registered: packages)
        return known + matches(prompt, tools: [], skills: [], packages: candidates, registered: false)
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    static func matches(_ prompt: String, tools: [String], skills: [String], packages: [StudioPackage],
                        registered: Bool = true) -> [String] {
        let filler = Set(["새", "도구", "스킬", "만들기", "만들어", "줘", "주세요", "해", "연결", "tool", "skill"])
        let terms = words(prompt).filter { !filler.contains($0) }
        let aliases = ["web": "웹 검색 인터넷", "browser": "브라우저 웹페이지", "search": "검색",
                       "report": "보고 리포트", "daily": "일일 매일", "orders": "주문", "sales": "매출"]
        func match(_ label: String, _ name: String, _ metadata: [String]) -> String? {
            let tokens = words(([name] + metadata).joined(separator: " "))
            let fields = tokens + tokens.compactMap { aliases[$0] }.flatMap(words) + [words(name).joined()]
            let missing = terms.filter { term in
                if let last = term.last, "을를이가은는".contains(last), fields.contains(String(term.dropLast())) {
                    return false
                }
                return !fields.contains { $0 == term || (term.count > 1 && $0.contains(term)) }
            }
            guard missing.count < terms.count else { return nil }
            let difference = missing.isEmpty ? "" : " · 부분 일치, 확인 필요 \(missing.joined(separator: ", "))"
            return "\(label) \(name)\(difference)"
        }
        let builtins = tools.compactMap { match("내장 도구", $0, []) } + skills.compactMap { match("내장 스킬", $0, []) }
        return builtins + packages.compactMap { item in
            let source = StudioTargets.label(for: item.kind) ?? item.kind
            let suffix = registered ? "" : " · \(item.commit.prefix(12)) · 원격 미등록 · 부여 불가"
            return match(source, item.name, [item.description, item.service] + item.features + item.dependencies)
                .map { "\($0) · \(item.version)\(suffix)" }
        }
    }
}

extension AgentSettingsModel {
    func studioMatches(_ prompt: String, baseline: StudioDevelopmentBase?) async throws -> [String] {
        let token = selection
        guard let selected = profile, let client = await studioClient() else { throw StudioSearch.Failure.unavailable }
        let builtins = try await client.agentConfig(profile: selected)
        let packages = try await client.studioPackages()
        try Task.checkCancellation()
        guard token == selection, selected == profile, builtins.profile == selected else {
            throw StudioSearch.Failure.unavailable
        }
        let remote: [StudioPackage]?
        if let baseline { remote = baseline.packages }
        else { remote = try? await StudioPublisher.remoteCatalog() }
        guard await studioClient()?.studioServerID == client.studioServerID,
              token == selection, selected == profile else { throw StudioSearch.Failure.unavailable }
        try Task.checkCancellation()
        let matches = try StudioSearch.combinedMatches(prompt, tools: builtins.toolsets.map(\.name),
            skills: builtins.skills.map(\.name), packages: packages, remote: remote)
        guard !matches.isEmpty || baseline != nil else { throw StudioSearch.Failure.unavailable }
        return matches
    }
}

enum StudioGrantAction: String {
    case grant, revoke, update, rollback

    var title: String {
        switch self {
        case .grant: "부여"
        case .revoke: "해제"
        case .update: "업데이트"
        case .rollback: "이전 버전 복구"
        }
    }

    static func action(for item: StudioPackage, grants: [StudioGrant]) -> Self? {
        guard let current = grants.first(where: { $0.kind == item.kind && $0.name == item.name }) else { return .grant }
        if current.version == item.version { return .revoke }
        if current.previous == item.version { return .rollback }
        return item.version.compare(current.version, options: .numeric) == .orderedDescending ? .update : nil
    }
}

struct StudioLibraryState {
    struct Catalog {
        let profile, serverID: String
        let packages: [StudioPackage]
        let grants: StudioList<StudioGrant>
        var unregistered: [StudioPackage]? = nil
        let id = UUID()

        func change(for item: StudioPackage) -> Change? {
            guard packages.contains(item),
                  let action = StudioGrantAction.action(for: item, grants: grants.items) else { return nil }
            let current = grants.items.first { $0.kind == item.kind && $0.name == item.name }
            return Change(catalogID: id, package: item, action: action, profile: profile, previous: current?.version)
        }

        /// 게시 검증·등록을 마친 작업 결과를 그 작업의 수혜자에게 부여하는 변경.
        /// 이 목록이 수혜자의 것이고 패키지가 등록돼 있으며 부여·업데이트일 때만 만든다.
        /// 실제 변경은 기존 confirmStudioGrant(사용자 확인 뒤 이 Mac의 서명)로만 일어난다.
        func grantTarget(beneficiary: String, package: StudioPackage) -> Change? {
            guard profile == beneficiary, let change = change(for: package),
                  [.grant, .update].contains(change.action) else { return nil }
            return change
        }
    }

    struct Change: Identifiable {
        let catalogID: UUID
        let package: StudioPackage
        let action: StudioGrantAction
        let profile: String
        let previous: String?
        let id = UUID()

        var details: String {
            let target = action == .revoke ? "없음 (해제)" : package.version
            let permissions = ([package.service] + package.scopes).filter { !$0.isEmpty }
            return """
            프로필  \(profile)
            \(package.kind == "tool" ? "도구" : "스킬")  \(package.name)
            이전 버전  \(previous ?? "없음")
            대상 버전  \(target)
            패키지 필요 권한  \(permissions.isEmpty ? "없음" : permissions.joined(separator: " · "))
            계정 연결 권한은 변경되지 않아요.
            """
        }
    }

    private(set) var selection: UUID?
    private(set) var catalog: Catalog?
    private(set) var request: UUID?
    var pending: Change?
    var message: String?
    /// 이 Mac의 서명을 서버가 받지 않아 마지막 변경을 보내지 않은 까닭.
    private(set) var blocked: StudioEnrollment?

    mutating func begin(selection: UUID, profile: String, change: Change?) -> UUID? {
        if self.selection != selection {
            guard change == nil else { return nil }
            self = Self(selection: selection)
        }
        guard request == nil else { return nil }
        if let change {
            guard change.catalogID == catalog?.id, profile == change.profile else { return nil }
        }
        pending = nil
        message = nil
        blocked = nil
        request = UUID()
        return request
    }

    func isCurrent(_ id: UUID, selection: UUID) -> Bool {
        request == id && self.selection == selection
    }

    mutating func finish(_ id: UUID, catalog: Catalog?, message: String? = nil, blocked: StudioEnrollment? = nil) {
        guard request == id else { return }
        request = nil
        self.catalog = catalog
        self.message = message
        self.blocked = blocked
    }
}

struct StudioLibraryView: View {
    @ObservedObject var model: AgentSettingsModel
    /// 시트 안에 놓였을 때 그 시트를 닫는 동작. 시트가 떠 있는 동안에는 등록 화면이 열리지 않는다.
    var closeSheet: (() -> Void)?
    @SettingsLocal private var query = ""
    @SettingsLocal private var library = StudioLibraryState()
    @SettingsLocal private var openingDevices = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("선택한 에이전트에만 적용돼요. 계정 연결은 별도로 승인해 주세요.")
                    .foregroundStyle(.secondary)
                Spacer()
                if library.request != nil { ProgressView().controlSize(.small) }
                Button("원격 저장소 조회") { Task { await load(includeRemote: true) } }
                Button("새로고침") { Task { await load() } }
            }
            if let message = library.message { Text(message).foregroundStyle(.secondary) }
            if let blocked = library.blocked { StudioEnrollmentNotice(enrollment: blocked, open: openDevices) }
            if let catalog = library.catalog, catalog.profile == model.profile, library.selection == model.selection {
                TextField("공유 패키지 이름·기능·서비스 검색", text: $query)
                    .textFieldStyle(.roundedBorder)
                if catalog.packages.isEmpty { Text("등록된 공유 도구와 스킬이 없어요.") }
                if catalog.unregistered?.isEmpty == true { Text("원격 저장소에 미등록 패키지가 없어요.") }
                ForEach(["tool", "skill"], id: \.self) { kind in
                    let items = (catalog.packages + (catalog.unregistered ?? [])).filter { item in
                        guard item.kind == kind else { return false }
                        let terms = [item.name, item.description, item.service] + item.features + item.dependencies
                        return query.isEmpty || terms.joined(separator: " ").localizedCaseInsensitiveContains(query)
                    }
                    if !items.isEmpty {
                        Text(StudioTargets.label(for: kind) ?? kind).font(.headline)
                        ForEach(items, id: \.self) { item in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text("\(item.name) · \(item.version)").fontWeight(.medium)
                                    if !catalog.packages.contains(item) {
                                        Text("원격 미등록 · 부여 불가 · \(item.commit.prefix(12))").font(.caption)
                                    }
                                    Text(item.description).foregroundStyle(.secondary)
                                    if !item.dependencies.isEmpty {
                                        Text("필요 항목  \(item.dependencies.joined(separator: ", "))").font(.caption)
                                    }
                                    if !item.service.isEmpty {
                                        Text("필요 권한  \(item.service) · \(item.scopes.joined(separator: ", "))").font(.caption)
                                    }
                                }
                                Spacer()
                                if let change = catalog.change(for: item) {
                                    if change.action == .revoke { Text("적용됨").foregroundStyle(.secondary) }
                                    Button(change.action.title) {
                                        guard library.pending == nil, library.request == nil,
                                              library.catalog?.id == catalog.id, library.selection == model.selection else { return }
                                        library.pending = change
                                    }
                                }
                            }
                            Divider()
                        }
                    }
                }
            }
        }
        .disabled(library.request != nil)
        .task(id: model.selection) {
            guard !Task.isCancelled else { return }
            if model.profile == nil { library = StudioLibraryState() }
            else { await load() }
        }
        .onDisappear {
            library = StudioLibraryState()
            if openingDevices { model.openStudioDevices() }
        }
        .alert(item: $library.pending) { change in
            Alert(title: Text("\(change.action.title)할까요?"),
                  message: Text(verbatim: change.details),
                  primaryButton: .default(Text(change.action.title)) { Task { await load(change) } },
                  secondaryButton: .cancel(Text("취소")))
        }
    }

    private func openDevices() {
        guard let closeSheet else { return model.openStudioDevices() }
        openingDevices = true
        closeSheet()
    }

    private func load(_ change: StudioLibraryState.Change? = nil, includeRemote: Bool = false) async {
        guard !Task.isCancelled, let profile = model.profile,
              let id = library.begin(selection: model.selection, profile: profile, change: change) else { return }
        let isCurrent: @MainActor () -> Bool = {
            !Task.isCancelled && model.profile == profile && library.isCurrent(id, selection: model.selection)
        }
        do {
            if let change, let catalog = library.catalog {
                let result = try await model.confirmStudioGrant(profile: profile, serverID: catalog.serverID,
                    package: change.package, action: change.action.rawValue, revision: catalog.grants.revision,
                    isCurrent: isCurrent)
                guard isCurrent() else { return }
                library.finish(id, catalog: .init(profile: profile, serverID: catalog.serverID,
                    packages: catalog.packages, grants: result, unregistered: catalog.unregistered))
            } else {
                guard let client = await model.studioClient() else { throw StudioSearch.Failure.unavailable }
                guard isCurrent() else { return }
                let catalog = try await client.studioPackages()
                guard isCurrent() else { return }
                let current = try await client.studioGrants(profile: profile)
                guard isCurrent() else { return }
                var snapshot = StudioLibraryState.Catalog(profile: profile, serverID: client.studioServerID,
                    packages: catalog, grants: current)
                var message: String?
                if includeRemote {
                    do {
                        let remote = try await StudioPublisher.remoteCatalog()
                        snapshot.unregistered = StudioSearch.unregistered(remote, registered: catalog)
                    } catch StudioPublisher.Block.policy {
                        message = "소유자 정책에 대상 저장소가 지정되지 않아 원격 조회를 차단했어요. 등록된 패키지만 표시해요."
                    } catch {
                        message = "원격 저장소 조회에 실패해 등록된 패키지만 표시해요."
                    }
                }
                guard await model.studioClient()?.studioServerID == client.studioServerID else {
                    throw StudioSearch.Failure.unavailable
                }
                guard isCurrent() else { return }
                library.finish(id, catalog: snapshot, message: message)
            }
        } catch StudioConsentError.notEnrolled(let enrollment) {
            guard isCurrent() else { return }
            library.finish(id, catalog: library.catalog, blocked: enrollment)
        } catch {
            guard isCurrent() else { return }
            library.finish(id, catalog: nil, message: change == nil
                ? "공유 라이브러리를 불러올 수 없어요. 서버 연결과 지원 버전을 확인해 주세요."
                : "변경을 확인하지 못했어요. 새로고침으로 현재 상태를 확인해 주세요.")
        }
    }
}
