import Foundation

extension Notification.Name {
    static let hejoAgentConfigDidChange = Notification.Name("hejo.agentConfig.didChange")
}

enum AgentConfigChangeNotice {
    static let profileKey = "profile"
}
