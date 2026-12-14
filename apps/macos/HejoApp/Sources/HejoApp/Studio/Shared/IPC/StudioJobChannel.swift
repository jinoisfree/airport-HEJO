import Foundation

/// 앱과 작업 VM 소유 헬퍼 사이의 표준 입출력 통로(4바이트 길이 + JSON).
/// 앱 → 헬퍼: start(한 번), resolved, stop. 헬퍼 → 앱: ready, resolve, observed, exported, ended.
/// 앱이 사라져 입력이 닫히면 헬퍼는 VM과 소켓을 모두 정리하고 끝난다.
package struct StudioJobMessage: Codable, Sendable, Equatable {
    package enum Kind: String, Codable, Sendable {
        case start, resolved, stop
        case ready, resolve, observed, exported, ended
    }

    package var kind: Kind
    package var job: String?
    package var generation: String?
    package var assignments: [String: String]?
    package var seq: Int?
    package var caller: StudioToolCaller?
    package var assignment: String?
    package var line: String?
    package var sha256: String?
    package var content: String?
    package var reason: String?

    package init(kind: Kind) { self.kind = kind }

    package static func start(job: String, generation: String, assignments: [String: String]) -> Self {
        var message = Self(kind: .start)
        message.job = job
        message.generation = generation
        message.assignments = assignments
        return message
    }

    package static func resolved(seq: Int, assignment: String?) -> Self {
        var message = Self(kind: .resolved)
        message.seq = seq
        message.assignment = assignment
        return message
    }

    package static func resolve(seq: Int, caller: StudioToolCaller) -> Self {
        var message = Self(kind: .resolve)
        message.seq = seq
        message.caller = caller
        return message
    }

    package static func observed(_ line: String) -> Self {
        var message = Self(kind: .observed)
        message.line = line
        return message
    }

    package static func exported(assignment: String, sha256: String, content: String) -> Self {
        var message = Self(kind: .exported)
        message.assignment = assignment
        message.sha256 = sha256
        message.content = content
        return message
    }

    package static func ended(_ reason: String) -> Self {
        var message = Self(kind: .ended)
        message.reason = reason
        return message
    }

    /// 배정 ID → 배정 파일. 1–16개, 경로 중복(대소문자 무시)·겹침(한 경로가 다른 경로의 상위)을 거절한다.
    package static func validAssignments(_ assignments: [String: String]) -> Bool {
        guard (1...16).contains(assignments.count),
              assignments.allSatisfy({ StudioJobSocket.isIdentifier($0.key) && StudioGuestCall.isPath($0.value) })
        else { return false }
        let paths = assignments.values.map { $0.lowercased() }
        for (index, path) in paths.enumerated() {
            for other in paths[(index + 1)...] where
                path == other || path.hasPrefix(other + "/") || other.hasPrefix(path + "/") { return false }
        }
        return true
    }

    package var isValid: Bool {
        func only(_ fields: Set<String>) -> Bool {
            let present: [(String, Bool)] = [
                ("job", job != nil), ("generation", generation != nil), ("assignments", assignments != nil),
                ("seq", seq != nil), ("caller", caller != nil), ("assignment", assignment != nil),
                ("line", line != nil), ("sha256", sha256 != nil), ("content", content != nil), ("reason", reason != nil),
            ]
            return present.allSatisfy { fields.contains($0.0) || !$0.1 }
        }
        switch kind {
        case .start:
            guard only(["job", "generation", "assignments"]), let job, let generation, let assignments else { return false }
            return StudioJobSocket.isIdentifier(job) && StudioJobSocket.isIdentifier(generation) &&
                Self.validAssignments(assignments)
        case .resolved:
            guard only(["seq", "assignment"]), seq != nil else { return false }
            return assignment.map(StudioJobSocket.isIdentifier) ?? true
        case .stop, .ready:
            return only([])
        case .resolve:
            guard only(["seq", "caller"]), seq != nil, let caller else { return false }
            return caller.isWellFormed
        case .observed:
            guard only(["line"]), let line else { return false }
            return line.utf8.count <= 64 * 1024
        case .exported:
            guard only(["assignment", "sha256", "content"]), let assignment, let sha256, let content else { return false }
            return StudioJobSocket.isIdentifier(assignment) && sha256.utf8.count == 64 &&
                content.utf8.count <= StudioGuestCall.contentLimit
        case .ended:
            guard only(["reason"]), let reason else { return false }
            return StudioJobSocket.isIdentifier(reason)
        }
    }
}

package enum StudioJobChannel {
    package enum Failure: Error { case invalid }
    static let limit = 1 << 20

    package static func frame(_ message: StudioJobMessage) throws -> Data {
        guard message.isValid else { throw Failure.invalid }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let body = try encoder.encode(message)
        guard body.count <= limit else { throw Failure.invalid }
        return withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) } + body
    }

    /// 받은 바이트를 쌓아 완성된 메시지만 꺼낸다. 형식이 틀리면 통로 전체를 버린다.
    package struct Reader: Sendable {
        private var buffer = Data()

        package init() {}

        package mutating func append(_ bytes: Data) throws -> [StudioJobMessage] {
            buffer.append(bytes)
            var messages: [StudioJobMessage] = []
            while buffer.count >= 4 {
                let length = buffer.prefix(4).reduce(0) { $0 * 256 + Int($1) }
                guard (1...limit).contains(length) else { throw Failure.invalid }
                guard buffer.count >= 4 + length else { break }
                let body = buffer.dropFirst(4).prefix(length)
                let message = try JSONDecoder().decode(StudioJobMessage.self, from: Data(body))
                guard message.isValid else { throw Failure.invalid }
                messages.append(message)
                buffer = Data(buffer.dropFirst(4 + length))
            }
            return messages
        }
    }
}
