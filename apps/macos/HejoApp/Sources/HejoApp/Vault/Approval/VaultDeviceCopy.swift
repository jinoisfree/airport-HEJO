import AppKit

enum VaultDeviceCopy: String, Equatable {
    case publicKey, fingerprint

    @MainActor
    func copy(_ key: VaultDeviceKey, to board: NSPasteboard = .general) -> Bool {
        copy(key) { value in
            board.clearContents()
            return board.setString(value, forType: .string)
        }
    }

    @MainActor
    func copy(_ key: VaultDeviceKey, write: (String) -> Bool) -> Bool {
        switch self {
        case .publicKey: return write(key.publicKey)
        case .fingerprint: return write(key.fingerprint)
        }
    }
}
