import Foundation
import Testing
@testable import HejoApp

struct StudioJobRegistryTests {
    private func job(_ id: UUID = UUID(), text: String = "검토") -> StudioJob {
        StudioJob(id: id, phase: "test", prompt: text, model: "fixture",
                  reasoning: "medium", mode: "read-only", files: ["src/a.py": Data([1])])
    }

    // 임시 자식은 입력을 실행하지 않고, 수신한 프레임으로만 고정 응답을 만든다.
    private func peer(_ fault: String) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.environment = [:]
        process.arguments = ["-IB", "-c", #"""
        import hashlib, json, os, signal, socket, sys, uuid
        signal.alarm(8)
        sock = socket.socket(fileno=0)
        source = sock.makefile('rb')
        fault = sys.argv[1]
        data = source.read(int.from_bytes(source.read(4), 'big'))
        key = json.loads(data)['id']
        digest = hashlib.sha256(data).digest()
        body = json.dumps(dict(id=key, passed=True, output='done', files={})).encode()
        frame = digest + hashlib.sha256(body).digest() + len(body).to_bytes(4,'big') + body
        if fault == 'gone':
            sys.exit(1)
        if fault == 'ok':
            os.write(1,frame)
            assert source.read(1) == b'\0'
        else:
            os.write(1,frame[:20])
            os.close(1)
            assert source.read(49) == b'\1' + uuid.UUID(key).bytes + digest
            if fault == 'input':
                frame = bytes(32) + frame[32:]
            if fault == 'output':
                frame = frame[:32] + bytes(32) + frame[64:]
            sock.sendall(frame)
            if fault == 'exit':
                sys.exit(1)
        """#, fault]
        return process
    }

    @Test(arguments: ["ok", "recover", "input", "output", "gone", "exit", "expired", "changed", "cancel"])
    func oneProcessOneResult(_ fault: String) async throws {
        let registry = StudioJobRegistry(grace: fault == "expired" ? .zero : .seconds(5))
        let request = job()
        let process = peer(fault)
        let digest = try request.inputHash()
        if fault == "ok" {
            let result = try await registry.execute(request, process: process)
            #expect(result.id == request.id && result.output == "done")
        } else {
            do {
                _ = try await registry.execute(request, process: process)
                Issue.record("끊긴 응답을 성공으로 처리함")
            } catch let error as URLError {
                #expect(error.code == .networkConnectionLost)
            }
            let key = fault == "changed" ? try job(request.id, text: "변경").inputHash() : digest
            let foreign = try? await registry.recover(id: UUID(), inputHash: digest)
            #expect(foreign == nil)
            let restore = Task {
                if fault == "cancel" { withUnsafeCurrentTask { $0?.cancel() } }
                return try await registry.recover(id: request.id, inputHash: key)
            }
            let restored = try? await restore.value
            if fault == "recover" {
                #expect(restored?.id == request.id && restored?.output == "done")
            } else { #expect(restored == nil) }
        }
        let repeated = try? await registry.recover(id: request.id, inputHash: digest)
        #expect(repeated == nil)
        let duplicate = peer("ok")
        let second = try? await registry.execute(job(request.id, text: "다른 입력"), process: duplicate)
        #expect(second == nil && duplicate.processIdentifier == 0)
    }

    @Test func concurrentDuplicateStartsOnlyOneProcess() async {
        let registry = StudioJobRegistry()
        let request = job()
        let first = peer("ok"), second = peer("ok")
        async let a = try? registry.execute(request, process: first)
        async let b = try? registry.execute(request, process: second)
        let results = await [a, b].compactMap { $0 }
        #expect(results.map(\.id) == [request.id])
        #expect([first, second].filter { $0.processIdentifier > 0 }.count == 1)
    }
}
