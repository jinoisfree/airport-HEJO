// 서명한 곳 고정. 시험마다 임시 키체인과 임시 자체 서명 인증서를 만들고(`TemporarySigningKeychain`), '지금 앱'은 임시 폴더의
// 서명된 HEJO.app을 `SecurityCodeSigning(runningBundle:)`로 본다. 받은 압축 파일은 진짜 `ditto`로 묶고 풀며, 서명 확인은
// 진짜 Security 프레임워크와 `/usr/bin/codesign`이 한다. 로그인 키체인·검색 목록은 쓰지 않고, 끝나면 검색 목록이 그대로인지 본다.
import Foundation
import HejoCore
import Testing
@testable import HejoApp

// 준비(키 만들기·서명)는 `offThePool`로 스레드 풀 밖에서 하고, 시험은 하나씩 돈다(다른 시험을 느리게 하지 않게).
@Suite(.serialized, .enabled(if: TemporarySigningKeychain.toolsAvailable, "/usr/bin/openssl·security·codesign이 없어 임시 서명 인증서를 만들 수 없다"))
struct UpdateSignerPinningTests {
    /// 임시 키체인, 인증서 둘(A·B), 시험 폴더, A로 서명한 '지금 앱'.
    private struct Fixture: Sendable {
        let keys: TemporarySigningKeychain
        let base: URL
        let identityA: String
        let identityB: String
        let runningSigned: URL
        let runningAdHoc: URL

        static func make() throws -> Fixture {
            let keys = try TemporarySigningKeychain()
            let tag = UUID().uuidString.prefix(8)
            let a = try keys.makeIdentity("HEJO Pin Test A \(tag)")
            let b = try keys.makeIdentity("HEJO Pin Test B \(tag)")
            let base = keys.folder.appendingPathComponent("work", isDirectory: true)
            let signed = base.appendingPathComponent("running-signed/HEJO.app", isDirectory: true)
            try TemporarySigningKeychain.makeApp(at: signed)
            try keys.sign(signed, identity: a)
            let adHoc = base.appendingPathComponent("running-adhoc/HEJO.app", isDirectory: true)
            try TemporarySigningKeychain.makeApp(at: adHoc)
            try TemporarySigningKeychain.adHocSign(adHoc)
            return Fixture(keys: keys, base: base, identityA: a, identityB: b, runningSigned: signed, runningAdHoc: adHoc)
        }

        /// 진짜 실행 파일이 든 업데이트 압축 파일. `sign`이 묶기 직전의 번들을 서명한다(그 뒤 `tamper`가 고칠 수 있다).
        func update(sign: @escaping @Sendable (URL) throws -> Void, tamper: (@Sendable (URL) throws -> Void)? = nil) async throws -> FakeBundleArchive {
            try await offThePool { try self.build(sign: sign, tamper: tamper) }
        }

        private func build(sign: @escaping (URL) throws -> Void, tamper: ((URL) throws -> Void)?) throws -> FakeBundleArchive {
            try FakeBundleArchive.make(in: base, machOExecutable: true) { bundle in
                let resources = bundle.appendingPathComponent("Contents/Resources", isDirectory: true)
                try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
                try Data("resource".utf8).write(to: resources.appendingPathComponent("data.txt"))
                try sign(bundle)
                try tamper?(bundle)
            }
        }

        func signedBy(_ identity: String) -> @Sendable (URL) throws -> Void {
            let keys = self.keys
            return { try keys.sign($0, identity: identity) }
        }

        var pinned: SecurityCodeSigning { SecurityCodeSigning(runningBundle: runningSigned) }
        var unpinned: SecurityCodeSigning { SecurityCodeSigning(runningBundle: runningAdHoc) }

        func folder(with data: Data) throws -> UpdateFolder {
            let folder = try UpdateWorkspace(base: base).create()
            try data.write(to: folder.archive)
            return folder
        }

        func attempt(_ archive: FakeBundleArchive, signing: SecurityCodeSigning, processes: any UpdateProcessRunning = SystemProcessRunner(timeout: .seconds(60))) async throws -> Result<VerifiedBundle, UpdateFailure> {
            do {
                return .success(try await UpdateVerifier(processes: processes, signing: signing).prepare(try folder(with: archive.data), release: archive.release))
            } catch let failure as UpdateFailure {
                return .failure(failure)
            }
        }

