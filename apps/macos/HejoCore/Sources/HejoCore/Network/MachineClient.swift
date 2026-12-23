extension PluginClient {
    public func machines() async throws -> MachineList {
        try await core.getJSON(MachineList.self, path: "/machines")
    }
}
