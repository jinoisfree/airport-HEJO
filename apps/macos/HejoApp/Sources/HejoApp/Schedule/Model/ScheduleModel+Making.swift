// 만들고 고치는 순서: 멈춘 채 만들기 → 나머지 칸 → 대화 연결 → 켜기 → (직원을 바꿨으면) 옛 예약 지우기.
// 어느 단계에서 실패해도 한 일을 `ScheduleMaking`에 남겨, 다시 저장하면 같은 예약으로 이어 간다.
import Foundation
import HejoCore

/// 만드는 중이거나 고치는 중인 예약 하나.
@MainActor
final class ScheduleMaking {
    private(set) var profile = ""
    /// 멈춘 이유에 적는 한 번 쓰는 번호. 답을 받지 못했을 때 목록에서 이것으로 찾는다.
    private(set) var reason = ScheduleMaking.newReason()
    /// 만들기를 보냈는데 됐는지 모른다.
    var requested = false
    var job: ScheduleJob?
    /// Hermes에 들어 있는 칸.
    var stored: ScheduleChanges = [:]
    /// 연결된 대화. 지워진 대화면 빈 글자다.
    var topicID: String?
    /// 전용 설정을 보냈지만 답을 받지 못하면 nil. 다음 저장 때 사용자가 고른 값을 다시 명시한다.
    var choiceOnly: Bool? = false
    /// 연결 정보도 고쳐야 한다.
    var needsLink = false
    /// 연결 기록이 이미 있다. 예약을 고치면 이름을 함께 맞춘다.
    var isLinked = false
    var isOn = false
    /// 원래 있던 예약을 고친다.
    private(set) var existing = false
    /// 다 되면 지울 예약(직원을 바꾸기 전의 것).
    var replaces: [ScheduleID] = []
    /// 프로젝트마다 새로 만든 대화와, 답을 받지 못한 만들기.
    var topics: [String: String] = [:]
    var askedTopics: [String: (title: String, known: Set<String>)] = [:]

    init() {}

    init(_ job: ScheduleJob, link: ScheduleLink?) {
        profile = job.profile
        self.job = job
        stored = ScheduleFields.all(ScheduleFields.draft(of: job, link: link))
        topicID = link?.destination == .lost ? "" : link?.topicID
        choiceOnly = link?.choiceOnly == true
        isLinked = link != nil
        isOn = job.enabled
        existing = true
    }

    /// 만들다 멈춘 예약이 남아 있다.
    var canContinue: Bool { !existing && job != nil }

    /// 예약은 직원끼리 옮길 수 없다. 새 직원에게 처음부터 만들고 앞의 것은 마지막에 지운다.
    func move(to profile: String) {
        if let job { replaces.append(ScheduleID(job)) }
        self.profile = profile
        restart()
    }

    /// 만든 예약이 사라졌거나 다른 직원에게 만든다.
    func restart() {
        reason = Self.newReason()
        requested = false
        job = nil
        stored = [:]
        topicID = nil
        choiceOnly = false
        needsLink = false
        isLinked = false
        isOn = false
        existing = false
    }

    private static func newReason() -> String { "HEJO app:\(UUID().uuidString.lowercased())" }
}

extension ScheduleModel {
    /// `fields`대로 된 예약 하나를 돌려준다. 같은 `making`으로 다시 부르면 남은 단계만 한다.
    func build(
        _ making: ScheduleMaking, profile: String, fields: ScheduleChanges, destination: ScheduleDraft.Destination, choiceOnly: Bool, paused: Bool
    ) async throws -> ScheduleJob {
        if making.profile != profile { making.move(to: profile) }
        let fields = making.existing ? fields : ScheduleFields.withoutOrigin(fields)
        do {
            var job = try await created(making, fields)
            for changes in ScheduleFields.requests(from: making.stored, to: fields) {
                job = try await stay(await online().update(profile: profile, jobID: job.id, changes: changes))
                making.stored.merge(changes) { $1 }
                if changes[.pinned] != nil {
                    // 고정하면 Hermes가 지금 제공자와 모델을 적는다.
                    making.stored[.model] = job.model.map(JSONValue.string) ?? .null
                    making.stored[.provider] = job.provider.map(JSONValue.string) ?? .null
                }
                if making.isLinked { making.needsLink = true }
                keep(job, making)
            }
            try await connect(making, job, name: fields[.name], to: destination, choiceOnly: choiceOnly)
            if making.isOn == paused {
                job = try await changeActivation(profile, job.id, on: !paused)
                making.isOn = !paused
                keep(job, making)
            }
            try await dropReplaced(making)
            return job
        } catch ScheduleError.jobGone where !making.existing {
            // 만들던 예약을 다른 곳에서 지웠다. 다시 저장하면 새로 만든다.
            making.restart()
            throw ScheduleNotice("만들던 예약이 지워졌어요. 다시 저장하면 새로 만들어요.")
        }
    }

