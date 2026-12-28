import Foundation
import HejoCore

/// 승인 기기의 등록과 해제. 앱은 이 Mac의 열쇠만 바꾸고, 서버의 등록부는 사용자가 복사한 명령으로 바꾼다.
@MainActor
final class StudioDevicesModel: ObservableObject {
    @Published private(set) var device: StudioDevice?
    /// 마지막으로 읽은 서버의 기기 목록과 번호. 여기서는 서명하지 않으므로 일회 번호는 쓰지 않고 버린다.
    @Published private(set) var ticket: StudioConsentTicket?
    @Published private(set) var message: String?
    @Published private(set) var loading = false

    private let agents: AgentSettingsModel
    private let clipboard: any SettingsClipboard

    init(agents: AgentSettingsModel, clipboard: any SettingsClipboard = SystemSettingsClipboard()) {
        self.agents = agents
        self.clipboard = clipboard
    }

    /// 서버를 읽지 못했으면 nil이다.
    var enrollment: StudioEnrollment? { ticket.map { StudioEnrollment(device: device, ticket: $0) } }

    /// 목록에 보이는 이름.
    func name(of device: StudioConsentTicket.Device) -> String {
        let kind = switch device.kind {
        case "mac": "Mac"
        case "passkey": "아이폰"
        default: "기기"
        }
        return "\(kind) \(device.id.prefix(8))" + (device.id == self.device?.id ? " · 이 Mac" : "")
    }

    func load() async {
        let server = agents.studioServerGeneration
        loading = true
        defer { loading = false }
        var latest: StudioConsentTicket?, problem: String?
        do {
            device = try await agents.studioSigner?.device()
        } catch {
            problem = "이 Mac의 승인 열쇠를 읽지 못했어요. Mac의 잠금을 풀고 다시 확인해 주세요."
        }
        if let client = await agents.studioClient() {
            do { latest = try await client.studioConsent() }
            catch { problem = "등록 상태를 읽지 못했어요. 서버 연결과 서버의 HEJO 버전을 확인해 주세요." }
        } else {
            problem = "서버에 연결하면 이 Mac을 등록할 수 있어요."
        }
        guard server == agents.studioServerGeneration else { return }
        ticket = latest
        message = problem
    }

    /// ① 이 Mac 등록. 열쇠는 여기서만 만든다.
    func register() async {
        do {
            guard let signer = agents.studioSigner else { throw StudioConsentError.unavailable }
            try await signer.createKey()
        } catch {
            message = "이 Mac의 보안 칩에 승인 열쇠를 만들지 못했어요. Mac의 잠금을 풀고 다시 시도해 주세요."
            return
        }
        await load()
    }

    /// ② 명령 복사.
    func copyRegistration() {
        guard let device else { return }
        copy(.register(device))
    }

    /// ④ 확인.
    func check() async {
        await load()
        if message == nil, enrollment == .notRegistered {
            message = "이 Mac은 아직 등록되지 않았어요. HEJO 서버가 있는 Mac의 터미널에서 명령이 오류 없이 끝났는지 확인해 주세요."
        }
    }

    /// 열쇠를 지우면 바로 서명하지 못한다. 서버의 등록은 목록에 남아 있어 그 뒤에도 해제 명령을 복사할 수 있다.
    func unregister() async {
        guard let signer = agents.studioSigner, let removed = device, await agents.confirmation.confirm(
            title: "이 Mac을 해제할까요?",
            message: "이 Mac에서는 바로 푸시와 권한 변경을 승인할 수 없게 돼요. 다시 쓰려면 새로 등록해야 해요.",
            confirmTitle: "해제") else { return }
        do {
            try await signer.removeKey()
        } catch {
            message = "승인 열쇠를 지우지 못했어요. Mac의 잠금을 풀고 다시 시도해 주세요."
            return
        }
        await load()
        if let left = ticket?.devices.first(where: { $0.id == removed.id }) {
            message = "이제 이 Mac에서는 승인할 수 없어요. 서버에 남은 등록은 아래 \(name(of: left))의 ‘해제 명령 복사’로 지워 주세요."
        }
    }

    /// 아이폰의 HEJO가 보여 준 등록 값으로 명령을 만든다. 한 글자라도 다르면 만들지 않는다.
    func copyPhoneRegistration(_ pasted: String) {
        do {
            copy(.registerPhone(try StudioPasskey(pasted)))
        } catch {
            let part = switch error as? StudioPasskey.Problem {
            case .publicKey: "등록 값의 공개키가"
            case .credentialID: "등록 값의 열쇠 번호가"
            case .origin: "등록 값의 HEJO 주소가"
            case .line, nil: "등록 값의 모양이"
            }
            message = "\(part) 올바르지 않아 명령을 만들지 않았어요. 아이폰에서 등록 값을 다시 복사해 그대로 붙여 넣어 주세요."
        }
    }

    func copyRemoval(of id: String) { copy(.remove(id: id)) }

    private func copy(_ change: StudioDeviceRegistry.Change) {
        guard let ticket else { return }
        do {
            clipboard.copy(try StudioDeviceRegistry.server.command(change, ticket: ticket))
            message = "명령을 복사했어요. HEJO 서버가 있는 Mac의 터미널에 붙여 넣은 뒤 ‘확인’을 눌러 주세요."
        } catch {
            message = error.text
        }
    }
}
