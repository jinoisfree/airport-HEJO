import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor
private final class RegistrationFixture: ConfirmationPrompting, HTTPTransport {
    var target = "tool"
    lazy var snapshot = StudioPublication(target: target, repository: "demo-tools-repo", remote: "https://example.com/tools",
        commit: String(repeating: "b", count: 40), sha256: String(repeating: "a", count: 64))
    var accepted = true
    var changedSelection = false
    var checks = 0
    var posts = 0
    var changedServer = false
    var changedArtifact = false
    var status = 200
    var reply = ["read"]

    func package(_ scope: String) throws -> StudioPackage {
        let json = """
        {"kind":"tool","name":"report","version":"1.0.0","description":"보고",
         "features":[],"dependencies":[],"service":"reports","scopes":["\(scope)"],
         "sha256":"\(snapshot.sha256)","commit":"\(snapshot.commit)"}
        """
        return try JSONDecoder().decode(StudioPackage.self, from: Data(json.utf8))
    }

    func confirm(title: String, message: String, confirmTitle: String) async -> Bool {
        #expect(checks == 1 && posts == 0)
        #expect(message.contains("atlas") && message.contains(snapshot.commit) && message.contains("report"))
        return accepted
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        posts += 1
        #expect(checks == 2)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/api/plugins/hejo_app/studio/packages")
        let sent = try JSONDecoder().decode(StudioPackage.self, from: request.httpBody ?? Data())
        let expected = try package("read")
        #expect(sent == expected)
        let body = try JSONEncoder().encode(["items": reply.map(package)])
        return HTTPResponse(status: status, headers: ["Content-Type": "application/json"], body: body)
    }

    func openStream(_ request: URLRequest) async throws -> HTTPStream { throw StudioPublisher.Block.scope }

    func register() async throws -> Bool {
        try await StudioRegistrationView.register(profile: "atlas", snapshot: snapshot, confirmation: self,
            current: { !changedSelection || checks < 2 }, client: {
                let url = changedServer && checks == 2 ? "https://example.com/other" : "https://example.com"
                return PluginClient(baseURL: URL(string: url)!, transport: self)
            }, published: {
                checks += 1
                return try package(changedArtifact && checks == 2 ? "write" : "read")
            })
    }
}

@MainActor
struct StudioRegistrationTests {
    @Test func explicitConfirmationAndRecheck() async throws {
        let cancelled = RegistrationFixture()
        cancelled.accepted = false
        let result = try await cancelled.register()
        #expect(!result && cancelled.posts == 0 && cancelled.checks == 1)
        let confirmed = RegistrationFixture()
        let registered = try await confirmed.register()
        #expect(registered && confirmed.posts == 1)
    }

    @Test func staleTargetsNeverPost() async {
        let stale = RegistrationFixture(), switched = RegistrationFixture(), changed = RegistrationFixture()
        let otherTarget = RegistrationFixture(), publicTarget = RegistrationFixture()
        stale.changedSelection = true
        switched.changedServer = true
        changed.changedArtifact = true
        otherTarget.target = "skill"
        publicTarget.target = "public"
        for fixture in [stale, switched, changed, otherTarget, publicTarget] {
            let result = try? await fixture.register()
            #expect(result == nil && fixture.posts == 0)
        }
    }

    @Test func requireServerAcceptanceAndUniqueMatchingEntry() async {
        let refused = RegistrationFixture()
        refused.status = 403
        let altered = RegistrationFixture(), duplicate = RegistrationFixture(), missing = RegistrationFixture()
        altered.reply = ["write"]
        duplicate.reply = ["read", "read"]
        missing.reply = []
        for fixture in [refused, altered, duplicate, missing] {
            let result = try? await fixture.register()
            #expect(result == nil && fixture.posts == 1)
        }
    }
}
