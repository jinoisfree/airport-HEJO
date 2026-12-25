import Foundation
import HejoCore

/// 이 맥에서만 하는 실행(서버 추가·전환·빼기, 로그아웃, 업데이트 설치)과 설정 화면 열기.
/// 연결이 끊기는 실행은 기록을 남긴 뒤 `run`이 돌아간 다음 차례에 시작하고, 요청한 서버에 다시 연결되면 결과를 낸다.
@MainActor
final class RemoteSettingActions: RemoteActing {
    /// 결과를 기다리는 실행 하나. 새 서버 주소·계정·비밀은 두지 않는다.
    private struct Record: Codable {
        struct ID: Codable, Hashable {
            var key: String
            var revision: Int
            /// 요청을 보낸 서버. 여기에 다시 연결됐을 때만 결과를 낸다.
            var server: String
        }
        var id: ID
        var at: Date
        /// 업데이트를 시작할 때의 빌드 번호.
        var build: String?
        /// 실행이 끝난 뒤의 성공 여부. 끝나기 전에는 `nil`이다.
        var ok: Bool?
    }

    static let recordsKey = "hejo.remoteSettings.actions"
    /// 서버가 결과를 기다리는 시간(계약 `HEAD_SETTING_CARD_HOURS`).
    static let keep: TimeInterval = 24 * 60 * 60

    private let context: SettingsContext
    private let openScreen: @MainActor (SettingsAnchor) -> Void
    private let defaults: UserDefaults
    private let now: () -> Date
    /// 이 앱 실행에서 시작한 것과 그 가운데 아직 도는 것.
    private var started: Set<Record.ID> = []
    private var running: Set<Record.ID> = []
    /// 서버 전환과 로그아웃은 겹치지 않게 차례로 한다.
    private var connectionWork: Task<Void, Never>?

    init(
        context: SettingsContext, openScreen: @escaping @MainActor (SettingsAnchor) -> Void,
        defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init
    ) {
        self.context = context
        self.openScreen = openScreen
        self.defaults = defaults
        self.now = now
    }

    let keys: Set<String> = ["app.server_add", "app.server_switch", "app.server_remove", "app.logout", "app.update"]

    private var connection: ConnectionSettingsModel { context.connection }

    func run(key: String, value: JSONValue, revision: Int, server: String) async -> RemoteOutcome? {
        // 연결 화면에서 바꾼 주소는 설정 모델이 모르므로 먼저 다시 읽는다.
        connection.reload()
        let id = Record.ID(key: key, revision: revision, server: Self.normalized(server) ?? server)
        switch key {
        case "app.server_add": return add(value)
        case "app.server_remove": return await remove(value)
        case "app.server_switch": return switchServer(value, id: id)
        case "app.logout" where value == .bool(true): return logout(id)
        case "app.update" where value == .bool(true): return await update(id)
        default: return .failed("이 앱에서 할 수 없는 일이에요.")
        }
    }

    func open(screen: String) -> Bool {
        guard let anchor = SettingsAnchor(rawValue: screen) else { return false }
        openScreen(anchor)
        return true
    }

    // MARK: 바로 결과를 아는 실행

    private func add(_ value: JSONValue) -> RemoteOutcome {
        do {
            try connection.addServer(value.stringValue ?? "")
            return .done
        } catch {
            return .failed(HejoErrorText.describe(error))
        }
    }

    /// 목록에 없으면 이미 뺀 것이다. 지금 쓰는 서버는 빼면 연결이 끊기므로 먼저 바꾸게 한다.
    private func remove(_ value: JSONValue) async -> RemoteOutcome {
        let address: String
        do { address = try Self.parse(value) } catch { return .failed(HejoErrorText.describe(error)) }
        guard listed(address) else { return .done }
        if address == connection.activeAddress, address != ConnectionTarget.default.baseURL.absoluteString {
            return .failed("지금 쓰는 서버는 뺄 수 없어요. 먼저 다른 서버로 바꿔 주세요.")
        }
        await connection.removeServer(address)
        return listed(address) ? .failed(connection.message ?? "서버를 목록에서 빼지 못했어요.") : .done
    }

    private func listed(_ address: String) -> Bool { connection.servers.contains { $0.address == address } }

    // MARK: 연결이 끊기는 실행

    /// 목록에 없는 주소는 화면에서처럼 먼저 목록에 더한 뒤 바꾼다.
    private func switchServer(_ value: JSONValue, id: Record.ID) -> RemoteOutcome? {
        let address: String
        do { address = try Self.parse(value) } catch { return .failed(HejoErrorText.describe(error)) }
        guard address != connection.activeAddress else { return .done }
        guard isCurrent(id.server) else { return Self.serverChanged }
        do { try connection.addServer(address) } catch { return .failed(HejoErrorText.describe(error)) }
        begin(id)
        changeConnection(id) { connection in
            await connection.switchTo(address)
            return connection.activeAddress != id.server
        }
        return nil
    }

    private func logout(_ id: Record.ID) -> RemoteOutcome? {
        guard isCurrent(id.server) else { return Self.serverChanged }
        begin(id)
        changeConnection(id) { connection in
            await connection.logout()
            // 화면 함수는 결과를 이 안내로만 알린다.
            return connection.message == "로그아웃했어요."
        }
        return nil
    }

