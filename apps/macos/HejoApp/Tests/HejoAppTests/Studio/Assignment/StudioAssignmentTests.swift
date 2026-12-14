import Foundation
import Testing
@testable import HejoApp

struct StudioAssignmentTests {
    private let server = UUID().uuidString
    private let agents = ["alpha", "beta"]

    @Test func managementSelectionOnlySeedsFirstValidAssignment() {
        var state = StudioAssignment()
        state.reconcile(serverID: server, profiles: [], preferred: nil)
        state.reconcile(serverID: server, profiles: agents, preferred: "missing")
        #expect(state.profile == nil)
        state.reconcile(serverID: server, profiles: agents, preferred: "beta")
        let original = state.generation
        state.reconcile(serverID: server, profiles: agents, preferred: "alpha")
        state.assign("beta")
        #expect(state.profile == "beta")
        #expect(state.generation == original)

        state.assign("alpha")
        #expect(state.profile == "alpha")
        #expect(state.generation != original)
        state.assign("beta")
        #expect(state.generation != original)
    }

    @Test func deletionInvalidatesPendingSelectionAndRequiresExplicitReassignment() {
        var state = StudioAssignment()
        state.reconcile(serverID: server, profiles: agents, preferred: "alpha")
        let original = state.generation
        state.reconcile(serverID: server, profiles: ["beta"], preferred: "beta")
        state.assign("alpha")
        #expect(state.profile == nil)
        #expect(state.generation != original)
        state.reconcile(serverID: server, profiles: agents, preferred: "alpha")
        #expect(state.profile == nil)
        state.assign("beta")
        #expect(state.profile == "beta")
    }

    @Test(arguments: [false, true])
    func serverSwitchInvalidatesEvenIdenticalProfiles(disconnectFirst: Bool) {
        var state = StudioAssignment()
        state.reconcile(serverID: server, profiles: agents, preferred: "alpha")
        let original = state.generation
        if disconnectFirst {
            state.reconcile(serverID: nil, profiles: agents, preferred: "alpha")
            state.assign("alpha")
            #expect(state.profile == nil)
        }
        let next = UUID().uuidString
        state.reconcile(serverID: next, profiles: agents, preferred: "alpha")
        state.reconcile(serverID: next, profiles: agents, preferred: "beta")
        #expect(state.profile == nil)
        #expect(state.generation != original)
        state.assign("alpha")
        #expect(state.profile == "alpha")
        #expect(state.generation != original)
    }
}
