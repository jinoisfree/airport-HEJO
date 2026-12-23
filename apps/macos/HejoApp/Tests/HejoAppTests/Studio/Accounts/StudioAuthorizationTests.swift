import AppKit
import SwiftUI
import Testing
@testable import HejoApp

@MainActor
private final class FakeKeys: StudioKeyStore {
    var values: [StudioAccount: Data] = [:]
    var lookups: [StudioAccount] = []
    func contains(_ account: StudioAccount) -> Bool {
        lookups.append(account)
        return values[account] != nil
    }
    func insert(_ data: Data, for account: StudioAccount) { values[account] = data }
    func delete(_ account: StudioAccount) { values[account] = nil }
}

@MainActor
private final class FakeLogin: StudioLoginSession {
    var returnedByUser = false
    var windowClosed = false
    var valid = false
    var isolated = true
    var locked = false
    var presented = false
    var discarded = false
    var protections = Set(StudioLoginProtection.allCases)
    var cachedProtections: Set<StudioLoginProtection>?
    var checks = 0
    var sustainedProtections: Set<StudioLoginProtection> {
        checks += 1
        return cachedProtections ?? (locked ? protections : [])
    }
    var onVerify: (() -> Void)?
    var verificationRequested = false
    var instant = ContinuousClock.now
    func lockEphemeralSession() throws {
        guard isolated else { throw StudioAuthError.denied }
        locked = true
    }
    func presentToUser(_ account: StudioAccount) throws {
        guard locked else { throw StudioAuthError.denied }
        presented = true
    }
    func verified(_ account: StudioAccount, scopes: Set<String>) -> Bool {
        verificationRequested = true
        onVerify?()
        return valid
    }
    func closeAndDiscard() { discarded = true; locked = false }
}

@Suite @MainActor
struct StudioAuthorizationTests {
    let account = StudioAccount(serverID: "a", profile: "atlas", service: "reports")
    let other = StudioAccount(serverID: "a", profile: "nova", service: "reports")

    @Test func confirmationCanOnlyBeSubmittedOnceAndExpiresWithSelection() {
        let selection = UUID()
        let request = StudioAccountConfirmation(selection: selection, account: account,
            revision: 4, scopes: ["read"], action: .disconnect)
        var flow = StudioAccountFlow(pending: request)
        func current(_ selection: UUID, profile: String = "atlas", server: String = "a", revision: Int = 4) -> Bool {
            flow.isCurrent(request, selection: selection, profile: profile, serverID: server, revision: revision)
        }
        #expect(!current(selection))
        let first = flow.begin(request)
        let second = flow.begin(request)
        #expect(first && !second)
        #expect(current(selection))
        #expect(!current(selection, profile: "nova"))
        #expect(!current(selection, server: "b"))
        #expect(!current(selection, revision: 5))
        #expect(!current(UUID()))
        flow = StudioAccountFlow()
        #expect(!current(selection))
        let reopened = StudioAccountConfirmation(selection: selection, account: account,
            revision: 4, scopes: ["read"], action: .disconnect)
        flow.pending = reopened
        let staleClick = flow.begin(request)
        #expect(!staleClick)
        let submitted = flow.begin(reopened)
        #expect(submitted && !current(selection))
    }

