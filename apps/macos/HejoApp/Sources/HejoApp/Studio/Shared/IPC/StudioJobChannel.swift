import Foundation

/// 앱과 작업 VM 소유 헬퍼 사이의 표준 입출력 통로(4바이트 길이 + JSON).
/// 앱 → 헬퍼: start(한 번), resolved, stop. 헬퍼 → 앱: ready, resolve, observed, exported, ended.
/// 앱이 사라져 입력이 닫히면 헬퍼는 VM과 소켓을 모두 정리하고 끝난다.
/// start는 확정 범위 파일(files, 배정 `work`·단계 `implement`)과 각 파일의 현재 내용(seed)을 싣는다.
/// exported는 실행기가 반출한 파일들(outputs)을 싣는다. 둘 다 해시가 내용과 맞아야 프레임이 된다.
package struct StudioJobMessage: Codable, Sendable, Equatable {
    package enum Kind: String, Codable, Sendable {
        case start, resolved, stop
        case ready, resolve, observed, exported, ended
    }

    package var kind: Kind
    package var job: String?
    package var generation: String?
    package var files: [String]?
    package var seed: [StudioSeedFile]?
    package var seq: Int?
    package var caller: StudioToolCaller?
    package var assignment: String?
    package var line: String?
    package var outputs: [StudioSeedFile]?
    package var reason: String?

    package init(kind: Kind) { self.kind = kind }

    package static func start(job: String, generation: String, files: [String], seed: [StudioSeedFile]) -> Self {
        var message = Self(kind: .start)
        message.job = job
        message.generation = generation
        message.files = files
        message.seed = seed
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

    package static func exported(files: [StudioSeedFile]) -> Self {
        var message = Self(kind: .exported)
        message.outputs = files
        return message
    }

    package static func ended(_ reason: String) -> Self {
        var message = Self(kind: .ended)
        message.reason = reason
        return message
    }

    package var isValid: Bool {
        func only(_ fields: Set<String>) -> Bool {
            let present: [(String, Bool)] = [
                ("job", job != nil), ("generation", generation != nil), ("files", files != nil), ("seed", seed != nil),
                ("seq", seq != nil), ("caller", caller != nil), ("assignment", assignment != nil),
                ("line", line != nil), ("outputs", outputs != nil), ("reason", reason != nil),
            ]
            return present.allSatisfy { fields.contains($0.0) || !$0.1 }
        }
        switch kind {
        case .start:
            guard only(["job", "generation", "files", "seed"]), let job, let generation, let files, let seed
            else { return false }
            return StudioJobSocket.isIdentifier(job) && StudioJobSocket.isIdentifier(generation) &&
                StudioWorkScope.validSeed(seed, files: files)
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
            guard only(["outputs"]), let outputs else { return false }
            return StudioWorkScope.validExport(outputs)
        case .ended:
            guard only(["reason"]), let reason else { return false }
            return StudioJobSocket.isIdentifier(reason)
        }
    }
}

package enum StudioJobChannel {
    package enum Failure: Error { case invalid }
    /// 프레임 상한. seed 합계 8 MiB(파일당 512 KiB)를 JSON으로 실으면 따옴표·제어 문자 이스케이프로 늘어난다.
    /// 보통 원문 크기의 조금 위이고, 제어 문자가 많아 32 MiB를 넘는 start는 만들지 않는다(시작 실패, 헬퍼를 띄우지 않음).
    /// 읽는 쪽은 길이를 먼저 확인하므로 이 값보다 큰 버퍼는 만들지 않는다.
    package static let limit = 32 << 20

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
