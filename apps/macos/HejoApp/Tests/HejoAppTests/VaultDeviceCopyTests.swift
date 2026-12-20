import AppKit
import Testing
@testable import HejoApp

@MainActor
struct VaultDeviceCopyTests {
    private let key = VaultDeviceKey(
        fingerprint: String(repeating: "0123456789abcdef", count: 4),
        publicKey: Data([0x04] + Array(repeating: UInt8(0xfb), count: 64)).base64EncodedString()
    )

    @Test func failedWriteReturnsFalseForEachField() {
        for field in [VaultDeviceCopy.publicKey, .fingerprint] {
            var attempted: [String] = []
            let copied = field.copy(key) { value in
                attempted.append(value)
                return false
            }
            #expect(!copied)
            #expect(attempted == [field == .publicKey ? key.publicKey : key.fingerprint])
        }
    }

    @Test func copiesExactValuesAndReplacesPreviousContents() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }

        #expect(VaultDeviceCopy.publicKey.copy(key, to: board))
        let publicKey = try #require(board.string(forType: .string))
        #expect(publicKey == key.publicKey)
        #expect(publicKey.hasSuffix("="))
        #expect(publicKey.rangeOfCharacter(from: .whitespacesAndNewlines) == nil)

        #expect(VaultDeviceCopy.fingerprint.copy(key, to: board))
        let fingerprint = try #require(board.string(forType: .string))
        #expect(fingerprint == key.fingerprint)
        #expect(fingerprint.rangeOfCharacter(from: .whitespacesAndNewlines) == nil)
    }
}
