import Foundation
import Testing
@testable import HejoApp

@MainActor
private final class FakeKeys: StudioKeyStore {
    var values: [StudioAccount: Data] = [:]
    func contains(_ account: StudioAccount) -> Bool { values[account] != nil }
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
    var sustainedProtections: Set<StudioLoginProtection> { locked ? protections : [] }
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