    @Test func confirmationBindsVerifiedScopesAndRejectsLocalKeyAsConsent() throws {
        let session = FakeLogin()
        let auth = StudioAuthorization(store: FakeKeys(), makeSession: { session })
        let selection = UUID()
        let local = StudioAccountConfirmation(selection: selection, account: account,
            revision: 4, scopes: [], action: .localKey(stored: true))
        #expect(throws: StudioAuthError.denied) { try local.authorizedScopes(using: auth) }

        let login = try auth.begin(account, scopes: ["read"])
        let request = StudioAccountConfirmation(selection: selection, account: account,
            revision: 4, scopes: ["read"], action: .connect(login))
        session.returnedByUser = true
        session.windowClosed = true
        session.valid = true
        #expect(try request.authorizedScopes(using: auth) == ["read"])
        #expect(session.discarded)
        #expect(throws: StudioAuthError.denied) { try request.authorizedScopes(using: auth) }

        let revoke = StudioAccountConfirmation(selection: selection, account: account,
            revision: 4, scopes: ["read"], action: .disconnect)
        #expect(revoke.scopes == ["read"])
        #expect(try revoke.authorizedScopes(using: auth) == nil)

        let freshLogin = try auth.begin(account, scopes: ["read"])
        let expanded = StudioAccountConfirmation(selection: selection, account: account,
            revision: 4, scopes: ["read", "write"], action: .connect(freshLogin))
        #expect(throws: StudioAuthError.denied) { try expanded.authorizedScopes(using: auth) }
    }

    @Test func localOnly() throws {
        let keys = FakeKeys()
        let auth = StudioAuthorization(store: keys)
        #expect(!auth.supportsEGO)
        #expect(account.slot != other.slot)
        #expect(account.slot != StudioAccount(serverID: "b", profile: "atlas", service: "reports").slot)
        try auth.save(UUID().uuidString, account: account)
        #expect(try auth.hasKey(account))
        #expect(try !auth.hasKey(other))
        #expect(throws: StudioAuthError.denied) { try auth.begin(account, scopes: ["read"]) }
        try auth.revoke(account)
        #expect(keys.values.isEmpty)
    }

    @Test func activeLoginBlocksKeyAccessAndUnrelatedRevocation() throws {
        let keys = FakeKeys()
        let session = FakeLogin()
        let auth = StudioAuthorization(store: keys, makeSession: { session })
        try auth.save(UUID().uuidString, account: other)
        let original = keys.values
        let id = try auth.begin(account, scopes: ["read"])
        for target in [account, other] {
            #expect(throws: StudioAuthError.denied) { try auth.hasKey(target) }
            #expect(throws: StudioAuthError.denied) { try auth.save(UUID().uuidString, account: target) }
        }
        #expect(throws: StudioAuthError.denied) { try auth.revoke(other) }
        #expect(keys.lookups.isEmpty)
        #expect(keys.values == original)
        #expect(try !auth.checkpoint(id))
        auth.cancel()
        #expect(try auth.hasKey(other))
    }

    @Test func checkpointRequiresBothReturnAndClosureBeforeVerification() throws {
        for returnedFirst in [true, false] {
            let session = FakeLogin()
            let auth = StudioAuthorization(store: FakeKeys(), makeSession: { session })
            let id = try auth.begin(account, scopes: ["read"])
            #expect(try !auth.checkpoint(id))
            session.returnedByUser = returnedFirst
            session.windowClosed = !returnedFirst
            #expect(try !auth.checkpoint(id))
            session.returnedByUser = true
            session.windowClosed = true
            #expect(try auth.checkpoint(id))
            #expect(!session.verificationRequested && !session.discarded)
            session.valid = true
            try auth.finish(id, account: account, scopes: ["read"])
            #expect(session.verificationRequested && session.discarded)
        }
    }

    @Test(arguments: StudioLoginProtection.allCases)
    func checkpointDiscardsSessionOnProtectionLoss(_ protection: StudioLoginProtection) throws {
        let session = FakeLogin()
        let auth = StudioAuthorization(store: FakeKeys(), makeSession: { session })
        let id = try auth.begin(account, scopes: ["read"])
        session.protections.remove(protection)
        #expect(throws: StudioAuthError.denied) { try auth.checkpoint(id) }
        #expect(session.discarded && !session.verificationRequested)
    }