        /// 임시 키체인을 지운다. 검색 목록이 그대로이고 키체인 파일이 남지 않아야 한다.
        func finish() {
            #expect(keys.cleanup(), "키체인 검색 목록이 시험 전과 같고 임시 키체인이 남지 않는다")
        }
    }

    // 규칙: 지금 앱의 서명 종류와 지정 요구 사항은 Security 프레임워크로 읽는다. 빌드가 정한 요구 사항
    // `identifier "app.hejo.HEJO" and certificate leaf = H"<SHA-1>"`이 그대로 보인다. ad-hoc 앱은 ad-hoc이다.
    @Test func runningSignerIsReadFromTheSignature() async throws {
        let fixture = try await offThePool { try Fixture.make() }; defer { fixture.finish() }
        #expect(fixture.pinned.runningSigner() == .identity(requirement: TemporarySigningKeychain.requirement(for: fixture.identityA)))
        #expect(fixture.unpinned.runningSigner() == .adHoc)
        let unsigned = fixture.base.appendingPathComponent("unsigned/HEJO.app", isDirectory: true)
        try TemporarySigningKeychain.makeApp(at: unsigned)
        // 실행 파일은 시스템 프로그램 사본이라 원래 서명이 있다. 지워서 정말 서명 없는 앱으로 만든다.
        try TemporarySigningKeychain.run(TemporarySigningKeychain.codesign, [
            "--remove-signature", unsigned.appendingPathComponent("Contents/MacOS/HejoApp").path,
        ])
        #expect(SecurityCodeSigning(runningBundle: unsigned).runningSigner() == .adHoc, "서명 없는 앱도 ad-hoc으로 본다")
    }

    // 규칙: 지금 앱이 고정 인증서로 서명되어 있으면 같은 인증서로 서명한 업데이트는 받고, 도우미에 넘길 요구 사항을 돌려준다.
    @Test func sameSignerUpdateIsAccepted() async throws {
        let fixture = try await offThePool { try Fixture.make() }; defer { fixture.finish() }
        let archive = try await fixture.update(sign: fixture.signedBy(fixture.identityA))
        let verified = try await fixture.attempt(archive, signing: fixture.pinned).get()
        #expect(verified.signer == .identity)
        #expect(verified.requirement == TemporarySigningKeychain.requirement(for: fixture.identityA))
        #expect(verified.url.lastPathComponent == "HEJO.app")
    }

    // 규칙: 다른 인증서로 서명한 업데이트와 ad-hoc 업데이트는 '서명한 곳이 다르다'로 거부한다.
    @Test func otherSignerAndAdHocUpdatesAreRejected() async throws {
        let fixture = try await offThePool { try Fixture.make() }; defer { fixture.finish() }
        let other = try await fixture.update(sign: fixture.signedBy(fixture.identityB))
        let adHoc = try await fixture.update(sign: TemporarySigningKeychain.adHocSign)
        for archive in [other, adHoc] {
            #expect(try await fixture.attempt(archive, signing: fixture.pinned) == .failure(.signerMismatch))
            // 앞 단계의 codesign 확인을 가짜로 통과시켜도 Security 프레임워크 확인이 거부한다.
            #expect(try await fixture.attempt(archive, signing: fixture.pinned, processes: ScriptedProcessRunner()) == .failure(.signerMismatch))
        }
        #expect(UpdateFailure.signerMismatch.message == "서명한 곳이 지금 앱과 달라서 설치하지 않았어요")
    }

