import Testing
@testable import HejoApp

@Test("독립 GUI가 없는 앱은 격리 작업을 받을 수 있다고 알리지 않는다")
func isolatedGUIUnavailable() {
    let workspace: any WorkspaceProvider = IsolatedGUIWorkspace()
    #expect(!workspace.available)
}
