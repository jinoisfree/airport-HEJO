import Foundation
import IMsgRPC
import os

/// 문자 보내기. 한 번에 하나씩 보낸다.
///
/// 엔진의 `send`를 프로세스 안에서 부른다. 상대에 맞는 서비스 고르기, 보낸 뒤 문자 DB에서 확인하기,
/// 실패했을 때 "나갔는지 모름"을 가르는 일을 엔진이 한다. 늘 메시지 앱의 자동화(AppleScript)로만 보낸다.
final class Sender: Sendable {
    enum Target: Sendable {
        case chat(Int64)
        case address(String)
    }

    /// 엔진의 `send` 인자를 받아 실제로 보낸다. 성공이면 `nil`, 아니면 엔진의 오류 객체를 준다.
    typealias Transport = @Sendable (_ params: [String: Any], _ databasePath: String) -> [String: Any]?

    private let transport: Transport
    private let turn = NSLock()

    init(transport: @escaping Transport) {
        self.transport = transport
    }

    func send(_ text: String, to target: Target, databasePath: String) throws {
        // 앞의 보내기가 길어지면 시작하지 않고 실패로 끝낸다. 부른 쪽이 기다리다 떠난 뒤에 뒤늦게 나가지 않게 한다.
        guard turn.lock(before: Date(timeIntervalSinceNow: 10)) else { throw HelperError(code: .failed) }
        defer { turn.unlock() }

        var params: [String: Any] = ["text": text, "region": Addresses.region, "transport": "applescript"]
        switch target {
        case .chat(let id): params["chat_id"] = id
        case .address(let address): params["to"] = address
        }
        if let error = transport(params, databasePath) { throw Self.helperError(error) }
    }

    /// 보내기 전에 멈춘 것이 분명할 때만 `maybeSent`가 거짓이다.
    static func helperError(_ error: [String: Any]) -> HelperError {
        let data = error["data"] as? [String: Any]
        let detail = data?["detail"] as? String ?? ""
        // -1743: 사용자가 자동화를 거부함, -1744: 아직 허락을 받지 않음
        let denied = detail.contains("error -1743.") || detail.contains("error -1744.")
        let notStarted: Bool
        if let disposition = data?["disposition"] as? String {
            notStarted = disposition == "not_started"
        } else {
            // 인자 거절과 문자 DB를 못 연 것은 보내기 전에만 생긴다.
            notStarted = [-32602, -32002].contains(error["code"] as? Int)
        }
        return HelperError(code: denied ? .noAutomation : .failed, maybeSent: !notStarted)
    }

    // MARK: 실제로 보내기

    static let messagesApp: Transport = { params, databasePath in
        let request: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "send", "params": params]
        guard let data = try? JSONSerialization.data(withJSONObject: request) else { return ["code": -32602] }
        let line = String(decoding: data, as: UTF8.self)
        let output = EngineOutput()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            let engine = IMsgRPCServer(databasePath: databasePath, output: output)
            let lines = AsyncThrowingStream<String, Error> { stream in
                stream.yield(line)
                stream.finish()
            }
            try? await engine.run(lines: lines)
            done.signal()
        }
        done.wait()
        return output.failure
    }
}

/// 엔진의 답 하나를 메모리에만 받는다(기본 출력은 표준 출력이라 쓰지 않는다).
private final class EngineOutput: RPCOutput {
    /// 답이 오지 않으면 빈 오류로 남아 "나갔는지 모름"이 된다.
    private let state = OSAllocatedUnfairLock<[String: Any]?>(uncheckedState: [:])

    var failure: [String: Any]? { state.withLockUnchecked { $0 } }

    func sendResponse(id: Any, result: Any) { state.withLockUnchecked { $0 = nil } }

    func sendError(id: Any?, error: RPCError) {
        let error = error.asDictionary()
        state.withLockUnchecked { $0 = error }
    }

    func sendNotification(method: String, params: Any) {}
    func flush() {}
}