    // 규칙: 같은 인증서로 서명한 뒤 고친 업데이트와 서명 없는 업데이트는 거부한다(서명이 올바르지 않다).
    @Test func tamperedAndUnsignedUpdatesAreRejected() async throws {
        let fixture = try await offThePool { try Fixture.make() }; defer { fixture.finish() }
        let tampered = try await fixture.update(sign: fixture.signedBy(fixture.identityA)) { bundle in
            try Data("changed".utf8).write(to: bundle.appendingPathComponent("Contents/Resources/data.txt"))
        }
        #expect(try await fixture.attempt(tampered, signing: fixture.pinned) == .failure(.signatureInvalid))
        #expect(try await fixture.attempt(tampered, signing: fixture.pinned, processes: ScriptedProcessRunner()) == .failure(.signatureInvalid),
                "codesign 단계를 가짜로 통과시켜도 엄격한 확인이 거부한다")
        let unsigned = try await fixture.update(sign: { _ in })
        let result = try await fixture.attempt(unsigned, signing: fixture.pinned, processes: ScriptedProcessRunner())
        #expect(result == .failure(.signatureInvalid) || result == .failure(.signerMismatch), "\(result)")
    }

    // 규칙: 지금 앱이 ad-hoc이면 서명한 곳을 확인하지 않는다(지금까지처럼 codesign 확인만). 요구 사항은 없다.
    @Test func adHocRunningAppKeepsTodaysBehaviour() async throws {
        let fixture = try await offThePool { try Fixture.make() }; defer { fixture.finish() }
        for sign in [fixture.signedBy(fixture.identityB), TemporarySigningKeychain.adHocSign] {
            let verified = try await fixture.attempt(try await fixture.update(sign: sign), signing: fixture.unpinned).get()
            #expect(verified.signer == .adHoc && verified.requirement == nil)
        }
    }

    // 규칙(상태 기계와 함께): 다른 인증서의 업데이트는 실패로 보이고 임시 폴더를 지우며 지금 앱을 그대로 두고(설치·종료 없음),
    // 그 게시는 이 실행 동안 예약 확인으로 다시 받지 않는다. 고정 서명 앱이라 안내 줄은 없다.
    @MainActor @Test func updaterRejectsOtherSignerAndRemembersIt() async throws {
        let fixture = try await offThePool { try Fixture.make() }; defer { fixture.finish() }
        let archive = try await fixture.update(sign: fixture.signedBy(fixture.identityB))
        let rig = try UpdaterRig(
            source: FakeReleaseSource(releases: [.success(archive.release)], downloads: [.bytes(archive.data), .bytes(archive.data)]),
            signing: fixture.pinned, verifier: UpdateVerifier(processes: SystemProcessRunner(timeout: .seconds(60)), signing: fixture.pinned))
        defer { rig.cleanup() }
        rig.wire(connected: Box(true), quiet: Box(true), notices: Box([]))
        #expect(rig.updater.signer == .identity && rig.updater.signerCaption == nil)
        rig.updater.check(manual: false)
        await rig.updater.waitUntilIdle()
        #expect(rig.updater.state == .failed("서명한 곳이 지금 앱과 달라서 설치하지 않았어요"))
        #expect(rig.workFolders().isEmpty)
        #expect(rig.installer.started.isEmpty && rig.terminator.count == 0 && rig.marker.read() == nil)
        rig.updater.check(manual: false)
        await rig.updater.waitUntilIdle()
        #expect(rig.source.downloadBuilds.count == 1, "같은 빌드·해시는 다시 받지 않는다")
    }

    // 규칙(상태 기계와 함께): 같은 인증서의 업데이트는 설치로 이어지고, 도우미 계획에 지금 앱의 요구 사항과 작업 폴더 안의
    // 요구 사항 파일이 담긴다.
    @MainActor @Test func updaterPassesRequirementToHelper() async throws {
        let fixture = try await offThePool { try Fixture.make() }; defer { fixture.finish() }
        let archive = try await fixture.update(sign: fixture.signedBy(fixture.identityA))
        let rig = try UpdaterRig(
            source: FakeReleaseSource(releases: [.success(archive.release)], downloads: [.bytes(archive.data)]),
            signing: fixture.pinned, verifier: UpdateVerifier(processes: SystemProcessRunner(timeout: .seconds(60)), signing: fixture.pinned))
        defer { rig.cleanup() }
        rig.wire(connected: Box(true), quiet: Box(true), notices: Box([]))
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        #expect(rig.updater.state == .installing(archive.release))
        let plan = try #require(rig.installer.started.first)
        #expect(plan.requirement == TemporarySigningKeychain.requirement(for: fixture.identityA))
        #expect(plan.requirementFile == plan.workFolder.appendingPathComponent("signing-requirement.txt"))
    }

    // 규칙(상태 기계와 함께): 지금 앱이 ad-hoc이면 지금처럼 다른 서명의 업데이트도 설치하고(도우미에 요구 사항 없음),
    // 정보 탭 업데이트 구역의 안내 줄이 켜진다.
    @MainActor @Test func adHocRunningAppShowsCaptionAndInstalls() async throws {
        let fixture = try await offThePool { try Fixture.make() }; defer { fixture.finish() }
        let archive = try await fixture.update(sign: fixture.signedBy(fixture.identityB))
        let rig = try UpdaterRig(
            source: FakeReleaseSource(releases: [.success(archive.release)], downloads: [.bytes(archive.data)]),
            signing: fixture.unpinned, verifier: UpdateVerifier(processes: SystemProcessRunner(timeout: .seconds(60)), signing: fixture.unpinned))
        defer { rig.cleanup() }
        rig.wire(connected: Box(true), quiet: Box(true), notices: Box([]))
        #expect(rig.updater.signer == .adHoc)
        #expect(rig.updater.signerCaption == "이 앱은 고정 서명이 없어 업데이트의 서명을 확인하지 않아요")
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        #expect(rig.updater.state == .installing(archive.release))
        let plan = try #require(rig.installer.started.first)
        #expect(plan.requirement == nil && plan.requirementFile == nil)
        #expect(rig.updater.signerCaption != nil)
    }
}

