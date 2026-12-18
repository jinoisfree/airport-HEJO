import HejoCore

/// The server owns each window. Only acknowledged approvals on this channel can become previews.
struct IsolatedGUIWorkspace {
    private var approvals: [String: DeviceRequest] = [:]

    mutating func approve(_ request: DeviceRequest) {
        approvals[request.id] = request
    }

    mutating func stop(_ request: DeviceRequest) {
        approvals = approvals.filter { $0.value.deliveryID != request.deliveryID }
    }

    mutating func reconcile(sessions: [DeviceRequest], active: [String]) -> [DeviceRequest] {
        let confirmed = sessions.filter { approvals[$0.id] == $0 }
        // A completed call may leave its window open between calls, beyond its execution deadline.
        let retained = Set(active + confirmed.map(\.id))
        approvals = approvals.filter { retained.contains($0.key) }
        return confirmed
    }
}
