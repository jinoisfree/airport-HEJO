// 실제 창을 띄우거나 눌러 보는 시험은 묶음이 달라도 한 번에 하나만 돈다.
// 키 창과 주 실행 루프는 프로세스에 하나뿐이다. 창 시험 둘이 겹치면 ⌘ 단축키가 버려지거나 다른 창으로 가고, 누름이 사라지거나 늦게 닿는다.
import Testing

/// 묶음에 붙이면 그 안의 시험이 한 번(인자마다 한 번)씩 차례를 잡는다. 시험이 실패하거나 취소돼도 차례를 넘긴다.
/// 이미 붙은 묶음 안에 또 붙이지 않는다. 자기가 쥔 차례를 스스로 기다리게 된다.
struct OneWindowTrait: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? { testCase == nil ? nil : self }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        await OneWindowLock.shared.take()
        do { try await function() } catch {
            await OneWindowLock.shared.release()
            throw error
        }
        await OneWindowLock.shared.release()
    }
}

extension Trait where Self == OneWindowTrait {
    /// 창을 띄우거나 누르거나 키 창에 기대는 시험 묶음에 붙인다.
    static var oneWindow: Self { OneWindowTrait() }
}

/// 먼저 온 시험부터 차례를 준다. 기다리는 동안 스레드를 붙잡지 않는다.
private actor OneWindowLock {
    static let shared = OneWindowLock()
    private var taken = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func take() async {
        if !taken { taken = true } else { await withCheckedContinuation { waiting.append($0) } }
    }

    func release() {
        if waiting.isEmpty { taken = false } else { waiting.removeFirst().resume() }
    }
}
