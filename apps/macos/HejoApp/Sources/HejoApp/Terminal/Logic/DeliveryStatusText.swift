// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore

/// 서버가 확인한 대기열과 방금 보낸 글의 전달 상태. 끝난 전달(`done`)은 보이지 않는다.
enum DeliveryStatusText {
    static func lines(
        deliveries: [Delivery], mode: SendMode?, members: [Member], steer: SteerBehavior = .current, isLive: Bool = true,
        queue: [Delivery]? = nil, requestedSteer: Bool = false, unconfirmed: Set<String> = []
    ) -> [String] {
        let verified = isLive ? queue.flatMap(verifiedQueue) : nil
        let activeIDs = Set((verified ?? []).map(\.id))
        let showsSteerReceipt = requestedSteer || mode == .steer
        let shown = verified.map { queue in
            queue + deliveries.filter { delivery in
                !activeIDs.contains(delivery.id) && (delivery.state == .failed ||
                    (showsSteerReceipt && (delivery.state == .queued || delivery.state == .running)))
            }
        } ?? deliveries
        var positions: [String: Int] = [:]
        return shown.compactMap { delivery in
            let name = members.first { $0.profile == delivery.recipientProfile }?.displayNameOrProfile ?? delivery.recipientProfile
            let inQueue = activeIDs.contains(delivery.id)
            if (!isLive || (!inQueue && unconfirmed.contains(delivery.id))) && (delivery.state == .queued || delivery.state == .running) {
                return "\(name) · 전달 상태 확인 중"
            }
            switch delivery.state {
            case .queued:
                if inQueue {
                    positions[delivery.topicSessionID, default: 0] += 1
                    return "\(name) · 대기 \(positions[delivery.topicSessionID, default: 0])번째"
                }
                return mode == nil ? "\(name) · 대기 중" : "\(name) · 앞의 답이 끝나면 시작해요 (대기)"
            case .running:
                return !inQueue && mode == .steer ? "\(name) · \(steer.deliveredText)" : "\(name) · 답하는 중"
            case .done:
                return nil
            case .failed:
                return "\(name) · 전달하지 못했어요" + (delivery.error.map { " (" + $0.message + ")" } ?? "")
            }
        }
    }

    private static func verifiedQueue(_ queue: [Delivery]) -> [Delivery]? {
        guard Set(queue.map(\.id)).count == queue.count,
              queue.allSatisfy({ !$0.topicSessionID.isEmpty && ($0.state == .queued || $0.state == .running) })
        else { return nil }
        return queue
    }
}
