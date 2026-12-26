import Foundation

/// 유닉스 소켓 서버. 연결 하나에 JSON 한 줄을 받고 한 줄을 준 뒤 끊는다.
/// 상대가 HEJO 웹앱 서비스가 아니면 요청을 읽지 않고 `not_service` 한 줄만 준다.
public final class SocketServer: Sendable {
    static let maxRequest = 64 * 1024

    private let path: String
    private let servicePID: @Sendable () -> pid_t?
    private let requestTimeout: TimeInterval
    private let answer: @Sendable (Data) -> Data
    private let listening: any DispatchSourceRead
    private let workers = DispatchQueue(label: "app.hejo.messages.connections", attributes: .concurrent)

    /// 소켓을 만들고 바로 받기 시작한다. `path`의 폴더는 0700, 소켓은 0600이다.
    public init(
        path: String,
        servicePID: @escaping @Sendable () -> pid_t?,
        requestTimeout: TimeInterval = 10,
        answer: @escaping @Sendable (Data) -> Data
    ) throws {
        self.path = path
        self.servicePID = servicePID
        self.requestTimeout = requestTimeout
        self.answer = answer
        let listener = try Self.listen(at: path)
        listening = DispatchSource.makeReadSource(
            fileDescriptor: listener, queue: DispatchQueue(label: "app.hejo.messages.accept"))
        listening.setEventHandler { [weak self] in self?.accept(from: listener) }
        listening.setCancelHandler { close(listener) }
        listening.activate()
    }

    /// 그만 받고 소켓 파일을 지운다.
    public func stop() {
        listening.cancel()
        unlink(path)
    }

    /// 끝내라는 신호(SIGTERM, SIGINT)를 기다렸다가 멈춘다.
    public func runUntilTerminated() async {
        let (signals, received) = AsyncStream.makeStream(of: Void.self)
        let sources = [SIGTERM, SIGINT].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { received.yield() }
            source.activate()
            return source
        }
        for await _ in signals { break }
        sources.forEach { $0.cancel() }
        stop()
    }

    // MARK: 소켓 만들기

    private static func listen(at path: String) throws -> Int32 {
        try prepareFolder((path as NSString).deletingLastPathComponent)
        try removeStaleSocket(path)

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }

        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        try check(listener)
        do {
            try check(fcntl(listener, F_SETFD, FD_CLOEXEC))
            try check(fcntl(listener, F_SETFL, O_NONBLOCK))
            try check(withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            })
            // 폴더가 0700이라 권한을 좁히기 전에도 다른 사용자는 붙지 못한다.
            try check(chmod(path, 0o600))
            try check(Darwin.listen(listener, 32))
        } catch {
            close(listener)
            throw error
        }
        return listener
    }

    private static func prepareFolder(_ folder: String) throws {
        if mkdir(folder, 0o700) != 0, errno != EEXIST { throw lastError() }
        var info = stat()
        try check(lstat(folder, &info))
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else { throw POSIXError(.ENOTDIR) }
        try check(chmod(folder, 0o700))
    }

    /// 남은 소켓만 지운다. 다른 파일이면 지우지 않고 실패한다.
    private static func removeStaleSocket(_ path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            if errno == ENOENT { return }
            throw lastError()
        }
        guard info.st_mode & S_IFMT == S_IFSOCK else { throw POSIXError(.EEXIST) }
        try check(unlink(path))
    }

    private static func check(_ result: Int32) throws {
        if result < 0 { throw lastError() }
    }

    private static func lastError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    // MARK: 연결

    private func accept(from listener: Int32) {
        let connection = Darwin.accept(listener, nil, nil)
        guard connection >= 0 else {
            // 파일 번호가 모자라면 연결이 대기열에 남아 이 처리기가 쉬지 않고 불린다.
            if errno == EMFILE || errno == ENFILE { usleep(100_000) }
            return
        }
        workers.async {
            self.serve(connection)
            close(connection)
        }
    }

    private func serve(_ connection: Int32) {
        // 받는 소켓의 "기다리지 않음"이 연결에 이어지므로 되돌린다.
        _ = fcntl(connection, F_SETFL, 0)
        _ = fcntl(connection, F_SETFD, FD_CLOEXEC)
        var on: Int32 = 1
        setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var writeLimit = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(connection, SOL_SOCKET, SO_SNDTIMEO, &writeLimit, socklen_t(MemoryLayout<timeval>.size))

        guard isService(connection) else {
            log.error("거절: not_service")
            write(Helper.reply(id: nil, error: HelperError(code: .notService)), to: connection)
            // 요청을 쓰는 중인 상대가 이 답을 읽을 틈을 준다. 요청은 읽지 않는다.
            shutdown(connection, SHUT_WR)
            var hangup = pollfd(fd: connection, events: 0, revents: 0)
            poll(&hangup, 1, 1000)
            return
        }
        switch readRequest(from: connection) {
        case .line(let line): write(answer(line), to: connection)
        case .tooLong: write(Helper.reply(id: nil, error: HelperError(code: .badRequest)), to: connection)
        case .none: break
        }
    }

    private func isService(_ connection: Int32) -> Bool {
        var user = uid_t(), group = gid_t()
        guard getpeereid(connection, &user, &group) == 0, user == getuid() else { return false }
        var peer = pid_t()
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(connection, SOL_LOCAL, LOCAL_PEERPID, &peer, &size) == 0, peer > 0 else { return false }
        return servicePID() == peer
    }

    private enum Request {
        case line(Data)
        case tooLong
        /// 시간이 지났거나 한 줄을 다 보내기 전에 끊겼다.
        case none
    }

    /// 너무 긴 줄은 버리면서 끝까지 읽는다. 바로 끊으면 아직 쓰고 있는 상대가 답을 못 받는다.
    private func readRequest(from connection: Int32) -> Request {
        let deadline = ContinuousClock.now + .seconds(requestTimeout)
        var line = Data()
        var tooLong = false
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let left = (deadline - ContinuousClock.now) / .milliseconds(1)
            var ready = pollfd(fd: connection, events: Int16(POLLIN), revents: 0)
            guard left > 0, poll(&ready, 1, Int32(left.rounded(.up))) > 0 else { return tooLong ? .tooLong : .none }
            let count = read(connection, &buffer, buffer.count)
            guard count > 0 else { return tooLong ? .tooLong : .none }
            let chunk = buffer[..<count]
            let end = chunk.firstIndex(of: UInt8(ascii: "\n"))
            if !tooLong { line += chunk[..<(end ?? count)] }
            if line.count > Self.maxRequest {
                tooLong = true
                line = Data()
            }
            if end != nil { return tooLong ? .tooLong : .line(line) }
        }
    }

    private func write(_ data: Data, to connection: Int32) {
        data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = Darwin.write(connection, bytes.baseAddress! + sent, bytes.count - sent)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return }
                sent += count
            }
        }
    }
}
