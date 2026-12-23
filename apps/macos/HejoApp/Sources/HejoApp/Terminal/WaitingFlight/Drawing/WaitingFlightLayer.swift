import SwiftUI

/// 주제 줄 위에 비행기를 그린다. 받은 장면을 시각에 맞춰 그리기만 하고 전환은 판단하지 않는다.
/// - Parameters:
///   - anchorX: 직원 사진 묶음의 중심 x(줄 기준). 사진이 없으면 `nil`.
///   - visible: 줄이 실제로 보이는가. 거짓이면 그리지 않는다.
struct WaitingFlightLayer: View {
    let playing: WaitingFlightPlaying?
    var anchorX: CGFloat?
    var visible = true

    var body: some View { Color.clear.allowsHitTesting(false).accessibilityHidden(true) }
}
