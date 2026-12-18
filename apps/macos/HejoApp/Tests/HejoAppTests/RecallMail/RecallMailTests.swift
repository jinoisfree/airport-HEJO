import Foundation
import Testing
@testable import HejoApp

struct RecallMailTests {
    private let now = Date(timeIntervalSinceReferenceDate: 200_000)

    private func candidate(_ subject: String, id: String = "A", account: String = "allowed",
                           domain: String = "mail.anthropic.com", age: Double = 0) -> RecallMailCandidate? {
        RecallMailCandidate(account: account, sender: "export@" + domain, subject: subject,
                            messageID: id, sent: now.addingTimeInterval(-age), received: now)
    }

    @Test func unverifiedOnly() throws {
        var watch = RecallMailWatch(account: "allowed", since: now)
        let ready = try #require(candidate("데이터가 다운로드 준비되었습니다"))
        let start = try #require(candidate("데이터 내보내기가 진행 중입니다", id: "B"))
        #expect(watch.update([ready, ready], now: now) == .ready)
        #expect(watch.latest?.kind.message.contains("미확인") == true)
        #expect(watch.update([ready], now: now) == nil)
        #expect(watch.update([start], now: now) == .start)
        #expect(watch.latest?.kind.message.contains("미확인") == true)
        #expect(candidate("데이터 다운로드 준비되었습니다")?.kind == .ready)
        #expect(watch.update([], now: now.addingTimeInterval(86_400)) == nil)
        #expect(watch.latest == nil)
    }

    @Test func invalidOrExpired() throws {
        let subject = "데이터 내보내기가 진행 중입니다"
        #expect(candidate(subject, domain: "mail.anthropic.com.example.com") == nil)
        #expect(candidate("인증 코드") == nil)
        #expect(candidate(subject + " 123456") == nil)
        #expect(candidate(subject, id: "") == nil)
        var watch = RecallMailWatch(account: "allowed", since: now)
        let wrong = try #require(candidate(subject, account: "other"))
        let old = try #require(candidate(subject, age: 86_400))
        let future = try #require(candidate(subject, age: -1))
        #expect(watch.update([wrong, old, future], now: now) == nil)
        #expect(watch.latest == nil)
        let valid = try #require(candidate(subject))
        var later = RecallMailWatch(account: "allowed", since: now.addingTimeInterval(1))
        #expect(later.update([valid], now: now.addingTimeInterval(2)) == nil)
    }

    @Test func delayedCandidateCannotReplaceNewerNotice() throws {
        var watch = RecallMailWatch(account: "allowed", since: now.addingTimeInterval(-20))
        let newer = try #require(candidate("Your Claude data export is ready"))
        let delayed = try #require(candidate("Your Claude data export has started", id: "B", age: 10))
        #expect(watch.update([newer], now: now) == .ready)
        #expect(watch.update([delayed], now: now) == nil)
        #expect(watch.latest?.digestHex == "559aead08264d5795d3909718cdd05abd49572e84fe55590eef31a88a08fdffd")
    }

    @Test func watchWindowAndConflictingIDs() throws {
        let subject = "Your Claude data export is ready"
        let ready = try #require(candidate(subject))
        let start = try #require(candidate("Your Claude data export has started"))
        let delayed = try #require(candidate(subject, id: "B", age: 1))
        var watch = RecallMailWatch(account: "allowed", since: now)
        #expect(watch.update([delayed, ready, start], now: now) == nil)
        #expect(watch.latest == nil)
        #expect(watch.update([ready], now: now) == nil)
        var other = RecallMailWatch(account: "allowed", since: now)
        #expect(other.update([ready], now: now) == .ready)
        #expect(other.update([start], now: now) == nil)
        #expect(other.latest == nil)
        let fresh = try #require(candidate(subject, id: "C"))
        #expect(other.update([fresh], now: now.addingTimeInterval(86_400)) == nil)
        #expect(other.latest == nil)
        #expect(candidate(subject, id: "hidden\u{0}id") == nil)
        #expect(RecallMailCandidate(account: "allowed", sender: "x,y@" + "anthropic.com",
            subject: subject, messageID: "M", sent: now, received: now) == nil)
    }

    @Test func mailboxSelection() {
        #expect(RecallMailReader.mailboxLiteral("서비스 소식") == "\"서비스 소식\"")
        #expect(RecallMailReader.mailboxLiteral("INBOX\"\nend tell") == nil)
        #expect(RecallMailReader.mailboxLiteral("\\") == nil)
        #expect(!RecallMailReader.validID("id\""))
    }

    private struct Reader: RecallMailReading {
        func accounts() async throws -> [RecallMailAccount] {
            [RecallMailAccount(id: "A", name: "Test")]
        }
        func candidates(account: String, mailbox: String, since: Date) async throws -> [RecallMailCandidate] {
            #expect(account == "A" && mailbox == "서비스 소식")
            let row = try #require(RecallMailCandidate(account: account, sender: "export@" + "mail.anthropic.com",
                subject: "데이터가 다운로드 준비되었습니다", messageID: "M", sent: since, received: since))
            return [row, row]
        }
    }

    @MainActor private final class Notices: NotificationControlling {
        var messages: [String] = []
        func authorizationStatus() async -> NotificationAuthorization { .authorized }
        func requestAuthorization() async -> NotificationAuthorization { .authorized }
        func post(_ notice: SystemNotice) async { messages.append(notice.body) }
        func openSystemSettings() {}
    }

    @MainActor @Test func scheduledPulseAndModeChange() async throws {
        for due in [false, true] {
            let notices = Notices()
            let monitor = RecallMailMonitor(center: NotificationCenter(), reader: Reader(), notifications: notices)
            defer { monitor.stop() }
            monitor.load()
            await monitor.operation?.value
            monitor.selected = "A"
            monitor.mailbox = "서비스 소식"
            var pulses = 0
            var events: [String] = []
            monitor.start(cronPulse: { pulses += 1; return due }) { kind, digest, sent in
                #expect(digest.count == 64 && digest == digest.lowercased())
                #expect(sent <= Date())
                events.append(kind)
            }
            monitor.start()
            let pending = try #require(monitor.operation)
            for _ in 0..<100 where pulses == 0 || (due && notices.messages.isEmpty) {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(pulses == 1)
            #expect(events == (due ? ["ready"] : []))
            #expect(notices.messages.count == (due ? 1 : 0))
            monitor.checkMode(scheduled: true)
            #expect(!pending.isCancelled)
            monitor.checkMode(scheduled: false)
            await pending.value
            #expect(pending.isCancelled && monitor.operation == nil)
        }
    }

    @MainActor @Test func revokeWhileHidden() async throws {
        let center = NotificationCenter()
        for event in [Notification.Name.recallSessionChanged, .recallPermissionChanged] {
            let notices = Notices()
            let monitor = RecallMailMonitor(center: center, reader: Reader(), notifications: notices)
            monitor.start()
            #expect(monitor.operation == nil)
            monitor.load()
            await monitor.operation?.value
            monitor.selected = "A"
            monitor.mailbox = "서비스 소식"
            monitor.background = true
            monitor.start()
            monitor.dismiss()
            let pending = try #require(monitor.operation)
            for _ in 0..<100 where notices.messages.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            #expect(notices.messages == [RecallMailCandidate.Kind.ready.message])
            center.post(name: event, object: nil)
            #expect(pending.isCancelled && monitor.operation == nil)
            #expect(monitor.selected.isEmpty && !monitor.background && monitor.mailbox == "INBOX")
        }
    }
}
