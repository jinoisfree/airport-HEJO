import CryptoKit
import Darwin
import Foundation
import StudioIPC
import Testing

@MainActor struct StudioRecoveryChannelTests {
    enum Control: CaseIterable {
        case ack, recover, failedOutput, duplicate, wrongID, wrongHash, truncated, unknown
    }

    private let id = UUID()

    private func lengthPrefixed(_ data: Data) -> Data {
        withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) } + data
    }

    @Test(arguments: Control.allCases)
    func recoveryRequiresOriginalIDAndDigest(_ control: Control) async throws {
        let request = Data(#"{ "id": "\#(id.uuidString.lowercased())", "input": "시험" }"#.utf8)
        let response = Data(#"{"id":"\#(id.uuidString.lowercased())","output":"결과"}"#.utf8)
        let digest = Data(SHA256.hash(data: request))
        let frame = digest + Data(SHA256.hash(data: response)) + lengthPrefixed(response)
        var command = Data([1]) + withUnsafeBytes(of: id.uuid) { Data($0) } + digest
        switch control {
        case .ack: command = Data([0])
        case .recover, .failedOutput: break
        case .duplicate: command = command + command
        case .wrongID: command[1] ^= 1
        case .wrongHash: command[command.count - 1] ^= 1
        case .truncated: command.removeLast()
        case .unknown: command[0] = 2
        }

        let result = try await exchange(lengthPrefixed(request) + command, response: response,
                                        failedOutput: control == .failedOutput)
        #expect(result.inputs == [request])
        #expect(result.stdout == (control == .failedOutput ? Data() : frame))
        let recover = [Control.recover, .failedOutput, .duplicate].contains(control)
        #expect(result.replay == (recover ? frame : Data()))
        #expect(result.rejected == (!recover && control != .ack))
    }

    @Test func rejectsMismatchedResponseBeforeWriting() async throws {
        let request = Data(#"{"id":"\#(id)"}"#.utf8)
        let result = try await exchange(lengthPrefixed(request), response: Data(#"{"id":"\#(UUID())"}"#.utf8))
        #expect(result.inputs == [request])
        #expect(result.rejected)
        #expect(result.stdout.isEmpty && result.replay.isEmpty)
    }

    @Test func truncatedRequestNeverRuns() async throws {
        let request = Data(#"{"id":"\#(id)"}"#.utf8)
        var bytes = lengthPrefixed(request)
        bytes.removeLast()
        let result = try await exchange(bytes, response: request)
        #expect(result.inputs.isEmpty)
        #expect(result.rejected)
        #expect(result.stdout.isEmpty && result.replay.isEmpty)
    }

    private func exchange(_ bytes: Data, response: Data, failedOutput: Bool = false) async throws
        -> (inputs: [Data], stdout: Data, replay: Data, rejected: Bool) {
        var sockets: [Int32] = [-1, -1]
        let status = socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets)
        try #require(status == 0)
        let client = FileHandle(fileDescriptor: sockets[0], closeOnDealloc: true)
        let server = FileHandle(fileDescriptor: sockets[1], closeOnDealloc: true)
        let pipe = Pipe()
        defer {
            try? client.close()
            try? server.close()
            try? pipe.fileHandleForReading.close()
            try? pipe.fileHandleForWriting.close()
        }
        // 작은 요청과 제어 메시지를 미리 보내고, 잘린 메시지도 EOF로 끝낸다.
        try client.write(contentsOf: bytes)
        try #require(shutdown(client.fileDescriptor, SHUT_WR) == 0)
        // 읽기 전용 파일로 쓰기 실패를 유도해 시험 프로세스에 SIGPIPE가 발생하지 않게 한다.
        let output = failedOutput ? try FileHandle(forReadingFrom: URL(fileURLWithPath: "/dev/null"))
                                  : pipe.fileHandleForWriting
        var inputs: [Data] = []
        var rejected = false
        do {
            try await StudioRecoveryChannel.serve(input: server, output: output) { request in
                inputs.append(request)
                return response
            }
        } catch {
            rejected = true
        }
        try? server.close()
        if failedOutput { try pipe.fileHandleForWriting.close() }
        // 쓰기 쪽이 닫히지 않으면 EOF를 무한히 기다리는 대신 읽기 오류로 실패한다.
        let reader = pipe.fileHandleForReading
        let flags = fcntl(reader.fileDescriptor, F_GETFL)
        let configured = fcntl(reader.fileDescriptor, F_SETFL, flags | O_NONBLOCK)
        try #require(configured == 0)
        let stdout = try reader.readToEnd() ?? Data()
        let replay = try client.readToEnd() ?? Data()
        return (inputs, stdout, replay, rejected)
    }
}
