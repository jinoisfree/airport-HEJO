import Foundation
import os

/// `TimelineView`가 그린 시각들. SwiftUI는 내용을 메인이 아닌 스레드에서 부르기도 하므로 잠그고 적는다.
final class TimelineTicks: Sendable {
    private let stored = OSAllocatedUnfairLock(initialState: [Date]())
    var dates: [Date] { stored.withLock { $0 } }
    func append(_ date: Date) { stored.withLock { $0.append(date) } }
}
