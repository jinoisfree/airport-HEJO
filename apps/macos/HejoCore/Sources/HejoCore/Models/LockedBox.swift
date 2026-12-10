import Foundation

/// 잠금으로 보호되는 값 상자. 시험 대역과 메모리 저장소가 공유 상태를 안전하게 쓰도록 한다.
final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }
}
