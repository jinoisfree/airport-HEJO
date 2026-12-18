import Foundation
import HejoCore
import os
import Testing
@testable import HejoApp

private struct VirtualScreen: ScreenAccess {
    enum Change: Sendable { case app, window, input, permission, cancel }
    var change: Change?
    var inHejo = false
    let events = OSAllocatedUnfairLock(initialState: [String]())
    private let changed = OSAllocatedUnfairLock(initialState: false)
    private var interruption: Change? { changed.withLock { $0 } ? change : nil }
    var idleSeconds: Double { interruption == .input ? 0 : 30 }
    var trusted: Bool { interruption != .permission }
    func frontPID(_ app: String) -> pid_t? { app == "com.example.Editor" && interruption != .app ? 7 : nil }

    func focusedWindow(_ pid: pid_t) throws -> ScreenWindow {
        ScreenWindow(focused: { interruption != .window }) { _ in
            func control(_ id: String, _ role: String, _ subrole: String = "") -> ScreenControl {
                ScreenControl(id: id, role: role, subrole: subrole) { text, validate in
                    changed.withLock { $0 = true }
                    if change == .cancel { withUnsafeCurrentTask { $0?.cancel() } }
                    try validate()
                    events.withLock { $0.append(text ?? id) }
                }
            }
            return [
                control("save", "AXButton"), control("body", "AXTextArea"),
                control("hidden", "AXTextField", "AXSecureTextField"),
                control("password", "AXTextField"), control("private value", "AXButton"),
                control("duplicate", "AXButton"), control("duplicate", "AXButton")
            ]
        }
    }
}

struct ScreenDeviceExecutorTests {
    private func request(_ op: String, _ id: String? = nil, text: String? = nil,
                         location: String = "desktop", expiry: Double = .greatestFiniteMagnitude) -> DeviceRequest {
        var data = ["app": "com.example.Editor"]
        data["element"] = id
        data["text"] = text
        return DeviceRequest(id: "test", profile: "agent", topicID: "topic", deliveryID: "delivery",
                             op: op, payload: data, expiresAt: expiry, location: location)
    }

    @Test func observationAndExplicitActions() async throws {
        let screen = VirtualScreen()
        let executor = ScreenDeviceExecutor(screen: screen)
        let output = try await executor.execute(request("observe"))
        #expect(output == "AXButton save\nAXTextArea body")
        #expect(screen.events.withLock { $0.isEmpty })
        _ = try await executor.execute(request("click", "save"))
        _ = try await executor.execute(request("type", "body", text: "본문"))
        #expect(screen.events.withLock { $0 } == ["save", "본문"])
    }

    @Test func unsupportedTargetsNeverReceiveInput() async {
        let screen = VirtualScreen()
        let executor = ScreenDeviceExecutor(screen: screen)
        for item in [
            request("click", "save", location: "isolated"), request("click", "save", expiry: 0),
            request("type", "hidden", text: "x"), request("type", "password", text: "x"),
            request("click", "duplicate"), request("click", "body"), request("click", "save", text: "x")
        ] {
            await #expect(throws: ScreenFailure.self) { try await executor.execute(item) }
        }
        #expect(screen.events.withLock { $0.isEmpty })
    }

    @Test func interruptionAtPointOfUse() async {
        for change in [VirtualScreen.Change.app, .window, .input, .permission, .cancel] {
            let screen = VirtualScreen(change: change)
            let task = Task { try await ScreenDeviceExecutor(screen: screen).execute(request("click", "save")) }
            await #expect(throws: (any Error).self) { try await task.value }
            #expect(screen.events.withLock { $0.isEmpty })
        }
    }
}
