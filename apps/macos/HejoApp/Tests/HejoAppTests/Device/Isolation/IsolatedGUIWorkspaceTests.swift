import HejoCore
import Testing
@testable import HejoApp

@Test("서버가 같은 ID로 다른 전달을 보내거나 종료한 창을 다시 보내도 표시하지 않는다")
func confirmedWindowOnly() {
    func item(_ delivery: String) -> DeviceRequest {
        DeviceRequest(id: "one", profile: "staff", topicID: "topic", deliveryID: delivery,
                      op: "observe", payload: ["app": "test"], expiresAt: 60, location: "isolated")
    }
    var workspace = IsolatedGUIWorkspace()
    let request = item("approved")
    #expect(workspace.reconcile(sessions: [request], active: ["one"]).isEmpty)
    workspace.approve(request)
    #expect(workspace.reconcile(sessions: [item("other")], active: ["one"]).isEmpty)
    #expect(workspace.reconcile(sessions: [request], active: []) == [request])
    #expect(workspace.reconcile(sessions: [], active: []).isEmpty)
    #expect(workspace.reconcile(sessions: [request], active: []).isEmpty)
}
