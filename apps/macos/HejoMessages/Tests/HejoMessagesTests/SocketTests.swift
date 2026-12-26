import Foundation
import Testing
@testable import HejoMessagesKit

@Suite("소켓")
struct SocketTests {
    let fixture: Fixture
    let path: String

    init() throws {
        fixture = try Fixture()
        path = fixture.folder.path + "/hejo_app/messages.sock"
    }

    private func server(
        servicePID: @escaping @Sendable () -> pid_t? = { getpid() },
        requestTimeout: TimeInterval = 5,
        answer: @escaping @Sendable (Data) -> Data = { $0 + Data("\n".utf8) }
    ) throws -> SocketServer {
        try SocketServer(path: path, servicePID: servicePID, requestTimeout: requestTimeout, answer: answer)
    }

    private func mode(_ path: String) throws -> Int {
        try #require(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int)
    }

    @Test("서비스의 요청에 한 줄로 답한다")
    func answers() throws {
        let server = try server(answer: fixture.helper().answer)
        defer { server.stop() }
        let answer = try exchange(path, Data(#"{"id": 1, "method": "latest", "params": {}}"#.utf8) + Data("\n".utf8))
        #expect(answer.contains(#""rowid":8"#) && answer.hasSuffix("\n"))
    }

    @Test("다른 pid에는 not_service 한 줄뿐이고 요청을 처리하지 않는다", arguments: [nil, 1] as [pid_t?])
    func refusesOthers(service: pid_t?) throws {
        let counter = Counter()
        let server = try server(servicePID: { service }, answer: { counter.enter(); return $0 })
        defer { server.stop() }
        for request in [Data(), Data(#"{"id": 1, "method": "status"}"#.utf8) + Data("\n".utf8)] {
            let answer = try exchange(path, request)
            #expect(answer.filter { $0 == "\n" }.count == 1 && answer.hasSuffix("\n"))
            let object = try JSONSerialization.jsonObject(with: Data(answer.utf8)) as? NSDictionary
            #expect(object == ["id": NSNull(), "error": ["code": "not_service"]])
        }
        #expect(counter.total == 0)
    }

    @Test("서비스가 다시 시작되면 새 pid로 판단한다")
    func followsServicePID() throws {
        let asked = Counter()
        let server = try server(servicePID: { asked.enter(); return asked.total == 1 ? 1 : getpid() })
        defer { server.stop() }
        #expect(try exchange(path, Data("가\n".utf8)).contains("not_service"))
        #expect(try exchange(path, Data("가\n".utf8)) == "가\n")
    }

    @Test("폴더는 0700, 소켓은 0600이고 멈추면 소켓이 없어진다")
    func permissions() throws {
        let folder = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(
            atPath: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        let server = try server()
        #expect(try mode(folder) == 0o700)
        #expect(try mode(path) == 0o600)
        server.stop()
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test("남은 소켓은 치우고, 소켓이 아닌 파일은 지우지 않고 실패한다")
    func staleFiles() throws {
        let folder = (path as NSString).deletingLastPathComponent
        let old = try server()
        // 비정상 종료처럼 소켓 파일을 남긴다.
        #expect(rename(path, path + ".old") == 0)
        old.stop()
        #expect(rename(path + ".old", path) == 0)
        let server = try server()
        #expect(try exchange(path, Data("가\n".utf8)) == "가\n")
        server.stop()

        #expect(FileManager.default.createFile(atPath: path, contents: Data("남의 파일".utf8)))
        #expect(throws: POSIXError.self) { try self.server() }
        #expect(FileManager.default.contents(atPath: path) == Data("남의 파일".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder) == ["messages.sock"])
    }

    @Test("요청 한 줄은 64KB까지 받는다")
    func requestLimit() throws {
        let server = try server()
        defer { server.stop() }
        let full = Data(repeating: UInt8(ascii: "a"), count: 64 * 1024)
        #expect(try exchange(path, full + Data("\n".utf8)).utf8.count == full.count + 1)
        for extra in [1, 1024 * 1024] {
            let long = full + Data(repeating: UInt8(ascii: "a"), count: extra) + Data("\n".utf8)
            #expect(try exchange(path, long).contains(#""bad_request""#))
        }
    }

    @Test("줄을 끝내지 않는 연결은 시간이 지나면 끊고, 그동안 다른 연결은 답을 받는다")
    func timeoutAndConcurrency() async throws {
        let server = try server(requestTimeout: 1)
        defer { server.stop() }
        let path = path
        let slow = Task.detached { try exchange(path, Data("가".utf8)) }
        try await Task.sleep(for: .milliseconds(100))
        let started = ContinuousClock.now
        #expect(try exchange(path, Data("나\n".utf8)) == "나\n")
        #expect(ContinuousClock.now - started < .milliseconds(700))
        #expect(try await slow.value == "")
    }

    @Test("launchctl 출력에서 서비스 자신의 pid만 읽는다")
    func parsesPID() {
        #expect(ServiceProcess.pid(in: "gui/501/x = {\n\tstate = running\n\n\tpid = 123\n\tpid-local endpoints = {\n") == 123)
        #expect(ServiceProcess.pid(in: "gui/501/x = {\n\tstate = waiting\n\tother = {\n\t\tpid = 9\n\t}\n") == nil)
        #expect(ServiceProcess.pid(in: "") == nil)
    }
}
