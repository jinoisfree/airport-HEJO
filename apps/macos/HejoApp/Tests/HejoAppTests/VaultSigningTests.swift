import CryptoKit
import Foundation
import HejoCore
import os
import Testing
@testable import HejoApp

struct VaultSigningTests {
    private struct MemoryKeys: VaultSigningStorage {
        var key: P256.Signing.PrivateKey?
        var confirm: @Sendable () throws -> Void = {}

        func read() throws -> Data? { key?.publicKey.x963Representation }

        mutating func insertNewKey() throws -> Data {
            let new = P256.Signing.PrivateKey()
            key = new
            return new.publicKey.x963Representation
        }

        func publicKey(for reference: Data) throws -> P256.Signing.PublicKey {
            try P256.Signing.PublicKey(x963Representation: reference)
        }

        func confirmAndSign(_ message: Data, using reference: Data, reason: String) throws -> P256.Signing.ECDSASignature {
            guard let key, key.publicKey.x963Representation == reference else { throw VaultSigningError.unavailable }
            try confirm()
            return try key.signature(for: message)
        }
    }

    private func request(_ device: String, server: String = "example.com", expires: Int = 160) -> VaultChallenge {
        VaultChallenge(server: server, device: device, session: "login", head: "atlas",
                       profile: "worker", requester: "topic", action: "lock", manager: "bitwarden",
                       id: "request", nonce: "challenge", expires: expires)
    }

