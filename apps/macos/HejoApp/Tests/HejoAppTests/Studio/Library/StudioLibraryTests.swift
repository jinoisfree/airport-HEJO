import Foundation
import HejoCore
import Testing
@testable import HejoApp

struct StudioLibraryTests {
    private func package(_ kind: String, _ version: String, service: String = "", scopes: [String] = [],
                         commit: String = "b") throws -> StudioPackage {
        let json = """
        {"kind":"\(kind)","name":"daily-report","version":"\(version)","description":"요약",
         "features":["결산"],"dependencies":["tool:ledger@1.0.0"],"service":"\(service)","scopes":\(scopes),
         "sha256":"\(String(repeating: "a", count: 64))","commit":"\(String(repeating: commit, count: 40))"}
        """
        return try JSONDecoder().decode(StudioPackage.self, from: Data(json.utf8))
    }

    private func catalog(profile: String = "alpha") throws -> StudioLibraryState.Catalog {
        let json = """
        {"revision":8,"items":[{"kind":"tool","name":"daily-report","version":"1.2.0","previous":"1.1.0"}]}
        """
        let grants = try JSONDecoder().decode(StudioList<StudioGrant>.self, from: Data(json.utf8))
        let items = try [package("tool", "1.1.0"), package("tool", "1.2.0"),
                         package("tool", "1.3.0", service: "ledger", scopes: ["read", "export"]),
                         package("skill", "1.2.0")]
        return .init(profile: profile, serverID: "server", packages: items, grants: grants)
    }

    @Test func confirmationDetails() throws {
        let list = try catalog()
        let changes = list.packages.compactMap { list.change(for: $0) }
        try #require(changes.map(\.action) == [.rollback, .revoke, .update, .grant])
        #expect(changes.allSatisfy { $0.details.contains("프로필  alpha") && $0.details.contains("daily-report") })
        #expect(changes.map(\.previous) == ["1.2.0", "1.2.0", "1.2.0", nil])
        #expect(changes[0].details.contains("대상 버전  1.1.0"))
        #expect(changes[1].details.contains("대상 버전  없음 (해제)"))
        #expect(changes[2].details.contains("대상 버전  1.3.0"))
        #expect(changes[2].details.contains("ledger · read · export"))
        #expect(changes[3].details.contains("패키지 필요 권한  없음"))
    }

    @Test func selectionInvalidatesConfirmationAndLateResponses() throws {
        let alpha = try catalog(), beta = try catalog(profile: "beta")
        let first = UUID(), second = UUID(), third = UUID()
        var state = StudioLibraryState()
        let initialID = state.begin(selection: first, profile: "alpha", change: nil)
        let initial = try #require(initialID)
        state.finish(initial, catalog: alpha)
        let change = try #require(alpha.change(for: alpha.packages[2]))
        state.pending = change
        let switchID = state.begin(selection: second, profile: "beta", change: nil)
        let switched = try #require(switchID)
        #expect(state.pending == nil)
        #expect(state.catalog == nil)
        state.finish(switched, catalog: beta)
        #expect(state.begin(selection: second, profile: "beta", change: change) == nil)
        let oldID = state.begin(selection: second, profile: "beta", change: nil)
        let old = try #require(oldID)
        #expect(!state.isCurrent(old, selection: third))
        let backID = state.begin(selection: third, profile: "alpha", change: nil)
        let back = try #require(backID)
        state.finish(old, catalog: beta, message: "stale")
        #expect(state.isCurrent(back, selection: third))
        #expect(state.catalog == nil)
        #expect(state.message == nil)
        state.finish(back, catalog: try catalog())
        #expect(state.begin(selection: third, profile: "alpha", change: change) == nil)
    }

    @Test func duplicateConfirmationBlocked() throws {
        let list = try catalog(), selection = UUID()
        var state = StudioLibraryState()
        let initialID = state.begin(selection: selection, profile: "alpha", change: nil)
        let initial = try #require(initialID)
        state.finish(initial, catalog: list)
        let change = try #require(list.change(for: list.packages[0]))
        let requestID = state.begin(selection: selection, profile: "alpha", change: change)
        let request = try #require(requestID)
        #expect(state.begin(selection: selection, profile: "alpha", change: change) == nil)
        #expect(state.begin(selection: selection, profile: "alpha", change: nil) == nil)
        #expect(state.isCurrent(request, selection: selection))
        state.finish(request, catalog: try catalog())
        #expect(state.begin(selection: selection, profile: "alpha", change: change) == nil)
    }

    @Test func catalogSearch() throws {
        let items = try [package("tool", "1.0.0"), package("skill", "1.0.0")]
        func search(_ text: String) -> [String] {
            StudioSearch.matches(text, tools: ["web"], skills: ["notes"], packages: items)
        }
        #expect(search("웹 검색") == ["내장 도구 web"])
        #expect(search("NOTES") == ["내장 스킬 notes"])
        for term in ["일일 보고", "daily_report", "결산", "ledger"] {
            #expect(search(term).count == 2)
        }
        #expect(search("결산 알림").first?.contains("확인 필요 알림") == true)
        #expect(search("번역").isEmpty)
    }