// 규칙: 정보 탭의 '서명' 값과 안내 줄의 글. 가짜 서명으로 상태 기계가 시작할 때 서명 종류를 읽고, 확인 결과로 바꾼다.
@MainActor @Suite struct UpdateSignerDisplayTests {
    @Test func signerLabelsAndCaptionFollowSignerKind() async throws {
        #expect(SignerKind.identity.label == "고정 인증서")
        #expect(SignerKind.adHoc.label == "ad-hoc")
        let pinned = try UpdaterRig(
            source: FakeReleaseSource(releases: [.success(sampleRelease(build: "202601020000"))], downloads: [.bytes(Data(count: 16))]),
            signing: FakeSigning(signer: .identity(requirement: "identifier \"app.hejo.HEJO\"")))
        defer { pinned.cleanup() }
        #expect(pinned.updater.signer == .identity && pinned.updater.signerCaption == nil)
        // 확인 결과가 ad-hoc이라고 하면(그사이 바뀐 앱) 그것으로 바꾼다.
        pinned.preparer.signer = .adHoc
        pinned.wire(connected: Box(true), quiet: Box(false), notices: Box([]))
        pinned.updater.checkNow()
        await pinned.updater.waitUntilIdle()
        #expect(pinned.updater.signer == .adHoc && pinned.updater.signerCaption != nil)
    }

    // 규칙: 지금 앱의 요구 사항을 읽지 못한 고정 서명 앱은 어떤 업데이트도 받지 않는다.
    @Test func unreadableRequirementRejectsEverything() async throws {
        let base = try makeUpdateTestFolder(); defer { try? FileManager.default.removeItem(at: base) }
        let verifier = UpdateVerifier(processes: ScriptedProcessRunner(), signing: FakeSigning(signer: .identity(requirement: nil)))
        await #expect(throws: UpdateFailure.signerMismatch) { _ = try await verifier.verifySigner(of: base) }
        let invalid = UpdateVerifier(processes: ScriptedProcessRunner(), signing: FakeSigning(signer: .identity(requirement: "x"), result: .invalid))
        await #expect(throws: UpdateFailure.signatureInvalid) { _ = try await invalid.verifySigner(of: base) }
        let other = UpdateVerifier(processes: ScriptedProcessRunner(), signing: FakeSigning(signer: .identity(requirement: "x"), result: .otherSigner))
        await #expect(throws: UpdateFailure.signerMismatch) { _ = try await other.verifySigner(of: base) }
    }
}