    @Test func explicitCreationPreservesExistingKey() async throws {
        let signer = VaultDeviceSigner(storage: MemoryKeys(), now: { 100 })
        #expect(try await signer.currentKey() == nil)
        await #expect(throws: VaultSigningError.self) {
            try await signer.sign(request("missing"), decision: "approve")
        }
        #expect(try await signer.currentKey() == nil)
        let key = try await signer.createKey()
        #expect(try await signer.currentKey() == key)
        #expect(try await signer.createKey() == key)
        let bytes = try #require(Data(base64Encoded: key.publicKey))
        #expect(bytes.count == 65 && bytes.first == 4)
        #expect(key.fingerprint == SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
    }

    @Test func registrationOnlySignsTheDeviceCheck() async throws {
        let key = P256.Signing.PrivateKey()
        let signer = VaultDeviceSigner(storage: MemoryKeys(key: key))
        let fingerprint = try await signer.createKey().fingerprint
        let nonce = String(repeating: "ab01", count: 16)
        let result = try await signer.signRegistration(nonce: nonce, fingerprint: fingerprint)
        let signature = try P256.Signing.ECDSASignature(derRepresentation: #require(Data(base64Encoded: result)))
        let message = Data("HEJO-Vault-device-check-v1\n\(fingerprint)\n\(nonce)".utf8)
        let enrollment = Data("HEJO-Vault-device-enroll-v1\n\(fingerprint)\n\(nonce)".utf8)
        let proof = try await signer.signEnrollment(nonce: nonce, fingerprint: fingerprint)
        let signed = try P256.Signing.ECDSASignature(derRepresentation: #require(Data(base64Encoded: proof)))
        let approval = try request(fingerprint).signingData(decision: "approve")
        #expect(key.publicKey.isValidSignature(signed, for: enrollment))
        #expect(!key.publicKey.isValidSignature(signed, for: message))
        #expect(!key.publicKey.isValidSignature(signed, for: approval))
        #expect(!key.publicKey.isValidSignature(signature, for: enrollment))
        #expect(key.publicKey.isValidSignature(signature, for: message))
        #expect(!key.publicKey.isValidSignature(signature, for: approval))
    }

    @Test func replacementRequiresCurrentKeyAndFreshRegistrationCode() async throws {
        let previous = P256.Signing.PrivateKey()
        let current = P256.Signing.PrivateKey()
        let oldSigner = VaultDeviceSigner(storage: MemoryKeys(key: previous))
        let signer = VaultDeviceSigner(storage: MemoryKeys(key: current))
        let retired = try await oldSigner.createKey().fingerprint
        let device = try await signer.createKey().fingerprint
        let oldCode = String(repeating: "a", count: 64)
        let code = String(repeating: "b", count: 64)
        await #expect(throws: VaultSigningError.invalidChallenge) {
            try await oldSigner.signRegistration(nonce: code, fingerprint: device)
        }
        await #expect(throws: VaultSigningError.invalidChallenge) {
            try await signer.signRegistration(nonce: code, fingerprint: retired)
        }
        let message = Data("HEJO-Vault-device-check-v1\n\(device)\n\(code)".utf8)
        for nonce in [oldCode, code] {
            let response = try await signer.signRegistration(nonce: nonce, fingerprint: device)
            let bytes = try #require(Data(base64Encoded: response))
            let signature = try P256.Signing.ECDSASignature(derRepresentation: bytes)
            let valid = current.publicKey.isValidSignature(signature, for: message)
            #expect(valid == (nonce == code))
            #expect(!previous.publicKey.isValidSignature(signature, for: message))
        }
    }

    @Test func registrationRequiresExistingMatchingKeyAndConfirmation() async throws {
        let signer = VaultDeviceSigner(storage: MemoryKeys(confirm: { throw CancellationError() }))
        let nonce = String(repeating: "1", count: 64)
        await #expect(throws: VaultSigningError.invalidChallenge) {
            try await signer.signRegistration(nonce: nonce, fingerprint: nonce)
        }
        #expect(try await signer.currentKey() == nil)
        let fingerprint = try await signer.createKey().fingerprint
        for (code, device) in [(nonce, nonce), ("", fingerprint), (nonce + "a", fingerprint),
                               (String(nonce.dropLast()) + "\n", fingerprint)] {
            await #expect(throws: VaultSigningError.invalidChallenge) {
                try await signer.signRegistration(nonce: code, fingerprint: device)
            }
        }
        await #expect(throws: CancellationError.self) {
            try await signer.signRegistration(nonce: nonce, fingerprint: fingerprint)
        }
        await #expect(throws: CancellationError.self) {
            try await signer.signEnrollment(nonce: nonce, fingerprint: fingerprint)
        }
    }

    @Test func bothDeviceActionsRejectMalformedCodesBeforeConfirmation() async throws {
        let signer = VaultDeviceSigner(storage: MemoryKeys(confirm: { throw CancellationError() }))
        let device = try await signer.createKey().fingerprint
        for suffix in ["A", "g", " ", "\n", "０", "ab", ""] {
            let nonce = String(repeating: "f", count: 63) + suffix
            await #expect(throws: VaultSigningError.invalidChallenge) {
                try await signer.signEnrollment(nonce: nonce, fingerprint: device)
            }
            await #expect(throws: VaultSigningError.invalidChallenge) {
                try await signer.signRegistration(nonce: nonce, fingerprint: device)
            }
        }
    }

    @Test func bindsDeviceServerAndDecision() async throws {
        let key = P256.Signing.PrivateKey()
        let signer = VaultDeviceSigner(storage: MemoryKeys(key: key), now: { 100 })
        let fingerprint = try await signer.createKey().fingerprint
        let challenge = request(fingerprint)
        for decision in ["approve", "deny"] {
            let result = try await signer.sign(challenge, decision: decision)
            let data = try #require(Data(base64Encoded: result))
            let signature = try P256.Signing.ECDSASignature(derRepresentation: data)
            let message = try challenge.signingData(decision: decision)
            let changed = try request(fingerprint, server: "localhost").signingData(decision: decision)
            let reversed = try challenge.signingData(decision: decision == "approve" ? "deny" : "approve")
            let valid = key.publicKey.isValidSignature(signature, for: message)
            let changedServer = key.publicKey.isValidSignature(signature, for: changed)
            let changedDecision = key.publicKey.isValidSignature(signature, for: reversed)
            let changedDevice = P256.Signing.PrivateKey().publicKey.isValidSignature(signature, for: message)
            #expect(valid)
            #expect(!changedServer)
            #expect(!changedDecision)
            #expect(!changedDevice)
        }
    }

    @Test func discardsSignatureIfConfirmationTakesTooLong() async throws {
        let seconds = OSAllocatedUnfairLock(initialState: 100)
        let storage = MemoryKeys(confirm: { seconds.withLock { $0 = 160 } })
        let signer = VaultDeviceSigner(storage: storage, now: { seconds.withLock { $0 } })
        let key = try await signer.createKey()
        await #expect(throws: VaultSigningError.invalidChallenge) {
            try await signer.sign(request(key.fingerprint), decision: "approve")
        }
    }

    @Test func validatesBeforeConfirmationAndNeverBypassesCancellation() async throws {
        let storage = MemoryKeys(confirm: { throw CancellationError() })
        let signer = VaultDeviceSigner(storage: storage, now: { 100 })
        let key = try await signer.createKey()
        for challenge in [request(String(repeating: "0", count: 64)), request(key.fingerprint, expires: 100),
                          request(key.fingerprint, expires: 161)] {
            await #expect(throws: VaultSigningError.invalidChallenge) {
                try await signer.sign(challenge, decision: "approve")
            }
        }
        for decision in ["approve", "deny"] {
            await #expect(throws: CancellationError.self) {
                try await signer.sign(request(key.fingerprint), decision: decision)
            }
        }
        #expect(try await signer.currentKey() == key)
    }
}