    @Test func cancelledCheckpointCannotDiscardNewAttempt() throws {
        let first = FakeLogin()
        let second = FakeLogin()
        let auth = StudioAuthorization(store: FakeKeys(), makeSession: { first.discarded ? second : first })
        let oldID = try auth.begin(account, scopes: ["read"])
        auth.cancel()
        let newID = try auth.begin(account, scopes: ["read"])
        #expect(throws: StudioAuthError.denied) { try auth.checkpoint(oldID) }
        #expect(second.locked && !second.discarded)
        second.returnedByUser = true
        second.windowClosed = true
        second.valid = true
        #expect(try auth.checkpoint(newID))
        try auth.finish(newID, account: account, scopes: ["read"])
        #expect(second.verificationRequested && second.discarded)
    }

    @Test func cancellationDuringSuccessfulVerificationDeniesConnection() throws {
        let session = FakeLogin()
        let auth = StudioAuthorization(store: FakeKeys(), makeSession: { session })
        let id = try auth.begin(account, scopes: ["read"])
        session.returnedByUser = true
        session.windowClosed = true
        session.valid = true
        // 취소 직전의 보호 상태를 중계가 계속 보고해도 취소한 시도는 무효다.
        session.cachedProtections = session.sustainedProtections
        session.onVerify = { [weak auth] in auth?.cancel() }
        #expect(throws: StudioAuthError.denied) { try auth.finish(id, account: account, scopes: ["read"]) }
        #expect(session.verificationRequested && session.discarded)
    }

    @Test func isolationFailurePreventsPresentation() {
        let session = FakeLogin()
        session.isolated = false
        let auth = StudioAuthorization(store: FakeKeys(), makeSession: { session })
        #expect(throws: StudioAuthError.denied) { try auth.begin(account, scopes: ["read"]) }
        #expect(!session.presented && session.discarded)
    }

    @Test func missingProtectionBlocksPresentationAndServiceVerification() throws {
        for protection in StudioLoginProtection.allCases {
            let before = FakeLogin()
            before.protections.remove(protection)
            let blocked = StudioAuthorization(store: FakeKeys(), makeSession: { before })
            #expect(throws: StudioAuthError.denied) { try blocked.begin(account, scopes: ["read"]) }
            #expect(!before.presented && before.discarded)

            let during = FakeLogin()
            let auth = StudioAuthorization(store: FakeKeys(), makeSession: { during })
            let id = try auth.begin(account, scopes: ["read"])
            during.protections.remove(protection)
            during.returnedByUser = true
            during.windowClosed = true
            during.valid = true
            #expect(throws: StudioAuthError.denied) { try auth.finish(id, account: account, scopes: ["read"]) }
            #expect(!during.verificationRequested && during.discarded)
        }
    }

    @Test func expirationDuringVerificationDeniesConnection() throws {
        let session = FakeLogin()
        let auth = StudioAuthorization(store: FakeKeys(), now: { session.instant }, makeSession: { session })
        let id = try auth.begin(account, scopes: ["read"])
        session.returnedByUser = true
        session.windowClosed = true
        session.valid = true
        session.onVerify = { [weak session] in session?.instant += .seconds(180) }
        #expect(throws: StudioAuthError.denied) { try auth.finish(id, account: account, scopes: ["read"]) }
        #expect(session.verificationRequested && session.discarded)
    }

    @Test func handoff() throws {
        for mode in ["cancel", "expire", "missing", "open", "unverified", "other", "revoke", "valid"] {
            let session = FakeLogin()
            let auth = StudioAuthorization(store: FakeKeys(), now: { session.instant }, makeSession: { session })
            let id = try auth.begin(account, scopes: ["read"])
            #expect(session.locked && session.presented)
            #expect(throws: StudioAuthError.denied) { try auth.begin(other, scopes: ["read"]) }
            session.returnedByUser = mode != "missing"
            session.windowClosed = mode != "open"
            session.valid = mode != "unverified"
            if mode == "cancel" { auth.cancel() }
            if mode == "expire" { session.instant += .seconds(180) }
            if mode == "revoke" { try auth.revoke(account) }
            if mode == "valid" {
                try auth.finish(id, account: account, scopes: ["read"])
            } else {
                #expect(throws: StudioAuthError.denied) {
                    try auth.finish(id, account: mode == "other" ? other : account, scopes: ["read"])
                }
            }
            #expect(session.discarded)
            #expect(throws: StudioAuthError.denied) { try auth.finish(id, account: account, scopes: ["read"]) }
        }
    }
}

