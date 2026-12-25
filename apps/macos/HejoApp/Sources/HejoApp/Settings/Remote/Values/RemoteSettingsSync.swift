import Combine
import Foundation
import HejoCore

/// 서버가 바라는 값을 받아 적용하고 결과를 보고한다(계약 6절 **맥 앱 설정**).
/// 한 번에 하나만 처리하고, 처리하는 동안 온 신호는 모아 두었다가 이어서 한 번 더 처리한다.
@MainActor
final class RemoteSettingsSync {
    /// 처리할 까닭.
    private enum Need { case connected, requested, foreground, edited }

    /// 연결 하나와 그 서버의 주소. 처리하는 동안 바뀌면 남은 일을 멈춘다.
    private struct Link {
        let client: PluginClient
        let server: String
        var id: UUID { client.connectionID }
    }

    /// 서버마다 저장해 두는 것. 요청의 값은 담지 않는다.
    private struct Ledger: Codable {
        /// 마지막으로 본 번호. 적용하기 전에 저장한다.
        var seen = 0
        /// 아직 보내지 못한 결과.
        var results: [AppSettingsReport.Result] = []
        /// 마지막으로 처리한 화면 열기 요청.
        var handledOpen: String?
        /// 열었지만 아직 알리지 못한 요청.
        var opened: String?
    }

    static let ledgerPrefix = "hejo.remoteSettings.ledger."
    static let activeKey = "hejo.remoteSettings.activeAt"
    /// 앱이 앞으로 왔을 때의 보고 간격(초).
    static let foregroundGap: TimeInterval = 60
    /// 보고의 답에 새 번호가 이어질 때 한 번에 처리하는 횟수. 남은 것은 다음 신호에서 처리한다.
    static let maxRounds = 5
    /// 서버가 받는 결과의 수와 까닭의 길이.
    private static let maxResults = 100, maxReason = 200

    private let client: @MainActor () -> PluginClient?
    private let server: @MainActor () -> String?
    private let values: any RemoteValuing
    private let actions: any RemoteActing
    private let defaults: UserDefaults
    private let now: @MainActor () -> Date
    private let settle: @MainActor () async -> Void

    private var link: Link?
    private var needs: Set<Need> = []
    private var running = false
    private var settling = false
    /// 이 연결의 서버가 이 경로를 모른다.
    private var unsupported = false
    /// 이 연결에서 마지막으로 보고한 값.
    private var reported: [String: JSONValue]?
    private var foregroundReportedAt: Date?
    private var edits: AnyCancellable?

