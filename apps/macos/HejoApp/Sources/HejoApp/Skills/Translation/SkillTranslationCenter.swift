// 번역 요청을 모아 차례로 보내고 결과를 메모리에만 둔다(디스크·UserDefaults·로그에 남기지 않는다).
import Foundation
import SwiftUI

@MainActor
final class SkillTranslationCenter {
    static let shared = SkillTranslationCenter(translator: SkillDeviceTranslator())

    private let translator: any SkillTranslating
    private let entryLimit: Int
    private let characterLimit: Int
    private let batchSize: Int
    private let readinessLifetime: TimeInterval
    private let now: () -> Date

    private var cache: [String: (value: String, tick: UInt64)] = [:]
    private var tick: UInt64 = 0
    private(set) var cachedCharacters = 0
    /// 번역하지 못한 글. 같은 글을 화면에 나올 때마다 다시 보내지 않으려고 둔다.
    private var failed: Set<String> = []
    private var readiness: (ready: Bool, at: Date)?
    private var lastReady = false

    private var queue: [String] = []
    private var inflight: Set<String> = []
    private var waiters: [String: [(id: UInt64, continuation: CheckedContinuation<String?, Never>)]] = [:]
    private var nextWaiter: UInt64 = 0
    private var worker: Task<Void, Never>?

    init(translator: any SkillTranslating, entryLimit: Int = 800, characterLimit: Int = 400_000, batchSize: Int = 16,
         readinessLifetime: TimeInterval = 60, now: @escaping () -> Date = Date.init) {
        self.translator = translator
        self.entryLimit = max(1, entryLimit)
        self.characterLimit = max(1, characterLimit)
        self.batchSize = max(1, batchSize)
        self.readinessLifetime = readinessLifetime
        self.now = now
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

    /// 번역할 수 있는지. 결과는 잠깐 기억했다가 다시 확인한다(언어 자료를 나중에 넣을 수 있다).
    func isReady() async -> Bool {
        if let readiness, now().timeIntervalSince(readiness.at) < readinessLifetime { return readiness.ready }
        let ready = await translator.isReady()
        // 자료가 새로 생겼으면 앞서 못 한 글도 다시 해 본다.
        if ready, !lastReady { failed.removeAll() }
        lastReady = ready
        readiness = (ready, now())
        return ready
    }

    /// 한 글을 번역한다. 번역할 수 없거나 실패·취소면 `nil`(부르는 쪽은 원문을 보인다).
    func translate(_ text: String) async -> String? {
        let key = Self.key(text)
        guard SkillTranslatable.check(key) else { return nil }
        if let hit = cached(key) { return hit }
        if failed.contains(key) || Task.isCancelled { return nil }
        nextWaiter += 1
        let id = nextWaiter
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
                if Task.isCancelled { continuation.resume(returning: nil); return }
                waiters[key, default: []].append((id, continuation))
                if !inflight.contains(key), !queue.contains(key) { queue.append(key) }
                if worker == nil { worker = Task { [weak self] in await self?.drain() } }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.abandon(id, key) }
        }
    }

    /// 설명서 전체를 번역한 마크다운. 번역된 곳이 하나도 없거나 취소되면 `nil`.
    func translateDocument(_ plan: SkillDocumentPlan) async -> String? {
        let sources = plan.sources
        guard !sources.isEmpty, await isReady(), !Task.isCancelled else { return nil }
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

    /// 기다리던 화면이 사라졌다. 아직 보내지 않은 글이면 줄에서 뺀다.
    private func abandon(_ id: UInt64, _ key: String) {
        guard var list = waiters[key], let index = list.firstIndex(where: { $0.id == id }) else { return }
        let waiter = list.remove(at: index)
        waiters[key] = list.isEmpty ? nil : list
        if list.isEmpty, !inflight.contains(key) { queue.removeAll { $0 == key } }
        waiter.continuation.resume(returning: nil)
    }

    private func finish(_ key: String, _ value: String?) {
        for waiter in waiters.removeValue(forKey: key) ?? [] { waiter.continuation.resume(returning: value) }
    }

    private func drain() async {
        defer { worker = nil }
        while !queue.isEmpty {
            guard await isReady() else {
                let keys = queue
                queue = []
                keys.forEach { finish($0, nil) }
                return
            }
            var batch: [String] = []
            while batch.count < batchSize, !queue.isEmpty {
                let key = queue.removeFirst()
                if waiters[key]?.isEmpty == false { batch.append(key) }
            }
            guard !batch.isEmpty else { continue }
            inflight = Set(batch)
            let output = try? await translator.translate(batch)
            inflight = []
            guard let output, output.count == batch.count else {
                // 자료가 지워졌을 수 있으니 다음에는 다시 확인한다.
                readiness = nil
                batch.forEach { remember(failed: $0); finish($0, nil) }
                continue
            }
            for (key, raw) in zip(batch, output) {
                let value = Self.key(raw)
                if value.isEmpty || value == key {
                    remember(failed: key)
                    finish(key, nil)
                } else {
                    store(key, value)
                    finish(key, value)
                }
            }
        }
    }

    private func remember(failed key: String) {
        if failed.count >= 500 { failed.removeAll() }
        failed.insert(key)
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

/// 번역을 시도할 글인가: 영어 낱말이 있고 한글이 없다.
enum SkillTranslatable {
    static func check(_ text: String) -> Bool {
        var run = 0
        var hasWord = false
        for scalar in text.unicodeScalars {
            if (0xAC00...0xD7A3).contains(scalar.value) { return false }
            if scalar.isASCII, scalar.properties.isAlphabetic {
                run += 1
                if run >= 2 { hasWord = true }
            } else {
                run = 0
            }
        }
        return hasWord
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
