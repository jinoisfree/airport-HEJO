// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore

/// 방금 보낸 메시지의 전달 상태 줄(I5). 끝난 전달(`done`)은 보이지 않는다.
enum DeliveryStatusText {
    static func lines(deliveries: [Delivery], mode: SendMode?, members: [Member], steer: SteerBehavior = .current) -> [String] {
        deliveries.compactMap { delivery in
            let name = members.first { $0.profile == delivery.recipientProfile }?.displayNameOrProfile ?? delivery.recipientProfile
            switch delivery.state {
            case .queued:
                return "\(name) · 앞의 답이 끝나면 시작해요 (대기)"
            case .running:
                return mode == .steer ? "\(name) · \(steer.deliveredText)" : "\(name) · 답하는 중"
            case .done:
                return nil
            case .failed:
                return "\(name) · 전달하지 못했어요" + (delivery.error.map { " (" + $0.message + ")" } ?? "")
            }
        }
    }
}