    private func keep(_ job: ScheduleJob, _ making: ScheduleMaking) {
        making.job = job
        adopt(job)
    }

    // MARK: 멈춘 채 만들기

    private func created(_ making: ScheduleMaking, _ fields: ScheduleChanges) async throws -> ScheduleJob {
        if let job = making.job { return job }
        // 앞의 요청이 됐는지 모르면 먼저 찾아본다. 다시 만드는 것은 사용자가 다시 저장할 때뿐이다.
        if making.requested, let job = try await findMade(making) { return job }
        making.requested = true
        making.stored = ScheduleFields.stored(afterCreating: fields)
        do {
            let job = try await stay(await online().create(
                profile: making.profile, fields: ScheduleFields.creation(fields), pausedReason: making.reason))
            keep(job, making)
            return job
        } catch is CancellationError {
            throw CancellationError()
        } catch where error is ScheduleNotice || ScheduleErrorText.isRefusal(error) {
            making.requested = false
            throw error
        } catch {
            // 저장은 됐지만 등록을 확인하지 못했거나(424) 답을 받지 못했다.
            guard let job = try? await findMade(making) else { throw ScheduleNotice.unconfirmed }
            return job
        }
    }

    private func findMade(_ making: ScheduleMaking) async throws -> ScheduleJob? {
        guard let job = try await reread(making.profile).first(where: { $0.pausedReason == making.reason }) else { return nil }
        making.job = job
        return job
    }

    // MARK: 대화 연결

    private func connect(
        _ making: ScheduleMaking, _ job: ScheduleJob, name: JSONValue?, to destination: ScheduleDraft.Destination, choiceOnly: Bool
    ) async throws {
        guard case .string(let name)? = name else { return }
        let topic: String? = switch destination {
        case .none: nil
        case .topic(let id): id
        case .newTopic(let project): try await madeTopic(making, in: project, title: name)
        }
        guard topic != making.topicID || choiceOnly != making.choiceOnly || making.needsLink else { return }
        let changes = ScheduleLinkChanges(
            name: name, topicID: topic == making.topicID ? nil : .some(topic),
            choiceOnly: choiceOnly == making.choiceOnly ? nil : choiceOnly)
        // 답이 끊긴 뒤 값을 원래대로 바꾸어도 이전 요청이 그대로 남지 않게 한다.
        if changes.topicID != nil { making.topicID = "" }
        if changes.choiceOnly != nil { making.choiceOnly = nil }
        try await putLink(making.profile, job.id, changes)
        if choiceOnly || changes.choiceOnly != nil {
            let saved = raw.links[ScheduleID(job)]
            guard saved?.choiceOnly == choiceOnly, saved?.topicID == topic else {
                throw ScheduleNotice("고르기 카드 설정을 확인하지 못했어요. 예약을 다시 열어 확인해 주세요.")
            }
        }
        making.topicID = topic
        making.choiceOnly = choiceOnly
        making.isLinked = true
        making.needsLink = false
    }

    /// 새 대화는 한 번만 만든다. 답을 받지 못했으면 그 뒤에 생긴 같은 제목의 대화를 찾는다.
    private func madeTopic(_ making: ScheduleMaking, in project: String, title: String) async throws -> String {
        if let id = making.topics[project] { return id }
        func found() async throws -> String? {
            guard let asked = making.askedTopics[project] else { return nil }
            return try await stay(await host.topics())
                .first { $0.projectID == project && $0.title == asked.title && !asked.known.contains($0.id) }?.id
        }
        var id = try await found()
        if id == nil {
            let known = Set(try await stay(await host.topics()).map(\.id))
            making.askedTopics[project] = (title, known)
            do {
                id = try await stay(await host.makeTopic(project, title))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if ScheduleErrorText.isRefusal(error) {
                    making.askedTopics[project] = nil
                    throw error
                }
                id = try await found()
                if id == nil { throw error }
            }
        }
        making.topics[project] = id
        raw.topicsRead = false
        return id ?? ""
    }

    // MARK: 옛 예약 지우기

    private func dropReplaced(_ making: ScheduleMaking) async throws {
        while case .job(let profile, let jobID)? = making.replaces.first {
            do {
                try await delete(profile, jobID)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw ScheduleNotice("새 예약은 만들었지만 앞의 예약을 지우지 못했어요. 다시 저장하면 이어서 지워요. \(ScheduleErrorText.korean(error))")
            }
            making.replaces.removeFirst()
        }
    }
}
