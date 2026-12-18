/// StudioVM rejects graphics devices. A Space still shares the user's input
/// session. Neither provides a guest display with its own input and teardown.
struct IsolatedGUIWorkspace: WorkspaceProvider, Sendable {
    var available: Bool { false }
}