    /// `settle`은 사용자가 바꾼 값을 모으는 시간이다.
    init(
        client: @escaping @MainActor () -> PluginClient?, server: @escaping @MainActor () -> String?,
        values: any RemoteValuing, actions: any RemoteActing, defaults: UserDefaults = .standard,
        now: @escaping @MainActor () -> Date = { Date() },
        settle: @escaping @MainActor () async -> Void = { try? await Task.sleep(for: .milliseconds(1500)) }
    ) {
        self.client = client
        self.server = server
        self.values = values
        self.actions = actions
        self.defaults = defaults
        self.now = now
        self.settle = settle
        // 펫과 통화 설정은 `hejoSettingsDidChange`를 내지 않아, 모든 설정이 거치는 저장소의 알림을 듣는다. 어느 스레드에서든 온다.
        edits = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: defaults)
            .sink { @Sendable [weak self] _ in
                Task { @MainActor [weak self] in self?.defaultsChanged() }
            }
    }

    /// 서버에 연결됐거나(`true`) 끊겼다(`false`). 같은 값으로 여러 번 불릴 수 있다.
    func connectionChanged(connected: Bool) {
        guard connected, let client = client(), let server = server() else { link = nil; return }
        guard link?.id != client.connectionID else { return }
        link = Link(client: client, server: server)
        unsupported = false
        reported = nil
        start(.connected)
    }

    /// 연결된 서버의 이벤트.
    func handle(_ event: HejoEvent) {
        if case .topicUpdated(let data) = event, data.topic.appRequest { start(.requested) }
    }

    /// 앱이 앞으로 왔다.
    func appBecameActive() {
        let time = now()
        defaults.set(time.ISO8601Format(), forKey: Self.activeKey)
        guard link != nil, foregroundReportedAt.map({ time.timeIntervalSince($0) >= Self.foregroundGap }) ?? true else { return }
        foregroundReportedAt = time
        start(.foreground)
    }

    private func defaultsChanged() {
        guard link != nil, !settling else { return }
        settling = true
        Task { [weak self, settle] in
            await settle()
            self?.settling = false
            self?.start(.edited)
        }
    }

    // MARK: 처리

    private func start(_ need: Need) {
        needs.insert(need)
        guard !running else { return }
        running = true
        Task {
            while !needs.isEmpty {
                let batch = needs
                needs = []
                await process(batch)
            }
            running = false
        }
    }

    private func isCurrent(_ link: Link) -> Bool {
        self.link?.id == link.id && client()?.connectionID == link.id && server() == link.server
    }

    private func process(_ needs: Set<Need>) async {
        guard let link, isCurrent(link), !unsupported else { return }
        // 전환이나 업데이트가 실패하면 연결이 그대로라 다시 연결되는 때가 오지 않는다. 어떤 신호에서든 끝난 것이 있는지 본다.
        for result in actions.settled(server: link.server) { keep(result, for: link.server) }
        var due = needs.contains(.connected) || needs.contains(.foreground)
            || (needs.contains(.edited) && values.current() != reported)
        do {
            var answer = needs.isDisjoint(with: [.connected, .requested])
                ? nil : try await link.client.appSettings(deviceID: RemoteDevice.id(defaults: defaults))
            for _ in 0..<Self.maxRounds {
                if let answer, await take(answer, from: link) { due = true }
                let ledger = ledger(link.server)
                guard isCurrent(link), due || !ledger.results.isEmpty || ledger.opened != nil else { return }
                answer = try await report(ledger, to: link)
                due = false
            }
        } catch let error as HejoError where error.isUnsupportedByServer || error == .pluginNotEnabled {
            // 이 기능이 없는 옛 서버다.
            if self.link?.id == link.id { unsupported = true }
        } catch {
            // 보내지 못한 결과는 저장돼 있어 다음 신호나 다음 연결 때 보낸다.
        }
    }

    /// 새 번호의 값을 번호 순서로 적용하고 화면 열기 요청을 처리한다. 보고할 것이 생기면 `true`.
    private func take(_ answer: AppSettings, from link: Link) async -> Bool {
        var changed = false
        for (key, wanted) in answer.values.sorted(by: { $0.value.revision < $1.value.revision }) {
            guard isCurrent(link) else { return changed }
            guard wanted.revision > ledger(link.server).seen else { continue }
            // 적용하다 앱이 꺼져도 같은 요청을 다시 적용하지 않도록 먼저 저장한다.
            edit(link.server) { $0.seen = wanted.revision }
            changed = true
            let outcome = actions.keys.contains(key)
                ? await actions.run(key: key, value: wanted.value, revision: wanted.revision, server: link.server)
                : await values.apply(key: key, value: wanted.value)
            if let outcome {
                keep(.init(key: key, revision: wanted.revision, ok: outcome.ok, reason: outcome.reason), for: link.server)
            }
        }
        guard let open = answer.open, isCurrent(link), open.id != ledger(link.server).handledOpen,
              let deadline = Timestamp.date(from: open.expiresAt), now() < deadline else { return changed }
        edit(link.server) { $0.handledOpen = open.id }
        guard actions.open(screen: open.screen) else { return changed }
        edit(link.server) { $0.opened = open.id }
        return true
    }

    /// 지금 값과 밀린 결과를 보내고, 받아들여지면 보낸 것만 지운다.
    private func report(_ ledger: Ledger, to link: Link) async throws -> AppSettings {
        let current = values.current()
        let results = Array(ledger.results.prefix(Self.maxResults))
        let answer = try await link.client.reportAppSettings(AppSettingsReport(
            deviceID: RemoteDevice.id(defaults: defaults), activeAt: activeAt, seenRevision: ledger.seen,
            values: current, results: results, opened: ledger.opened))
        edit(link.server) { saved in
            saved.results.removeAll(where: results.contains)
            if saved.opened == ledger.opened { saved.opened = nil }
        }
        if self.link?.id == link.id { reported = current }
        return answer
    }

    /// 사용자가 앱을 마지막으로 앞에 둔 때. 아직 없으면 가장 오래된 시각이라 다른 맥보다 앞서지 않는다.
    private var activeAt: String {
        defaults.string(forKey: Self.activeKey) ?? Date(timeIntervalSince1970: 0).ISO8601Format()
    }

    // MARK: 저장

    private func ledger(_ server: String) -> Ledger {
        defaults.data(forKey: Self.ledgerPrefix + server).flatMap { try? JSONDecoder().decode(Ledger.self, from: $0) } ?? Ledger()
    }

    private func edit(_ server: String, _ change: (inout Ledger) -> Void) {
        var ledger = ledger(server)
        change(&ledger)
        defaults.set(try? JSONEncoder().encode(ledger), forKey: Self.ledgerPrefix + server)
    }

    /// 결과를 보관함에 넣는다. 같은 요청의 결과는 하나만 둔다.
    private func keep(_ result: AppSettingsReport.Result, for server: String) {
        var result = result
        result.reason = result.reason.map { String(String.UnicodeScalarView($0.unicodeScalars.prefix(Self.maxReason))) }
        edit(server) { ledger in
            ledger.results.removeAll { $0.key == result.key && $0.revision == result.revision }
            ledger.results.append(result)
        }
    }
}