    @Test func remoteHistoryIsSearchableButCannotGrantOrRevoke() throws {
        var list = try catalog()
        let registered = list.packages[1]
        let alternate = try package("tool", "1.2.0", commit: "c")
        let newSkill = try package("skill", "2.0.0", service: "billing")
        let remote = [alternate, registered, alternate, newSkill]
        list.unregistered = StudioSearch.unregistered(remote, registered: list.packages)
        #expect(list.unregistered == [alternate, newSkill])
        #expect(list.change(for: alternate) == nil)
        #expect(list.change(for: newSkill) == nil)
        #expect(list.change(for: registered)?.action == .revoke)

        let hits = try StudioSearch.combinedMatches("결산", tools: ["결산"], skills: [],
            packages: [registered], remote: remote)
        try #require(hits.count == 4)
        #expect(hits[0] == "내장 도구 결산")
        #expect(hits[1] == "도구 저장소 daily-report · 1.2.0")
        #expect(hits[2].contains("cccccccccccc"))
        #expect(hits.suffix(2).allSatisfy { $0.contains("미등록") && $0.contains("부여 불가") })
        let remoteOnly = try StudioSearch.combinedMatches("billing", tools: [], skills: [],
            packages: list.packages, remote: remote)
        #expect(remoteOnly == [hits[3]])
    }

    @Test func remoteFailureNeverAllowsNewDevelopment() throws {
        let known = try StudioSearch.combinedMatches("웹", tools: ["web"], skills: [], packages: [], remote: nil)
        #expect(known.first == "내장 도구 web")
        #expect(known.last?.contains("조회에 실패") == true)
        #expect(throws: StudioSearch.Failure.unavailable) {
            try StudioSearch.combinedMatches("번역", tools: ["web"], skills: [], packages: [], remote: nil)
        }
        #expect(try StudioSearch.combinedMatches("번역", tools: ["web"], skills: [], packages: [], remote: []).isEmpty)
    }

    @Test func singleCharacterAliasWithParticlePreventsDuplicateDevelopment() {
        func search(_ prompt: String) -> [String] {
            StudioSearch.matches(prompt, tools: ["web"], skills: [], packages: [])
        }
        #expect(search("웹을 만들어 줘") == ["내장 도구 web"])
        #expect(search("웹을 번역") == ["내장 도구 web · 부분 일치, 확인 필요 번역"])
        #expect(search("웹툰").isEmpty)
    }

    @Test func verifiedJobGrantGoesOnlyToBeneficiary() throws {
        let list = try catalog(profile: "beneficiary")
        let registered = list.packages[2]                // 1.3.0: 현재 1.2.0 부여 → 업데이트
        let fresh = list.packages[3]                     // 스킬: 미부여 → 부여
        #expect(list.grantTarget(beneficiary: "beneficiary", package: fresh)?.action == .grant)
        #expect(list.grantTarget(beneficiary: "beneficiary", package: registered)?.action == .update)
        #expect(list.grantTarget(beneficiary: "beneficiary", package: registered)?.profile == "beneficiary")
        #expect(list.grantTarget(beneficiary: "developer", package: fresh) == nil)
        #expect(list.grantTarget(beneficiary: "beneficiary", package: list.packages[1]) == nil)   // 이미 부여: 해제는 아님
        #expect(list.grantTarget(beneficiary: "beneficiary", package: try package("tool", "9.0.0", commit: "d")) == nil)
        // 수혜자별 목록: 다른 프로필의 목록으로는 만들 수 없다.
        let other = try catalog(profile: "other")
        #expect(other.grantTarget(beneficiary: "beneficiary", package: fresh) == nil)
    }

    @Test func labelsUseLogicalTargetsOnly() {
        #expect(StudioTargets.keys.compactMap(StudioTargets.label(for:)) == ["도구 저장소", "스킬 저장소", "공개 저장소"])
        #expect(StudioTargets.label(for: "fourth") == nil)
    }

    @Test func versionActions() throws {
        let json = #"{"kind":"tool","name":"daily-report","version":"1.2.0","previous":"1.1.0"}"#
        let grant = try JSONDecoder().decode(StudioGrant.self, from: Data(json.utf8))
        func action(_ version: String, kind: String = "tool") throws -> StudioGrantAction? {
            StudioGrantAction.action(for: try package(kind, version), grants: [grant])
        }
        #expect(try action("1.2.0", kind: "skill") == .grant)
        #expect(try action("1.2.0") == .revoke)
        #expect(try action("1.1.0") == .rollback)
        #expect(try action("1.10.0") == .update)
        #expect(try action("1.0.0") == nil)
    }
}
