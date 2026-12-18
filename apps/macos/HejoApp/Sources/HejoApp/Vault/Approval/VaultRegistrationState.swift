import Foundation
import Observation

@MainActor @Observable
final class VaultRegistrationState {
    private let signer: any VaultRegistrationSigner
    private let now: () -> ContinuousClock.Instant
    private var operation: Task<String, Error>?
    private var expiry: Task<Void, Never>?
    private var response: (value: String, deadline: ContinuousClock.Instant)?
    private var notice: String?
    private var clipboard: VaultResponseCopy?
    private(set) var copied: Bool?
    var code = "" {
        didSet { notice = nil }
    }

    init(signer: any VaultRegistrationSigner = VaultDeviceSigner(),
         now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.signer = signer
        self.now = now
    }

    private var trimmed: String { code.trimmingCharacters(in: .whitespacesAndNewlines) }
    var busy: Bool { operation != nil }
    var canSign: Bool { !busy && response == nil && VaultDeviceSigner.validDeviceCode(trimmed) }
    var proof: String? {
        guard let response, now() < response.deadline else { return nil }
        return response.value
    }
    var status: String? {
        if busy { return "이 Mac에서 사용자 확인을 기다리고 있습니다." }
        if proof != nil { return "서명했습니다. 같은 터미널에서 결과를 확인하세요." }
        if !code.isEmpty && !canSign { return "확인 코드는 숫자와 소문자 a–f로 된 64자리입니다." }
        return notice
    }

    func sign(key: VaultDeviceKey, enrolling: Bool) async {
        guard canSign, !Task.isCancelled else { return }
        let nonce = trimmed
        code = ""
        // 서버 코드의 남은 유효 시간과 별개로 인증 대기까지 포함해 로컬 표시 시간을 제한한다.
        let deadline = now().advanced(by: .seconds(60))
        let task = Task { [signer] in
            try Task.checkCancellation()
            if enrolling {
                return try await signer.signEnrollment(nonce: nonce, fingerprint: key.fingerprint)
            }
            return try await signer.signRegistration(nonce: nonce, fingerprint: key.fingerprint)
        }
        operation = task
        let result = await withTaskCancellationHandler {
            await task.result
        } onCancel: {
            task.cancel()
        }
        guard operation == task else { return }
        operation = nil
        do {
            try Task.checkCancellation()
            let value = try result.get()
            response = (value, deadline)
            discardExpired()
            guard response != nil else { return }
            expiry = Task { [weak self] in
                do { try await Task.sleep(until: deadline, clock: .continuous) }
                catch { return }
                guard !Task.isCancelled else { return }
                self?.discardExpired()
            }
        } catch is CancellationError {
            notice = "서명을 취소했습니다."
        } catch VaultSigningError.invalidChallenge {
            notice = "기기 키가 없거나 변경되었습니다. 기기와 요청을 다시 조회하세요."
        } catch VaultSigningError.unavailable {
            notice = "승인 키를 사용할 수 없습니다. Secure Enclave와 키체인을 확인하세요."
        } catch {
            notice = "사용자 확인 또는 서명에 실패했습니다. 다시 시도하세요."
        }
    }

    func copyResponse(to board: VaultResponseCopy) {
        discardExpired()
        guard let proof else { return }
        if clipboard !== board { clipboard?.clear() }
        clipboard = board
        copied = board.copy(proof)
    }

    func discardExpired() {
        guard let response, now() >= response.deadline else { return }
        reset()
        notice = "응답 표시 시간이 지났습니다. 터미널에서 새 확인 코드를 받으세요."
    }

    func reset() {
        clipboard?.clear()
        clipboard = nil
        copied = nil
        operation?.cancel()
        operation = nil
        expiry?.cancel()
        expiry = nil
        response = nil
        code = ""
    }
}
