// 통화 전 마이크 권한 확인. 시험은 상태와 요청을 바꿔 끼워 실제 권한 창을 띄우지 않는다.
import AVFoundation

@MainActor
struct VoiceMicrophoneAccess {
    var status: () -> AVAuthorizationStatus
    var request: () async -> Bool

    /// 아직 묻지 않았으면 묻고, 이미 정해졌으면 그 답을 쓴다.
    func isAllowed() async -> Bool {
        switch status() {
        case .authorized: true
        case .notDetermined: await request()
        default: false
        }
    }

    static let system = VoiceMicrophoneAccess(
        status: { AVCaptureDevice.authorizationStatus(for: .audio) },
        request: {
            // 사용 목적 문구가 없는 실행 파일(묶지 않은 개발 빌드)이 물으면 macOS가 앱을 강제로 끝낸다.
            guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil else { return false }
            return await AVCaptureDevice.requestAccess(for: .audio)
        }
    )
}
