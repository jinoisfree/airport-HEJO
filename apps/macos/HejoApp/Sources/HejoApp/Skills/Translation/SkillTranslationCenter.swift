// 번역 요청을 모아 차례로 보내고 결과를 메모리에만 둔다(디스크·UserDefaults·로그에 남기지 않는다).
import Foundation
import Observation
import SwiftUI

/// 없던 언어 자료가 새로 생긴 횟수. 화면은 이 값이 바뀌면 보이는 글을 다시 요청한다.
@MainActor @Observable
final class SkillTranslationRevision {
    fileprivate(set) var value = 0
}

@MainActor
final class SkillTranslationCenter {
    static let shared = SkillTranslationCenter(translator: SkillDeviceTranslator())

    /// 언어마다 따로 두는 줄. 한 언어의 자료가 없거나 실패해도, 오래 걸려도 다른 언어는 계속된다.
    private final class Lane {
        /// 아직 보내지 않은 글과 마지막으로 요청받은 차례(클수록 최근).
        var queue: [String: UInt64] = [:]
        var inflight: Set<String> = []
        /// 번역하지 못한 글. 같은 글을 화면에 나올 때마다 다시 보내지 않으려고 둔다.
        var failed: Set<String> = []
        var checked: (availability: SkillTranslationAvailability, at: Date)?
        var lastKnown: SkillTranslationAvailability?
        var worker: Task<Void, Never>?

        /// 가장 최근에 요청받은 것부터 꺼낸다. 목록을 빠르게 넘기면 지금 보이는 줄이 먼저 번역되게 하려는 것이다.
        /// 한 묶음 안에서는 요청받은 차례를 지킨다.
        func takeNewest(_ count: Int) -> [String] {
            let batch = queue.sorted { $0.value > $1.value }.prefix(count).reversed().map(\.key)
            batch.forEach { queue[$0] = nil }
            return batch
        }

        func remember(failed key: String) {
            if failed.count >= 500 { failed.removeAll() }
            failed.insert(key)
        }
    }

    let revision = SkillTranslationRevision()

    private let translator: any SkillTranslating
    private let entryLimit: Int
    private let characterLimit: Int
    private let batchSize: Int
    private let readinessLifetime: TimeInterval
    private let now: () -> Date

    private var cache: [String: (value: String, tick: UInt64)] = [:]
    private var tick: UInt64 = 0
    private(set) var cachedCharacters = 0

    private let lanes: [SkillSourceLanguage: Lane]
    private var waiters: [String: [(id: UInt64, continuation: CheckedContinuation<String?, Never>)]] = [:]
    private var nextWaiter: UInt64 = 0

    init(translator: any SkillTranslating, entryLimit: Int = 800, characterLimit: Int = 400_000, batchSize: Int = 16,
         readinessLifetime: TimeInterval = 60, now: @escaping () -> Date = Date.init) {
        self.translator = translator
        self.entryLimit = max(1, entryLimit)
        self.characterLimit = max(1, characterLimit)
        self.batchSize = max(1, batchSize)
        self.readinessLifetime = readinessLifetime
        self.now = now
        lanes = Dictionary(uniqueKeysWithValues: SkillSourceLanguage.allCases.map { ($0, Lane()) })
    }

    var cachedCount: Int { cache.count }

    /// 이미 번역해 둔 글이면 바로 준다.
    func cached(_ text: String) -> String? {
        let key = Self.key(text)
        guard let hit = cache[key] else { return nil }
        tick += 1
        cache[key] = (hit.value, tick)
        return hit.value
    }

    /// 그 언어의 자료 상태. 결과는 잠깐 기억했다가 다시 확인한다(언어 자료를 나중에 넣을 수 있다).
    /// `fresh`면 기억한 것을 쓰지 않고 지금 확인한다.
    func availability(of language: SkillSourceLanguage, fresh: Bool = false) async -> SkillTranslationAvailability {
        let lane = lane(language)
        if !fresh, let checked = lane.checked, now().timeIntervalSince(checked.at) < readinessLifetime { return checked.availability }
        let availability = await translator.availability(of: language)
        if availability == .installed, let before = lane.lastKnown, before != .installed {
            // 자료가 새로 생겼으면 앞서 못 한 글도 다시 해 본다.
            lane.failed.removeAll()
            revision.value += 1
        }
        lane.lastKnown = availability
        lane.checked = (availability, now())
        return availability
    }

