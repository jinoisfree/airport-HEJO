// 서명한 곳 고정: 지금 앱이 고정 인증서로 서명되어 있으면 받은 번들은 지금 앱의 지정 요구 사항(designated requirement)을
// 만족해야 설치한다. ad-hoc·서명 없는 앱(개발용, 아직 고정 서명으로 옮기지 않은 설치)은 서명한 곳을 확인하지 않는다.
// 판단은 Security 프레임워크로 한다(`codesign` 출력을 읽지 않는다). 시험은 `CodeSigningInspecting`에 가짜를 넣거나
// 임시 번들 경로를 `runningBundle`로 준다.
import Foundation
import Security

/// 앱의 서명 종류.
enum SignerKind: Equatable, Sendable {
    /// ad-hoc 서명이거나 서명이 없다.
    case adHoc
    /// 인증서로 서명되어 있다(업데이트는 같은 서명한 곳의 것만 받는다).
    case identity

    /// 정보 탭의 '서명' 값.
    var label: String {
        switch self {
        case .adHoc: return "ad-hoc"
        case .identity: return "고정 인증서"
        }
    }
}

/// 지금 실행 중인 앱의 서명.
struct RunningSigner: Equatable, Sendable {
    var kind: SignerKind
    /// 인증서로 서명된 앱의 지정 요구 사항 글(예: `identifier "app.hejo.HEJO" and certificate leaf = H"…"`).
    /// 인증서로 서명되었는데 읽지 못했으면 `nil`이고, 그때는 어떤 업데이트도 받지 않는다.
    var requirement: String?

    static let adHoc = RunningSigner(kind: .adHoc, requirement: nil)

    static func identity(requirement: String?) -> RunningSigner { RunningSigner(kind: .identity, requirement: requirement) }
}

/// 받은 번들을 지금 앱의 요구 사항에 견준 결과.
enum SignerCheck: Equatable, Sendable {
    case satisfied
    /// 서명이 올바르지 않다(없음·깨짐·고친 뒤 서명 안 함).
    case invalid
    /// 서명은 올바르지만 서명한 곳이 다르다(다른 인증서·ad-hoc).
    case otherSigner
}

protocol CodeSigningInspecting: Sendable {
    /// 지금 실행 중인 앱의 서명 종류와 지정 요구 사항.
    func runningSigner() -> RunningSigner
    /// `bundle`이 엄격하게 올바르고(모든 아키텍처, 안에 든 코드까지) `requirement`를 만족하는가.
    func check(_ bundle: URL, satisfies requirement: String) -> SignerCheck
}

struct SecurityCodeSigning: CodeSigningInspecting {
    /// 확인 대상인 '지금 앱'. `nil`이면 이 프로세스(`SecCodeCopySelf`). 시험은 임시 번들을 준다.
    var runningBundle: URL? = nil

    static let validityFlags = SecCSFlags(
        rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)

    func runningSigner() -> RunningSigner {
        guard let code = runningStaticCode() else { return .adHoc }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let info = information as? [String: Any]
        else { return .adHoc }
        let flags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let certificates = info[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []
        guard !certificates.isEmpty, flags & SecCodeSignatureFlags.adhoc.rawValue == 0 else { return .adHoc }
        var requirement: SecRequirement?
        var text: CFString?
        guard SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess, let requirement,
              SecRequirementCopyString(requirement, [], &text) == errSecSuccess, let text
        else { return .identity(requirement: nil) }
        return .identity(requirement: text as String)
    }

    func check(_ bundle: URL, satisfies requirement: String) -> SignerCheck {
        var parsed: SecRequirement?
        guard SecRequirementCreateWithString(requirement as CFString, [], &parsed) == errSecSuccess, let parsed else {
            return .otherSigner
        }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code else { return .invalid }
        switch SecStaticCodeCheckValidity(code, Self.validityFlags, parsed) {
        case errSecSuccess: return .satisfied
        case errSecCSReqFailed: return .otherSigner
        default: return .invalid
        }
    }

    private func runningStaticCode() -> SecStaticCode? {
        var staticCode: SecStaticCode?
        if let runningBundle {
            guard SecStaticCodeCreateWithPath(runningBundle as CFURL, [], &staticCode) == errSecSuccess else { return nil }
            return staticCode
        }
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess
        else { return nil }
        return staticCode
    }
}
