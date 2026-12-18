import HejoCore
import Testing
@testable import HejoApp

@MainActor
struct DeviceWorkPreviewTests {
    @Test func onlyRunningWorkAppearsInPanelAndMatchingDelivery() {
        let activity = DeviceActivityModel()
        let item = DeviceRequest(id: "job", profile: "helper", topicID: "topic", deliveryID: "delivery",
                                 op: "write", payload: ["path": "notes.txt", "text": "private body"],
                                 expiresAt: 60, location: "local")
        let panel = DeviceWorkPreview()
        let chat = DeviceWorkPreview(topicID: "topic", deliveryID: "delivery")
        activity.present(item)
        #expect(panel.current(in: activity) == nil)
        activity.running(item)
        #expect(panel.current(in: activity)?.text == "notes.txt")
        #expect(chat.current(in: activity)?.text == "notes.txt")
        #expect(DeviceWorkPreview(topicID: "other", deliveryID: "delivery").current(in: activity) == nil)
        #expect(DeviceWorkPreview(topicID: "topic", deliveryID: "other").current(in: activity) == nil)
        activity.stop()
        #expect(panel.current(in: activity) == nil)
        #expect(chat.current(in: activity) == nil)
    }
}
