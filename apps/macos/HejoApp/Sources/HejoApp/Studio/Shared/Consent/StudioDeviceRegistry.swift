import Foundation
import HejoCore

/// 서버의 기기 등록부(계약 6절 **기기 등록부**)를 바꾸는 터미널 명령. 앱은 만들기만 하고 실행하지 않는다.
/// 관리자 권한으로 실행할 글이므로 검사한 정수·16진·base64만 넣고, 시스템 도구를 절대 경로로만 부른다.
struct StudioDeviceRegistry: Sendable {
    enum Change: Equatable { case register(StudioDevice), remove(id: String) }

    enum Refusal: Error, Equatable {
        case server, device, full

        var text: String {
            switch self {
            case .server: "서버가 알려 준 사용자 정보가 올바르지 않아 명령을 만들지 않았어요."
            case .device: "기기 정보가 올바르지 않아 명령을 만들지 않았어요."
            case .full: "등록할 수 있는 기기 \(StudioDeviceRegistry.limit)대가 모두 찼어요. 쓰지 않는 기기를 먼저 해제해 주세요."
            }
        }
    }

    static let limit = 16
    static let server = Self(root: "/private/var/db/hejo-studio", asAdministrator: true)

    let root: String
    /// 거짓이면 sudo와 소유자·그룹 지정만 빠진다.
    let asAdministrator: Bool

    /// 한 줄이고 여러 번 실행해도 결과가 같다.
    func command(_ change: Change, ticket: StudioConsentTicket) throws(Refusal) -> String {
        let accounts = 0..<Int(UInt32.max)
        guard accounts.contains(ticket.uid), accounts.contains(ticket.gid) else { throw .server }
        let user = "\(root)/\(ticket.uid)", folder = "\(user)/Devices"
        let sudo = asAdministrator ? "/usr/bin/sudo " : ""
        switch change {
        case .register(let device):
            guard device.isValid else { throw .device }
            guard Set(ticket.devices.map(\.id)).union([device.id]).count <= Self.limit else { throw .full }
            let file = "\(folder)/\(device.id)", owner = asAdministrator ? "-o root -g \(ticket.gid) " : ""
            // mkdir은 이미 있는 폴더의 권한을 바꾸지 않는다. 내용은 서버가 보지 않는 이름에 다 쓴 뒤
            // install이 권한까지 갖춘 파일로 한 번에 바꿔 넣으므로, 중간에 멈춰도 반쯤 쓴 기기가 보이지 않는다.
            let script = [
                "/bin/mkdir -p -m 755 \(root) \(user) \(folder)",
                "/usr/bin/printf %s \(device.publicKey) > \(file).new",
                "/usr/bin/install -S \(owner)-m 0440 \(file).new \(file)",
                "/bin/rm -f \(file).new"
            ].joined(separator: " && ")
            return "\(sudo)/bin/sh -c '\(script)'"
        case .remove(let id):
            guard StudioDevice.isFingerprint(id) else { throw .device }
            return "\(sudo)/bin/rm -f \(folder)/\(id)"
        }
    }
}