extension VaultSigningTests {
    @Test func signedUnlockIsBoundToDeviceAndDecision() async throws {
        let key = P256.Signing.PrivateKey()
        let signer: any VaultSigner = VaultDeviceSigner(storage: MemoryKeys(key: key), now: { 100 })
        let device = try await signer.createKey().fingerprint
        func item(_ fingerprint: String, expires: Int, scope: String = "profile", lease: Double = 0) throws -> VaultChallengeV2 {
            let request: [String: JSONValue] = [
                "server": .string("example.com"), "device": .string(fingerprint), "session": .string("sample"),
                "head": .string("atlas"), "profile": .string("worker"), "requester": .string("worker"),
                "topicRef": .string("topic"), "deliveryRef": .string("delivery"), "generation": .number(1),
                "sourceRef": .string("call"), "action": .string("vault.unlock"), "manager": .string("bitwarden"),
                "id": .string("request"), "scope": .string(scope), "leaseSeconds": .number(lease),
                "nonce": .string("sample"), "expires": .number(Double(expires))
            ]
            return try JSONDecoder().decode(VaultChallengeV2.self, from: JSONEncoder().encode(request))
        }
        let challenge = try item(device, expires: 160)
        #expect(throws: (any Error).self) { try item(device, expires: 160, scope: "session") }
        #expect(throws: (any Error).self) { try item(device, expires: 160, lease: 60) }
        let signed = try await signer.signV2(challenge, decision: "approve")
        let signature = try P256.Signing.ECDSASignature(derRepresentation: #require(Data(base64Encoded: signed)))
        #expect(try key.publicKey.isValidSignature(signature, for: challenge.signingData(decision: "approve")))
        #expect(try !key.publicKey.isValidSignature(signature, for: challenge.signingData(decision: "deny")))
        for bad in try [item("other", expires: 160), item(device, expires: 100), item(device, expires: 161)] {
            await #expect(throws: VaultSigningError.self) { try await signer.signV2(bad, decision: "approve") }
        }
    }

    @Test func paymentExecuteIsSignedOnlyWithDisplayableTerms() async throws {
        let key = P256.Signing.PrivateKey()
        let reasons = OSAllocatedUnfairLock(initialState: [String]())
        struct Recording: VaultSigningStorage {
            var inner: P256.Signing.PrivateKey
            let reasons: OSAllocatedUnfairLock<[String]>
            func read() throws -> Data? { inner.publicKey.x963Representation }
            mutating func insertNewKey() throws -> Data { inner.publicKey.x963Representation }
            func publicKey(for reference: Data) throws -> P256.Signing.PublicKey {
                try P256.Signing.PublicKey(x963Representation: reference)
            }
            func confirmAndSign(_ message: Data, using reference: Data, reason: String) throws -> P256.Signing.ECDSASignature {
                reasons.withLock { $0.append(reason) }
                return try inner.signature(for: message)
            }
        }
        let signer: any VaultSigner = VaultDeviceSigner(storage: Recording(inner: key, reasons: reasons), now: { 100 })
        let device = try await signer.createKey().fingerprint
        func item(operation: String = "execute", currency: String = "KRW") throws -> VaultChallengeV2 {
            let execute = operation == "execute"
            let fields: [String: Any] = [
                "server": "example.com", "device": device, "session": "session", "head": "atlas", "profile": "worker",
                "requester": "topic", "topicRef": "t", "deliveryRef": "delivery", "generation": 1, "sourceRef": "source",
                "action": "payment.use", "manager": "bitwarden", "id": "request", "nonce": "n", "expires": 160,
                "origin": "https://example.com", "instrumentRef": "opaque-card", "last4": "1234",
                "operation": operation, "targetDigest": String(repeating: "a", count: 64),
                "pendingRef": execute ? "pending" : "", "payee": execute ? "merchant" : "",
                "product": execute ? "item" : "", "currency": execute ? currency : "", "amountMinor": execute ? "49000" : ""
            ]
            return try JSONDecoder().decode(VaultChallengeV2.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        let challenge = try item()
        let signed = try await signer.signV2(challenge, decision: "approve")
        let signature = try P256.Signing.ECDSASignature(derRepresentation: #require(Data(base64Encoded: signed)))
        #expect(try key.publicKey.isValidSignature(signature, for: challenge.signingData(decision: "approve")))
        #expect(reasons.withLock { $0.last?.contains("결제 승인") == true && $0.last?.contains("merchant") == true })
        // 카드 입력과 표시할 수 없는 거래는 승인 서명을 만들지 않는다. 거절은 가능하다.
        for bad in try [item(operation: "fill"), item(currency: "XYZ")] {
            await #expect(throws: VaultSigningError.self) { try await signer.signV2(bad, decision: "approve") }
            _ = try await signer.signV2(bad, decision: "deny")
        }
    }

    @Test func consentIsSignedInContractOrderWithSiteAndCardReason() async throws {
        let key = P256.Signing.PrivateKey()
        let reasons = OSAllocatedUnfairLock(initialState: [String]())
        let messages = OSAllocatedUnfairLock(initialState: [Data]())
        struct Recording: VaultSigningStorage {
            var inner: P256.Signing.PrivateKey
            let reasons: OSAllocatedUnfairLock<[String]>
            let messages: OSAllocatedUnfairLock<[Data]>
            func read() throws -> Data? { inner.publicKey.x963Representation }
            mutating func insertNewKey() throws -> Data { inner.publicKey.x963Representation }
            func publicKey(for reference: Data) throws -> P256.Signing.PublicKey {
                try P256.Signing.PublicKey(x963Representation: reference)
            }
            func confirmAndSign(_ message: Data, using reference: Data, reason: String) throws -> P256.Signing.ECDSASignature {
                reasons.withLock { $0.append(reason) }
                messages.withLock { $0.append(message) }
                return try inner.signature(for: message)
            }
        }
        let signer: any VaultSigner = VaultDeviceSigner(
            storage: Recording(inner: key, reasons: reasons, messages: messages), now: { 100 })
        let device = try await signer.createKey().fingerprint
        let digest = String(repeating: "ab", count: 32)
        let fields: [String: Any] = [
            "server": "s", "device": device, "session": "session", "head": "atlas", "profile": "beta",
            "requester": "직원", "topicRef": "topic", "deliveryRef": "delivery", "generation": 1, "sourceRef": "call",
            "action": "vault.consent", "manager": "local", "id": String(repeating: "b", count: 64),
            "origin": "https://example.com", "label": "개인 카드", "screenDigest": digest, "screen": NSNull(),
            "nonce": String(repeating: "c", count: 64), "expires": 160,
        ]
        let challenge = try JSONDecoder().decode(VaultChallengeV2.self, from: JSONSerialization.data(withJSONObject: fields))
        #expect(VaultDeviceSigner.approvable(challenge))
        let signed = try await signer.signV2(challenge, decision: "approve")
        let signature = try P256.Signing.ECDSASignature(derRepresentation: #require(Data(base64Encoded: signed)))
        let message = try #require(messages.withLock { $0.last })
        #expect(key.publicKey.isValidSignature(signature, for: message))
        #expect(try !key.publicKey.isValidSignature(signature, for: challenge.signingData(decision: "deny")))
        #expect(reasons.withLock { $0.last } == "https://example.com에 '개인 카드' 카드 입력 허용")
        // 계약 순서: 공통 필드, 유형별 origin·label·screenDigest, decision·nonce·expires. 값마다 4바이트 빅엔디언 길이 접두.
        var expected = Data()
        for value in ["HEJO-Vault-v2", "s", device, "session", "atlas", "beta", "직원", "topic", "delivery", "1", "call",
                      "vault.consent", "local", String(repeating: "b", count: 64),
                      "https://example.com", "개인 카드", digest,
                      "approve", String(repeating: "c", count: 64), "160"] {
            var length = UInt32(value.utf8.count).bigEndian
            withUnsafeBytes(of: &length) { expected.append(contentsOf: $0) }
            expected.append(contentsOf: value.utf8)
        }
        #expect(message == expected)
        #expect(try challenge.signingData(decision: "approve") == expected)
        // 거절도 같은 규칙으로 서명한다. 비밀 입력 단계는 없다.
        _ = try await signer.signV2(challenge, decision: "deny")
        #expect(reasons.withLock { $0.last }?.contains("거절") == true)
        #expect(reasons.withLock { $0.allSatisfy { !$0.contains(digest) } })
    }
}
