import Foundation
import HejoCore

struct DeviceBinding: Equatable, Sendable {
    let server: String
    let generation: UUID
}

enum DeviceDecision: String, Codable, Sendable, CaseIterable {
    case deny, once, session, topic, folder, employee
}

struct DevicePreview: Sendable {
    let request: DeviceRequest
    let text: String
}

enum DeviceRunState: Equatable { case idle, pending, running, stopping }

struct ResourceHandle: Sendable {
    let id: UUID
    let generation: UUID
}

protocol DeviceExecutor: Sendable {
    func execute(_ request: DeviceRequest) async throws -> String
}

protocol WorkspaceProvider {
    var available: Bool { get }
}

protocol ResourceOwner {
    func release(_ handle: ResourceHandle) throws
}

@MainActor protocol PreviewSource {
    var preview: DevicePreview? { get }
}

@MainActor protocol AccessPolicy {
    var profiles: [String] { get }
    func enabled(_ profile: String) -> Bool
    func setEnabled(_ enabled: Bool, profile: String)
    func allows(_ request: DeviceRequest) -> Bool
    func authorize(_ request: DeviceRequest, decision: DeviceDecision) -> Bool
    func revoke(_ profile: String)
    func endSession()
}
