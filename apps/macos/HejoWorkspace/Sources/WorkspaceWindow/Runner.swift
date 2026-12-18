import AppKit
import WorkspaceProtocol

@main
@MainActor
final class Runner {
    private let controller = Controller()
    private var sequence = 1
    private var buffer = Data()
    private var busy = false
    private let source = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: .main)

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(1) }
        let runner = Runner()
        runner.source.setEventHandler { runner.receive() }
        runner.source.resume()
        app.run()
    }

    private func stop(_ status: Int32) -> Never {
        controller.close()
        exit(status)
    }

    private func receive() {
        let chunk = FileHandle.standardInput.availableData
        if chunk.isEmpty { stop(0) }
        guard !busy, buffer.count + chunk.count <= Wire.maximum else { stop(1) }
        buffer.append(chunk)
        guard let newline = buffer.firstIndex(of: 10) else { return }
        guard newline == buffer.count - 1,
              let request = try? JSONDecoder().decode(WindowRequest.self, from: buffer),
              request.sequence == sequence else { stop(1) }
        buffer.removeAll()
        busy = true
        let remaining = request.deadline - Date().timeIntervalSince1970
        guard remaining > 0, remaining <= 60 else { timeout() }
        let timer = DispatchWorkItem { [self] in timeout() }
        DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: timer)
        Task {
            let reply: WindowReply
            do { reply = try await controller.run(request) }
            catch { reply = WindowReply(sequence: sequence, ok: false, error: "failed") }
            timer.cancel()
            guard request.deadline > Date().timeIntervalSince1970 else { timeout() }
            send(reply)
            if sequence == 1 && !reply.ok { stop(1) }
            sequence += 1
            busy = false
        }
    }

    private func timeout() -> Never {
        send(WindowReply(sequence: sequence, ok: false, error: "timeout"))
        stop(1)
    }

    private func send(_ reply: WindowReply) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard var line = try? encoder.encode(reply), line.count < Wire.maximum else { stop(1) }
        line.append(10)
        do { try FileHandle.standardOutput.write(contentsOf: line) }
        catch { stop(1) }
    }
}
