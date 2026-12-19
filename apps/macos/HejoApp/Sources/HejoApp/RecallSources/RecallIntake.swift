import Darwin
import Foundation
import HejoCore

enum RecallIntake {
    // 파일을 읽는 동안 다른 기기에서 출처를 해제할 수 있어 읽기 전과 전송 직전에 확인한다.
    @MainActor
    static func checkGrant(source: RecallSource, revision: Int, using call: RecallCall) async throws {
        try Task.checkCancellation()
        let current = try await call(RecallRequest(op: "status"))
        try Task.checkCancellation()
        guard current.storage == "ready", current.revision == revision, current.sources.contains(source)
        else { throw CocoaError(.fileReadNoPermission) }
    }

    static func load(url: URL, source: RecallSource, revision: Int) async throws -> RecallRequest {
        try await Selection(url: url, source: source).load(revision: revision)
    }

    /// 선택 시점에는 본문을 열지 않는다. 소유자가 확인한 바로 그 판본만 읽는다.
    struct Selection: Sendable {
        let source: RecallSource
        let url: URL
        private let path: String
        let version: Version
        private let format: String

        init(url: URL, source: RecallSource) throws {
            let ext = url.pathExtension.lowercased()
            guard url.isFileURL, (url.host ?? "").isEmpty,
                  ["waiting", "ready", "pending"].contains(source.state),
                  (source.kind == "claude_app" && ["json", "zip"].contains(ext)) ||
                  (["claude_code", "paseo"].contains(source.kind) && ext == "jsonl")
            else { throw CocoaError(.fileReadNoPermission) }
            let path = url.path(percentEncoded: false)
            guard path.hasPrefix("/"), !path.utf8.contains(0),
                  !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
            else { throw CocoaError(.fileReadNoPermission) }
            self.path = path
            self.source = source
            self.url = url
            format = ext
            version = try Version(path)
        }

        func verifyVersion() throws {
            guard try Version(path) == version else { throw CocoaError(.fileReadNoPermission) }
        }

        func load(revision: Int, sessionID: String? = nil,
                  openFile: @Sendable (String, Int32) -> Int32 = { Darwin.open($0, $1) })
            async throws -> RecallRequest {
            try Task.checkCancellation()
            guard revision >= 0 else { throw CocoaError(.fileReadNoPermission) }
            try verifyVersion()
            let fd = openFile(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY)
            guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
            defer { close(fd) }
            guard try Version(path, fd: fd) == version else { throw CocoaError(.fileReadNoPermission) }
            var data = Data(count: version.size)
            try data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                var offset = 0
                while offset < bytes.count {
                    try Task.checkCancellation()
                    let count = Darwin.read(fd, bytes.baseAddress?.advanced(by: offset), bytes.count - offset)
                    guard count > 0 else { throw CocoaError(.fileReadCorruptFile) }
                    offset += count
                }
            }
            guard try Version(path, fd: fd) == version else { throw CocoaError(.fileReadNoPermission) }
            try verifyVersion()
            if format == "jsonl" {
                try checkSession(data, expected: sessionID)
            }
            try Task.checkCancellation()
            return RecallRequest(op: "ingest", revision: revision, source: source.id, device: source.device,
                                 format: format, data: data.base64EncodedString(), confirmed: true)
        }

        // 사전 증명과 본문이 모순되면 전송도 중단한다. 전체 형식 검증은 서버에서 한다.
        private func checkSession(_ data: Data, expected: String?) throws {
            guard data.last == 10 else { throw CocoaError(.fileReadCorruptFile) }
            var session = expected
            var user = false
            var start = data.startIndex
            while start < data.endIndex, let end = data[start...].firstIndex(of: 10) {
                try Task.checkCancellation()
                guard let row = try JSONSerialization.jsonObject(with: data[start..<end]) as? [String: Any]
                else { throw CocoaError(.fileReadCorruptFile) }
                start = end + 1
                try checkOrigin(row)
                if let id = row["sessionId"] as? String {
                    guard !id.isEmpty, session == nil || session == id else { throw CocoaError(.fileReadCorruptFile) }
                    session = id
                }
                if let type = row["type"] as? String, type == "user" || type == "assistant" {
                    guard row["sessionId"] is String, let message = row["message"] as? [String: Any],
                          message["role"] as? String == type else { throw CocoaError(.fileReadCorruptFile) }
                    try checkOrigin(message)
                    user = user || type == "user"
                }
            }
            guard user else { throw CocoaError(.fileReadCorruptFile) }
        }

        private func checkOrigin(_ row: [String: Any]) throws {
            // JSONSerialization의 숫자 0·1도 Bool로 변환되므로 실제 불리언만 인정한다.
            func flag(_ value: Any?) -> Bool? {
                guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID()
                else { return nil }
                return number.boolValue
            }
            let allowed = source.kind == "paseo" ? ["user", "paseo"] : ["user", "direct", "claude_code"]
            if let origin = row["origin"], !allowed.contains(origin as? String ?? "") {
                throw CocoaError(.fileReadNoPermission)
            }
            for key in ["agentId", "agent_id", "isSidechain", "is_sidechain", "isAgent", "automated",
                        "automation", "isAutomation", "isAutomated", "mixed", "partial", "truncated",
                        "isSynthetic", "isMeta", "isCompactSummary", "isApiErrorMessage"] {
                if let value = row[key], !(value is NSNull), flag(value) != false {
                    throw CocoaError(.fileReadNoPermission)
                }
            }
            for key in ["userParticipated", "complete"] where row[key] != nil {
                guard flag(row[key]) == true else { throw CocoaError(.fileReadNoPermission) }
            }
        }
    }

    struct Version: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: Int
        let changed, modified: [Int]

        init(_ path: String, fd: Int32? = nil) throws {
            var info = stat()
            let result: Int32
            if let fd {
                result = fstat(fd, &info)
            } else {
                result = fstatat(AT_FDCWD, path, &info, AT_SYMLINK_NOFOLLOW_ANY)
            }
            guard result == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  info.st_uid == geteuid(), (1...32 * 1024 * 1024).contains(info.st_size)
            else { throw CocoaError(.fileReadNoPermission) }
            device = info.st_dev
            inode = info.st_ino
            size = Int(info.st_size)
            changed = [info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec]
            modified = [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec]
        }
    }
}
