// '맨 아래로 가기' 버튼(시안 A2: 글자 알약). 자리와 표시 조건은 목록이 정하고, 여기서는 모양만 그린다.
import SwiftUI

struct LatestMessageButton: View {
    let newReplies: Int
    let visible: Bool
    let enabled: Bool
    let action: () -> Void

    var body: some View { EmptyView() }
}

/// 버튼을 눌렀을 때의 밀어 올리기를 보는 상자(시험용, 기본은 없음). 화면 동작에는 영향이 없다.
@MainActor final class LatestGlideProbe {
    /// 떠 있는 목록의 밀어 올리기 값.
    weak var push: ListPush?
    /// 버튼 때문에 시작한 밀기의 거리.
    private(set) var glides: [CGFloat] = []

    func record(_ distance: CGFloat) { glides.append(distance) }
}

private struct LatestGlideProbeKey: EnvironmentKey {
    static let defaultValue: LatestGlideProbe? = nil
}

extension EnvironmentValues {
    var latestGlideProbe: LatestGlideProbe? {
        get { self[LatestGlideProbeKey.self] }
        set { self[LatestGlideProbeKey.self] = newValue }
    }
}
