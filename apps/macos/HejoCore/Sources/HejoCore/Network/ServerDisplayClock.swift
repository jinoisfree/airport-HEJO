import Foundation
import os

/// 화면 장식 전용. 인증·일정·메시지 시각에는 사용하지 않는다.
public enum ServerDisplayClock {
    private static let offset = OSAllocatedUnfairLock(initialState: 0.0)

    static func observe(_ header: String?, now: Date = Date()) {
        let difference = delta(header, now: now)
        offset.withLock { $0 = difference }
    }

    static func delta(_ header: String?, now: Date) -> TimeInterval {
        guard let header else { return 0 }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.date(from: header)?.timeIntervalSince(now) ?? 0
    }

    public static func adjusted(_ date: Date) -> Date {
        date.addingTimeInterval(offset.withLock { $0 })
    }
}