@MainActor
@Suite(.serialized, .oneWindow)
struct StudioAccountSheetTests {
    @MainActor private final class Harness {
        var draft = ""
        var cancelled = false
        var interrupted = false
        var submitted = false
        let keys = FakeKeys()
        let session = FakeLogin()
        lazy var auth = StudioAuthorization(store: keys, makeSession: { [session] in session })
        let account = StudioAccount(serverID: "test", profile: "atlas", service: "reports")

        @MainActor func show(_ action: StudioAccountConfirmation.Action) -> NSWindow {
            if !NSApplication.shared.isRunning { NSApplication.shared.finishLaunching() }
            let request = StudioAccountConfirmation(selection: UUID(), account: account,
                revision: 1, scopes: ["read"], action: action)
            let sheet = StudioAccountSheet(request: request, auth: auth, busy: false,
                key: Binding(get: { self.draft }, set: { self.draft = $0 }),
                cancel: { self.cancelled = true }, interrupted: { self.interrupted = true },
                submit: { self.submitted = true })
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 340),
                                  styleMask: .titled, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: sheet)
            window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
            window.makeKeyAndOrderFront(nil)
            window.contentView?.layoutSubtreeIfNeeded()
            return window
        }
    }

    private func escape(_ window: NSWindow) throws {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        window.sendEvent(event)
    }

    // 기다림은 시트의 .task(메인 액터)가 돌 때까지다. 전체 병렬 실행에서는 다른 묶음의 동기 렌더링이 메인 액터를
    // 수 초씩 잡으므로 짧은 한도를 두지 않고 waitUntil 기본 한도(멈춤 방지용)를 쓴다. 시간 자체는 검증 대상이 아니다.
    @Test func lossDuringHandoffClosesWithoutUserSubmission() async throws {
        let h = Harness()
        let id = try h.auth.begin(h.account, scopes: ["read"])
        let window = h.show(.connect(id))
        defer { window.close() }
        h.session.protections.remove(.captureBlocked)
        let stopped = await waitUntil { h.interrupted }
        #expect(stopped && h.session.discarded)
        #expect(!h.session.verificationRequested && !h.submitted && h.keys.lookups.isEmpty)
    }

    @Test func returnDoesNotAutoSubmitAndEscapeDiscards() async throws {
        let h = Harness()
        let id = try h.auth.begin(h.account, scopes: ["read"])
        let window = h.show(.connect(id))
        defer { window.close() }
        h.session.returnedByUser = true
        h.session.windowClosed = true
        h.session.valid = true
        let initial = h.session.checks
        let polled = await waitUntil { h.session.checks > initial }
        try #require(polled)
        #expect(!h.submitted && !h.session.verificationRequested)
        try escape(window)
        let stopped = await waitUntil { h.cancelled }
        #expect(stopped && h.session.discarded)
        #expect(throws: StudioAuthError.denied) { try h.auth.finish(id, account: h.account, scopes: ["read"]) }
    }

    @Test func secureEntryIsClearedOnCancel() async throws {
        let h = Harness()
        let window = h.show(.localKey(stored: false))
        defer { window.close() }
        func field(_ view: NSView) -> NSSecureTextField? {
            if let secure = view as? NSSecureTextField { return secure }
            return view.subviews.compactMap { field($0) }.first
        }
        let content = try #require(window.contentView)
        let input = try #require(field(content))
        try #require(window.makeFirstResponder(input))
        let editor = try #require(input.currentEditor())
        editor.insertText(UUID().uuidString)
        let edited = await waitUntil { !h.draft.isEmpty }
        try #require(edited)
        try escape(window)
        let cleared = await waitUntil { h.cancelled && h.draft.isEmpty }
        #expect(cleared && !h.submitted && h.keys.values.isEmpty)
    }
}
