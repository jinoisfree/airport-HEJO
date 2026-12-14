import Darwin
import Foundation
import Security

/// 연결된 상대 프로세스를 확인한다. 실패하면 오류를 내고 호출 쪽은 아무것도 실행하지 않는다.
package protocol StudioPeerVerifier: Sendable {
    func verify(_ fd: Int32) throws
}

extension StudioPeerPin: StudioPeerVerifier {}

/// 같은 사용자이면서 지금 실행 중인 이 프로세스와 같은 서명(cdhash)으로 실행 중인 상대만 받는다.
/// 작업 소켓의 양쪽(작업 VM을 소유한 헬퍼와 도구 중계 헬퍼)은 같은 서명 실행 파일이다.
package struct StudioSignaturePeer: StudioPeerVerifier {
    private enum Failure: Error { case unsigned, untrustedPeer }
    private let requirement: String

    package init() throws {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCheckValidity(code, [], nil) == errSecSuccess,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation),
                                            &information) == errSecSuccess,
              let unique = (information as? [String: Any])?[kSecCodeInfoUnique as String] as? Data,
              unique.count == 20
        else { throw Failure.unsigned }
        requirement = "cdhash H\"\(unique.map { String(format: "%02x", $0) }.joined())\""
    }

    package func verify(_ fd: Int32) throws {
        var address = sockaddr_storage()
        var length = socklen_t(MemoryLayout.size(ofValue: address))
        let status = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(fd, $0, &length) }
        }
        var uid = uid_t.max
        var gid = gid_t.max
        guard status == 0, address.ss_family == AF_UNIX,
              getpeereid(fd, &uid, &gid) == 0, uid == geteuid() else { throw Failure.untrustedPeer }
        var token = Data(count: 32)
        var size = socklen_t(token.count)
        let result = token.withUnsafeMutableBytes { getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, $0.baseAddress, &size) }
        guard result == 0, size == 32 else { throw Failure.untrustedPeer }
        let attributes = [kSecGuestAttributeAudit as String: token] as CFDictionary
        var code: SecCode?
        var parsed: SecRequirement?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &parsed) == errSecSuccess, let parsed,
              SecCodeCheckValidity(code, [], parsed) == errSecSuccess
        else { throw Failure.untrustedPeer }
    }
}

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
