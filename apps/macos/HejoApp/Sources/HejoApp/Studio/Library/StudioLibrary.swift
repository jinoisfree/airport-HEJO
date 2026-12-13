import SwiftUI
import HejoCore

enum StudioSearch {
    enum Failure: Error { case unavailable }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    static func matches(_ prompt: String, tools: [String], skills: [String], packages: [StudioPackage]) -> [String] {
        let filler = Set(["새", "도구", "스킬", "만들기", "만들어", "줘", "주세요", "해", "연결", "tool", "skill"])
        let terms = words(prompt).filter { !filler.contains($0) }
        let aliases = ["web": "웹 검색 인터넷", "browser": "브라우저 웹페이지", "search": "검색",
                       "report": "보고 리포트", "daily": "일일 매일", "orders": "주문", "sales": "매출"]
        func match(_ label: String, _ name: String, _ metadata: [String]) -> String? {
            let tokens = words(([name] + metadata).joined(separator: " "))
            let fields = tokens + tokens.compactMap { aliases[$0] }.flatMap(words) + [words(name).joined()]
            let missing = terms.filter { term in
                !fields.contains { $0 == term || (term.count > 1 && $0.contains(term)) ||
                    ($0.count > 1 && term.hasPrefix($0) && term.dropFirst($0.count).allSatisfy { "을를이가은는".contains($0) }) }
            }
            guard missing.count < terms.count else { return nil }
            let difference = missing.isEmpty ? "" : " · 부분 일치, 확인 필요 \(missing.joined(separator: ", "))"
            return "\(label) \(name)\(difference)"
        }
        let builtins = tools.compactMap { match("내장 도구", $0, []) } + skills.compactMap { match("내장 스킬", $0, []) }
        return builtins + packages.compactMap { item in
            let source = item.kind == "tool" ? "HEJO-tools-private" : "HEJO-skills-private"
            return match(source, item.name, [item.description, item.service] + item.features + item.dependencies)
                .map { "\($0) · \(item.version)" }
        }
    }
}

extension AgentSettingsModel {
    func studioMatches(_ prompt: String) async throws -> [String] {
        guard let selected = profile, let client = await studioClient() else { throw StudioSearch.Failure.unavailable }
        let builtins = try await client.agentConfig(profile: selected)
        let packages = try await client.studioPackages()
        try Task.checkCancellation()
        guard selected == profile, builtins.profile == selected else { throw StudioSearch.Failure.unavailable }
        return StudioSearch.matches(prompt, tools: builtins.toolsets.map(\.name),
                                    skills: builtins.skills.map(\.name), packages: packages)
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

struct StudioLibraryView: View {
    @ObservedObject var model: AgentSettingsModel
    private struct Change: Identifiable {
        let profile, serverID: String
        let package: StudioPackage
        let action: StudioGrantAction
        let revision: Int
        let id = UUID()
    }
    @SettingsLocal private var query = ""
    @SettingsLocal private var serverID: String? = nil
    @SettingsLocal private var pending: Change? = nil
    @SettingsLocal private var packages: [StudioPackage] = []
    @SettingsLocal private var grants: StudioList<StudioGrant>? = nil
    @SettingsLocal private var message: String? = nil
    @SettingsLocal private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("선택한 에이전트에만 적용돼요. 계정 연결은 별도로 승인해 주세요.")
                    .foregroundStyle(.secondary)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("새로고침") { Task { await load() } }
            }
            if let message { Text(message).foregroundStyle(.secondary) }
            if let grants, let profile = model.profile, let serverID {
                TextField("공유 패키지 이름·기능·서비스 검색", text: $query)
                    .textFieldStyle(.roundedBorder)
                if packages.isEmpty { Text("등록된 공유 도구와 스킬이 없어요.") }
                ForEach(["tool", "skill"], id: \.self) { kind in
                    let items = packages.filter { item in
                        guard item.kind == kind else { return false }
                        let terms = [item.name, item.description, item.service] + item.features + item.dependencies
                        return query.isEmpty || terms.joined(separator: " ").localizedCaseInsensitiveContains(query)
                    }
                    if !items.isEmpty {
                        Text(kind == "tool" ? "도구 · HEJO-tools-private" : "스킬 · HEJO-skills-private").font(.headline)
                        ForEach(items, id: \.self) { item in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text("\(item.name) · \(item.version)").fontWeight(.medium)
                                    Text(item.description).foregroundStyle(.secondary)
                                    if !item.dependencies.isEmpty {
                                        Text("필요 항목  \(item.dependencies.joined(separator: ", "))").font(.caption)
                                    }
                                    if !item.service.isEmpty {
                                        Text("필요 권한  \(item.service) · \(item.scopes.joined(separator: ", "))").font(.caption)
                                    }
                                }
                                Spacer()
                                if let action = StudioGrantAction.action(for: item, grants: grants.items) {
                                    if action == .revoke { Text("적용됨").foregroundStyle(.secondary) }
                                    Button(action.title) {
                                        pending = Change(profile: profile, serverID: serverID, package: item, action: action, revision: grants.revision)
                                    }
                                }
                            }
                            Divider()
                        }
                    }
                }
            }
        }
        .disabled(busy)
        .task(id: model.profile) { await load() }
        .alert(item: $pending) { change in
            Alert(title: Text("\(change.action.title)할까요?"),
                  message: Text("\(change.profile) · \(change.package.kind) · \(change.package.name) \(change.package.version)"),
                  primaryButton: .default(Text(change.action.title)) { Task { await load(change) } },
                  secondaryButton: .cancel(Text("취소")))
        }
    }

    private func load(_ change: Change? = nil) async {
        guard !busy, let profile = model.profile, change == nil || change?.profile == profile else { return }
        busy = true
        defer { busy = false }
        message = nil
        do {
            guard let client = await model.studioClient(), profile == model.profile else { throw StudioSearch.Failure.unavailable }
            if let change {
                guard change.serverID == client.studioServerID else { throw StudioSearch.Failure.unavailable }
                let result = try await client.changeStudioGrant(profile: profile, package: change.package,
                    action: change.action.rawValue, revision: change.revision)
                if model.profile == profile { grants = result }
            } else {
                let catalog = try await client.studioPackages()
                let current = try await client.studioGrants(profile: profile)
                guard model.profile == profile, !Task.isCancelled else { return }
                serverID = client.studioServerID
                packages = catalog
                grants = current
            }
        } catch {
            grants = nil
            message = change == nil ? "공유 라이브러리를 불러올 수 없어요. 서버 연결과 지원 버전을 확인해 주세요."
                : "변경을 확인하지 못했어요. 새로고침으로 현재 상태를 확인해 주세요."
        }
    }
}
