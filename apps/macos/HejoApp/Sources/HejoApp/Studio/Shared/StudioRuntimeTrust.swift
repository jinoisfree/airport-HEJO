import Darwin
import Foundation
import Security
import StudioIPC

enum StudioRuntimeTrust {
    /// 설정 창을 열거나 앱을 시작하는 것만으로 프로세스를 등록하지 않는다.
    @MainActor static func session() -> StudioConsentSession? {
        guard let record = try? StudioTrustRecord.load(), acceptsSelf(record),
              let pin = try? StudioPeerPin(token: record.pythonToken, cdhash: record.pythonHash),
              (try? pin.verifyRunningCode()) != nil else { return nil }
        let endpoint = StudioConsentEndpoint(directory: record.directory, serverID: record.serverID,
            peer: pin, stillTrusted: { (try? StudioTrustRecord.load()) == record })
        return StudioConsentSession(serverID: record.serverID, endpoint: endpoint)
    }

    static func acceptsSelf(_ record: StudioTrustRecord) -> Bool {
        var words = [integer_t](repeating: 0, count: 8)
        var count: mach_msg_type_number_t = 8
        guard task_info(mach_task_self_, task_flavor_t(TASK_AUDIT_TOKEN), &words, &count) == KERN_SUCCESS,
              count == 8, words.withUnsafeBytes({ Data($0) }) == record.appToken,
              SecurityCodeSigning().runningSigner().kind == .identity else { return false }
        let requirement = """
        identifier "app.hejo.HEJO" and certificate leaf = H"\(record.leafHash)" and cdhash H"\(record.appHash)"
        """
        var code: SecCode?
        var parsed: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &parsed) == errSecSuccess,
              let parsed else { return false }
        return SecCodeCheckValidity(code, [], parsed) == errSecSuccess
    }
}
