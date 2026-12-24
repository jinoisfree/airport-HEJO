import HejoCore

/// 헤드가 맡긴 일마다 직원이 지금 하는 단계를 기억한다. 메모리에만 있다.
struct DelegationActivityLedger: Equatable {
    /// 지켜볼 전달을 이 목록으로 맞추고, 최근 메시지를 새로 읽어야 할 항목을 돌려준다.
    mutating func watch(_ entries: [WaitingOn]) -> [WaitingOn] { [] }

    /// 맡은 주제에서 읽은 답의 활동을 넣는다. 지켜보는 전달의 답이 아니면 무시한다.
    mutating func seed(_ message: Message) {}

    mutating func apply(_ data: MessageActivityData) {}

    /// 그 전달에서 진행 중인 가장 최근 단계(생각 제외).
    func activity(deliveryID: String?) -> Activity? { nil }

    mutating func reset() { self = Self() }
}
