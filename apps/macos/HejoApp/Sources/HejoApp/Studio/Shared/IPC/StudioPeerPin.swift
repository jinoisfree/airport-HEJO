import Darwin
import Foundation
import Security

package struct StudioPeerPin: Sendable {
    private enum Failure: Error { case invalidPin, untrustedPeer }

    private let token: Data
    private let cdhash: String

    package init(token: Data, cdhash: String) throws {
        guard token.count == 32, token.contains(where: { $0 != 0 }), cdhash.utf8.count == 40,
              cdhash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw Failure.invalidPin }
        self.token = token
        self.cdhash = cdhash
    }

    package func verify(_ fd: Int32) throws {
        var address = sockaddr_storage()
        var length = socklen_t(MemoryLayout.size(ofValue: address))
        let status = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getpeername(fd, $0, &length)
            }
        }
        var uid = uid_t.max
        var gid = gid_t.max
        guard status == 0, address.ss_family == AF_UNIX,
              getpeereid(fd, &uid, &gid) == 0, uid == geteuid()
        else { throw Failure.untrustedPeer }

        var observed = Data(count: token.count)
        var size = socklen_t(observed.count)
        let result = observed.withUnsafeMutableBytes { bytes in
            getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, bytes.baseAddress, &size)
        }
        guard result == 0, size == token.count, observed == token else {
            throw Failure.untrustedPeer
        }

        try verifyRunningCode()
    }

    package func verifyRunningCode() throws {
        // 같은 감사 토큰으로 실행 중인 코드를 찾는다. PID만으로 재시도하지 않는다.
        let attributes = [kSecGuestAttributeAudit as String: token] as CFDictionary
        let expression = "cdhash H\"\(cdhash)\"" as CFString
        let flags = SecCSFlags()
        var code: SecCode?
        var requirement: SecRequirement?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, flags, &code) == errSecSuccess,
              let code,
              SecRequirementCreateWithString(expression, flags, &requirement) == errSecSuccess,
              let requirement,
              SecCodeCheckValidity(code, flags, requirement) == errSecSuccess
        else { throw Failure.untrustedPeer }
    }
}