    /// 앞의 전환·로그아웃이 끝난 뒤에도 요청한 서버를 쓰고 있을 때만 한다.
    private func changeConnection(_ id: Record.ID, _ work: @escaping @MainActor (ConnectionSettingsModel) async -> Bool) {
        let previous = connectionWork
        connectionWork = Task {
            await previous?.value
            connection.reload()
            let ok = isCurrent(id.server) ? await work(connection) : false
            finish(id, ok: ok)
        }
    }

    private func update(_ id: Record.ID) async -> RemoteOutcome? {
        guard let updater = context.updater, updater.state != .developmentBuild else {
            return .failed("이 앱은 앱 안에서 업데이트할 수 없어요.")
        }
        if case .cannotReplace = updater.state { return .failed("앱이 있는 위치에서는 자동으로 교체할 수 없어요.") }
        if updater.state.release == nil {
            // 업데이터로 확인하면 자동 업데이트가 바로 설치할 수 있어, 기록하기 전에는 서버에 묻기만 한다.
            guard let source = updater.source() else { return .failed("서버에 연결되어 있지 않아요.") }
            do {
                guard let release = try await source.release(), UpdateVersioning.isNewer(release, than: updater.app) else {
                    return .failed("새 버전이 없어요.")
                }
            } catch {
                return .failed("업데이트를 확인하지 못했어요.")
            }
            connection.reload()
        }
        guard isCurrent(id.server) else { return Self.serverChanged }
        begin(id, build: updater.app.build)
        Task {
            await updater.waitUntilIdle()
            if !updater.state.canUpdateNow {
                updater.checkNow()
                await updater.waitUntilIdle()
            }
            updater.updateNow()
            await updater.waitUntilIdle()
            running.remove(id)
        }
        return nil
    }

    private static let serverChanged = RemoteOutcome.failed("그 사이 서버가 바뀌어 하지 않았어요.")

    private func isCurrent(_ server: String) -> Bool { connection.activeAddress == server }

    // MARK: 기록과 결과

    private func begin(_ id: Record.ID, build: String? = nil) {
        started.insert(id)
        running.insert(id)
        let others = records().filter { $0.id.key != id.key || $0.id.server != id.server }
        save(others + [Record(id: id, at: now(), build: build)])
    }

    private func finish(_ id: Record.ID, ok: Bool) {
        running.remove(id)
        save(records().map { record in
            var record = record
            if record.id == id, record.ok == nil { record.ok = ok }
            return record
        })
    }

    func settled(server: String) -> [AppSettingsReport.Result] {
        let saved = records()
        guard !saved.isEmpty else { return [] }
        connection.reload()
        guard let server = Self.normalized(server), isCurrent(server) else { return [] }
        var results: [AppSettingsReport.Result] = []
        var rest: [Record] = []
        var moved = false
        for var record in saved {
            if record.id.server != server {
                // 다른 서버에 연결됐으면 전환은 된 것이다. 결과는 옛 서버에 다시 연결됐을 때 낸다.
                if record.id.key == "app.server_switch", record.ok == nil {
                    record.ok = true
                    moved = true
                }
                rest.append(record)
            } else if !running.contains(record.id), let ok = outcome(of: record) {
                results.append(.init(
                    key: record.id.key, revision: record.id.revision, ok: ok, reason: ok ? nil : Self.failure(record.id.key)))
            } else {
                rest.append(record)
            }
        }
        // 바뀐 것이 없으면 쓰지 않는다. 쓰면 설정이 바뀐 알림이 나가 동기화가 다시 돈다.
        if moved || !results.isEmpty { save(rest) }
        return results
    }

    /// 아직 모르면 `nil`. 끝내기 전에 앱이 꺼진 실행은 실패다.
    private func outcome(of record: Record) -> Bool? {
        guard record.id.key == "app.update" else { return record.ok ?? false }
        let build = context.updater.flatMap { UpdateVersioning.buildNumber($0.app.build) } ?? 0
        if build > record.build.flatMap(UpdateVersioning.buildNumber) ?? 0 { return true }
        guard started.contains(record.id), let state = context.updater?.state else { return false }
        switch state {
        case .failed, .cannotReplace, .upToDate: return false
        default: return nil
        }
    }

    private static func failure(_ key: String) -> String {
        switch key {
        case "app.server_switch": "서버를 바꾸지 못했어요. 결과물에서 고치던 글이 있으면 저장한 뒤 다시 해 주세요."
        case "app.logout": "로그아웃을 끝내지 못했어요."
        default: "업데이트하지 못했어요. 이전 버전을 그대로 쓰고 있어요."
        }
    }

    private func records() -> [Record] {
        guard let data = defaults.data(forKey: Self.recordsKey) else { return [] }
        let saved = (try? JSONDecoder().decode([Record].self, from: data)) ?? []
        return saved.filter { now().timeIntervalSince($0.at) < Self.keep }
    }

    private func save(_ records: [Record]) {
        guard !records.isEmpty else { return defaults.removeObject(forKey: Self.recordsKey) }
        defaults.set(try? JSONEncoder().encode(records), forKey: Self.recordsKey)
    }

    private static func parse(_ value: JSONValue) throws -> String {
        try ConnectionTarget(parsing: value.stringValue ?? "").baseURL.absoluteString
    }

    private static func normalized(_ server: String) -> String? { try? parse(.string(server)) }
}