    /// 한 글을 번역한다. 번역할 수 없거나 실패·취소면 `nil`(부르는 쪽은 원문을 보인다).
    func translate(_ text: String) async -> String? {
        let key = Self.key(text)
        if let hit = cached(key) { return hit }
        guard let language = SkillSourceLanguage.of(key) else { return nil }
        let lane = lane(language)
        if lane.failed.contains(key) || Task.isCancelled { return nil }
        nextWaiter += 1
        let id = nextWaiter
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
                if Task.isCancelled { continuation.resume(returning: nil); return }
                waiters[key, default: []].append((id, continuation))
                if !lane.inflight.contains(key) { lane.queue[key] = id }
                if lane.worker == nil { lane.worker = Task { [weak self] in await self?.drain(language) } }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.abandon(id, key, language) }
        }
    }

    /// 설명서 전체를 번역한 마크다운. 번역된 곳이 하나도 없거나 취소되면 `nil`.
    /// 문단마다 언어를 따로 정하므로, 자료가 없는 언어의 문단만 원문으로 남는다.
    func translateDocument(_ plan: SkillDocumentPlan) async -> String? {
        let sources = plan.sources
        guard !sources.isEmpty, !Task.isCancelled else { return nil }
        let found = await Self.gather(self, sources)
        guard !Task.isCancelled else { return nil }
        let result = plan.markdown { found[$0] }
        return result.translated > 0 ? result.text : nil
    }

    /// 단위마다 요청을 내고 모은다. 부른 일이 취소되면 모두 함께 취소된다.
    private nonisolated static func gather(_ center: SkillTranslationCenter, _ sources: [String]) async -> [String: String] {
        await withTaskGroup(of: (String, String?).self, returning: [String: String].self) { group in
            for source in sources {
                group.addTask { (source, await center.translate(source)) }
            }
            var found: [String: String] = [:]
            for await (source, translated) in group {
                if let translated { found[source] = translated }
            }
            return found
        }
    }

    // MARK: 내부

    private static func key(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func lane(_ language: SkillSourceLanguage) -> Lane {
        guard let lane = lanes[language] else { preconditionFailure("모든 언어의 줄을 만들어 둔다") }
        return lane
    }

    /// 기다리던 화면이 사라졌다. 아직 보내지 않은 글이면 줄에서 뺀다.
    private func abandon(_ id: UInt64, _ key: String, _ language: SkillSourceLanguage) {
        guard var list = waiters[key], let index = list.firstIndex(where: { $0.id == id }) else { return }
        let waiter = list.remove(at: index)
        waiters[key] = list.isEmpty ? nil : list
        if list.isEmpty { lane(language).queue[key] = nil }
        waiter.continuation.resume(returning: nil)
    }

    private func finish(_ key: String, _ value: String?) {
        for waiter in waiters.removeValue(forKey: key) ?? [] { waiter.continuation.resume(returning: value) }
    }

    private func drain(_ language: SkillSourceLanguage) async {
        let lane = lane(language)
        defer { lane.worker = nil }
        while !lane.queue.isEmpty {
            guard await availability(of: language) == .installed else {
                let keys = lane.queue.keys
                lane.queue = [:]
                keys.forEach { finish($0, nil) }
                return
            }
            // 확인하는 동안 모두 취소됐을 수 있다.
            let batch = lane.takeNewest(batchSize)
            guard !batch.isEmpty else { continue }
            lane.inflight = Set(batch)
            let output = try? await translator.translate(batch, from: language)
            lane.inflight = []
            guard let output, output.count == batch.count else {
                // 자료가 지워졌을 수 있으니 다음에는 다시 확인한다.
                lane.checked = nil
                batch.forEach { lane.remember(failed: $0); finish($0, nil) }
                continue
            }
            for (key, raw) in zip(batch, output) {
                let value = Self.key(raw)
                if value.isEmpty || value == key {
                    lane.remember(failed: key)
                    finish(key, nil)
                } else {
                    store(key, value)
                    finish(key, value)
                }
            }
        }
    }

    private func store(_ key: String, _ value: String) {
        let cost = key.count + value.count
        guard cost <= characterLimit else { return }
        if let old = cache[key] { cachedCharacters -= key.count + old.value.count }
        tick += 1
        cache[key] = (value, tick)
        cachedCharacters += cost
        while cache.count > entryLimit || cachedCharacters > characterLimit {
            guard let oldest = cache.min(by: { $0.value.tick < $1.value.tick }) else { break }
            cache[oldest.key] = nil
            cachedCharacters -= oldest.key.count + oldest.value.value.count
        }
    }
}

private struct SkillTranslationCenterKey: EnvironmentKey {
    static let defaultValue: SkillTranslationCenter? = nil
}

extension EnvironmentValues {
    /// 시험·미리보기가 가짜 번역기를 넣는 자리. 비어 있으면 `SkillTranslationCenter.shared`.
    var skillTranslationCenter: SkillTranslationCenter? {
        get { self[SkillTranslationCenterKey.self] }
        set { self[SkillTranslationCenterKey.self] = newValue }
    }
}
