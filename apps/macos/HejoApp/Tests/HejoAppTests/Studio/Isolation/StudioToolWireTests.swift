import Darwin
import Foundation
import Testing
@testable import StudioIsolation

@Test func studioToolWireRoundTrip() async throws {
    var root = URL(fileURLWithPath: #filePath)
    for _ in 0..<8 { root.deleteLastPathComponent() }
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: base) }
    var pair = [Int32](repeating: -1, count: 2)
    try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
    // 자식이 자기 alarm으로 먼저 끝나도 쓰기가 SIGPIPE로 시험 프로세스 전체를 죽이지 않게 한다.
    var one: Int32 = 1
    try #require(setsockopt(pair[0], SOL_SOCKET, SO_NOSIGPIPE, &one, 4) == 0)
    let host = FileHandle(fileDescriptor: pair[0], closeOnDealloc: true)
    let peer = FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)
    let child = Process()
    child.executableURL = root.appendingPathComponent("plugin/.venv/bin/python")
    child.arguments = ["-IB", root.appendingPathComponent("plugin/tests/studio/swift_tool_peer.py").path]
    child.environment = ["HOME": base.path, "HERMES_HOME": base.appendingPathComponent("hermes").path]
    child.standardInput = peer
    try child.run()
    defer { if child.isRunning { child.terminate() } }
    try peer.close()
    var request = Data()
    while request.last != 10 {
        let chunk = host.availableData
        try #require(!chunk.isEmpty && request.count < 8192)
        request.append(chunk)
    }
    request.removeLast()
    let tool = try ToolRequest.parse(request)
    let raw = String(decoding: request, as: UTF8.self)
    for bad in [raw.replacingOccurrences(of: "tool-v1", with: "full-access"),
                raw.replacingOccurrences(of: "src/a2.py", with: "src/a3.py"),
                "{\"mode\":\"full-access\"," + raw.dropFirst(),
                "{\"input\":\"\"," + raw.dropFirst()] {
        #expect(throws: (any Error).self) { try ToolRequest.parse(Data(bad.utf8)) }
    }
    let job = StudioVM.Job.tool(tool)
    #expect(job.port == 4051)
    try await rejectReady(tool, revoked: false)
    try await rejectReady(tool, revoked: true)
    let result = try await StudioVM.exchange(job, fd: host.fileDescriptor)
    let response = String(decoding: result, as: UTF8.self)
    for bad in [response.replacingOccurrences(of: "완료", with: "변조"),
                response.replacingOccurrences(of: "true", with: "false"),
                response.replacingOccurrences(of: String(repeating: "a", count: 40), with: "other"),
                "{\"files\":{}," + response.dropFirst()] {
        #expect(throws: (any Error).self) { try tool.checkedResult(Data(bad.utf8)) }
    }
    try host.write(contentsOf: result + Data([10]))
    // 멈춤 방지용 한도. 자식은 자기 alarm(10초)으로 먼저 끝나고 종료 코드로 결과를 알린다.
    let deadline = ContinuousClock.now + .seconds(60)
    while child.isRunning {
        guard ContinuousClock.now < deadline else { throw IsolationError.timeout }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(child.terminationStatus == 0)
}

private func rejectReady(_ tool: ToolRequest, revoked: Bool) async throws {
    var pair = [Int32](repeating: -1, count: 2)
    try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
    defer { close(pair[0]); close(pair[1]) }
    let guest = FileHandle(fileDescriptor: pair[1], closeOnDealloc: false)
    func frame(_ bytes: Data) -> Data {
        withUnsafeBytes(of: UInt32(bytes.count).bigEndian) { Data($0) } + bytes
    }
    let ready = String(decoding: try tool.probe(ready: true), as: UTF8.self)
    let foreign = ready.replacingOccurrences(of: String(repeating: "a", count: 40),
                                             with: String(repeating: "b", count: 40))
    try guest.write(contentsOf: frame(Data((revoked ? ready : foreign).utf8)))
    shutdown(pair[1], SHUT_WR)
    do {
        _ = try await StudioVM.exchange(.tool(tool), fd: pair[0]) {
            throw IsolationError.signature
        }
        Issue.record("준비 확인 실패 후 도구 요청 허용")
    } catch IsolationError.signature { #expect(revoked) }
      catch IsolationError.protocolViolation { #expect(!revoked) }
    shutdown(pair[0], SHUT_WR)
    let sent = try guest.readToEnd()
    let probe = try tool.probe(ready: false)
    #expect(sent == frame(probe))
}
