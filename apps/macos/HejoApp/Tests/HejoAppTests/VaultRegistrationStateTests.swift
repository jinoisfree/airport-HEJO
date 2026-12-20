import Foundation
import Testing
@testable import HejoApp

@MainActor
struct VaultRegistrationStateTests {
    private let key = VaultDeviceKey(fingerprint: "device", publicKey: "public")
    private let nonce = String(repeating: "a90f", count: 16)

    private struct Signer: VaultRegistrationSigner {
        let sign: @MainActor @Sendable (String, String, Bool) async throws -> String
        func signRegistration(nonce: String, fingerprint: String) async throws -> String {
            try await sign(nonce, fingerprint, false)
        }
        func signEnrollment(nonce: String, fingerprint: String) async throws -> String {
            try await sign(nonce, fingerprint, true)
        }
    }

    @Test(arguments: [true, false])
    func validatesThenRoutesTrimmedCode(enrolling: Bool) async {
        var calls = 0
        let state = VaultRegistrationState(signer: Signer { code, device, mode in
            calls += 1
            #expect(code == nonce)
            #expect(device == key.fingerprint)
            #expect(mode == enrolling)
            return "proof"
        })
        for invalid in ["", nonce.uppercased(), nonce + "a", String(nonce.dropLast()), nonce + "\n2"] {
            state.code = invalid
            #expect(!state.canSign)
            await state.sign(key: key, enrolling: enrolling)
        }
        #expect(calls == 0)
        state.code = " \n" + nonce + "\t"
        #expect(state.canSign)
        await state.sign(key: key, enrolling: enrolling)
        #expect(state.proof == "proof")
        #expect(state.code.isEmpty)
        #expect(!state.busy)
        #expect(calls == 1)
        state.reset()
        #expect(state.proof == nil && state.status == nil)
    }

    @Test(arguments: [59, 60])
    func authenticationConsumesDisplayTime(seconds: Int) async {
        let start = ContinuousClock.now
        var instant = start
        let state = VaultRegistrationState(signer: Signer { _, _, _ in
            instant = start.advanced(by: .seconds(seconds))
            return "proof"
        }, now: { instant })
        state.code = nonce
        await state.sign(key: key, enrolling: true)
        #expect(state.proof == (seconds < 60 ? "proof" : nil))
        instant = start.advanced(by: .seconds(60))
        #expect(state.proof == nil)
        state.discardExpired()
        #expect(state.status?.contains("시간") == true)
    }

    @Test func cancellationAndFailuresAreDistinctAndClearInput() async {
        var messages = Set<String>()
        let failures: [any Error] = [CancellationError(), VaultSigningError.confirmationFailed,
                                    VaultSigningError.invalidChallenge, VaultSigningError.unavailable]
        for failure in failures {
            let state = VaultRegistrationState(signer: Signer { _, _, _ in throw failure })
            state.code = nonce
            await state.sign(key: key, enrolling: false)
            if let status = state.status { messages.insert(status) }
            #expect(state.code.isEmpty && state.proof == nil && !state.busy)
        }
        #expect(messages.count == failures.count)
    }

    @Test func resetInvalidatesLateResultAndBlocksDuplicateWhileBusy() async {
        let (started, event) = AsyncStream<Void>.makeStream()
        var pending: CheckedContinuation<String, Never>?
        var calls = 0
        let state = VaultRegistrationState(signer: Signer { _, _, _ in
            calls += 1
            if calls > 1 { return "fresh" }
            return await withCheckedContinuation {
                pending = $0
                event.yield()
                event.finish()
            }
        })
        state.code = nonce
        let first = Task { await state.sign(key: key, enrolling: true) }
        for await _ in started { break }
        state.code = nonce
        await state.sign(key: key, enrolling: false)
        #expect(calls == 1 && state.busy)
        state.reset()
        state.code = nonce
        await state.sign(key: key, enrolling: false)
        pending?.resume(returning: "stale")
        await first.value
        #expect(state.proof == "fresh")
        state.reset()
    }
}
