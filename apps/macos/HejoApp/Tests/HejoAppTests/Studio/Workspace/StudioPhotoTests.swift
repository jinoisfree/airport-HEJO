import AppKit
import Foundation
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

/// 개발실 사진(계약 **개발실 사진**): Paseo 세션으로 가는 입력창에만 붙이기·붙여넣기·보내기, 기록의 사진 줄과 읽기.
@MainActor
struct StudioPhotoTests {
    typealias F = StudioFixture
    typealias Item = StudioDevTimelineItem

    private func make(_ jobs: [StudioDevJob], lead: StudioDevLead? = nil) async -> (StudioWorkspaceModel, FakeStudioSessionClient) {
        let fake = FakeStudioSessionClient()
        await fake.setJobs(jobs)
        await fake.setLead(lead)
        let ids = StudioIDs()
        let model = StudioWorkspaceModel(client: fake, makeID: { ids.next() })
        model.agents = F.agents
        await model.configure(developer: "dev", server: "server-1")
        return (model, fake)
    }

    /// 실제로 그릴 수 있는 작은 PNG.
    private static let png = makePNG(width: 2, height: 2)

    private static func makePNG(width: Int, height: Int) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }

    @Test func thumbnailsKeepBothDimensionsDrawable() {
        #expect(StudioPhotoRules.thumbnail(Self.png, max: 96)?.size == NSSize(width: 2, height: 2))
        let wide = Self.makePNG(width: 1024, height: 1)
        let tall = Self.makePNG(width: 1, height: 1024)
        #expect(StudioPhotoRules.thumbnail(wide, max: 96)?.size == NSSize(width: 96, height: 1))
        #expect(StudioPhotoRules.thumbnail(tall, max: 96)?.size == NSSize(width: 1, height: 96))
        #expect(StudioPhotoRules.thumbnail(Data(), max: 96) == nil)
    }

    private func file(_ mime: String = "image/png", name: String = "붙여넣은 이미지.png", data: Data = png) -> PendingFile {
        PendingFile(name: name, mime: mime, data: data)
    }

    // MARK: 입력창

    @Test func failedRosterRefreshPreservesDraftAndUnknownCreate() async throws {
        let api = FakeSettingsAPI(configs: ["dev": FakeSettingsAPI.sampleConfig(), "helper": FakeSettingsAPI.sampleConfig()])
        let settings = AgentSettingsModel(api: api, confirmation: MockConfirmation())
        let fake = FakeStudioSessionClient()
        await fake.setListModels([F.modelA])
        let view = StudioWorkspace(model: settings, client: fake, push: FakePushReviewClient()) { EmptyView() }
        let workspace = view.workspace
        func refresh() async {
            await settings.refreshOnOpen()
            let server = settings.studioServerGeneration.uuidString
            workspace.agents = settings.confirmedAgents
            settings.reconcileStudioAssignment(lead: .none)
            await workspace.configure(developer: settings.studioAssignment.profile, server: server, client: fake)
        }
        await refresh()
        try #require(workspace.developer == "dev")
        workspace.newProject()
        workspace.setBeneficiary("helper")
        workspace.text = "사진을 확인해 줘"
        workspace.addPhotos([file()])
        let photo = try #require(workspace.photos.first)
        await fake.script("create", .failure(F.lost))
        await workspace.send()
        let id = try #require(await fake.calls.first { $0.command == "create" }?.requestID)

        api.agentListOverride = { throw SettingsAPIError.failed(message: "목록 조회 실패") }
        await refresh()
        #expect(settings.message == "목록 조회 실패" && settings.agents.isEmpty && settings.profile == nil)
        #expect(workspace.developer == "dev" && workspace.text == "사진을 확인해 줘" && workspace.photos == [photo])
        api.agentListOverride = nil
        await refresh()
        #expect(workspace.developer == "dev" && workspace.text == "사진을 확인해 줘" && workspace.photos == [photo])
        await fake.script("create", .success(F.paseo("j1")))
        await workspace.send()
        #expect(await fake.calls.filter { $0.command == "create" }.map(\.requestID) == [id, id])

        workspace.newProject()
        workspace.text = "담당 삭제 전"
        workspace.addPhotos([file()])
        api.agentListOverride = { [] }
        await refresh()
        #expect(settings.message == nil && workspace.developer == nil && !workspace.hasUnsentWork)
    }

    @Test func pollingPicksUpQuoteAfterEpochRecovery() async throws {
        let settings = AgentSettingsModel(api: FakeSettingsAPI(), confirmation: MockConfirmation())
        let fake = FakeStudioSessionClient()
        let view = StudioWorkspace(model: settings, client: fake, push: FakePushReviewClient()) { EmptyView() }
        let workspace = view.workspace
        await fake.setEpoch(.failure(F.lost))
        settings.studioInbox.put(quote: "맡긴 내용", from: "도우미", dbEpoch: "epoch-1")
        await workspace.configure(developer: "dev", server: settings.studioServerGeneration.uuidString)
        _ = workspace.receiveInbox()
        try #require(workspace.dbEpoch == nil && workspace.inbox.draft != nil && workspace.drafts.isEmpty)
        await fake.setEpoch(.success("epoch-1"))
        await view.poll()
        #expect(workspace.dbEpoch == "epoch-1")
        #expect(workspace.inbox.draft == nil && workspace.text.contains("> 맡긴 내용"))
        await view.poll()
        #expect(workspace.drafts.count == 1)
        #expect(await fake.count("create") == 0)
    }

    @Test func studioDraftSurvivesViewRecreation() async throws {
        let settings = AgentSettingsModel(api: FakeSettingsAPI(), confirmation: MockConfirmation())
        let fake = FakeStudioSessionClient()
        func open() async -> StudioWorkspaceModel {
            let view = StudioWorkspace(model: settings, client: fake, push: FakePushReviewClient()) { EmptyView() }
            await view.workspace.configure(developer: "dev", server: settings.studioServerGeneration.uuidString, client: fake)
            return view.workspace
        }
        do {
            let first = await open()
            first.newProject()
            first.text = "보내지 않은 요청"
            first.addPhotos([file()])
            try #require(first.photos.count == 1)
        }
        await fake.setJobs([F.paseo("j1")])
        let returned = await open()
        #expect(returned.jobs.map(\.jobID) == ["j1"])
        #expect(returned.text == "보내지 않은 요청")
        #expect(returned.photos.count == 1)
        await returned.configure(developer: "other", server: settings.studioServerGeneration.uuidString)
        #expect(!returned.hasUnsentWork)
    }

    @Test func photoOnlyDraftStaysSeparateFromNewProjects() async throws {
        let (model, _) = await make([F.paseo("j1")])
        model.newProject()
        let original = try #require(model.selectedID)
        model.addPhotos([file()])
        let photo = try #require(model.photos.first)
        #expect(model.hasUnsentWork)

        model.newProject()
        let empty = try #require(model.selectedID)
        #expect(empty != original)
        #expect(model.photos.isEmpty)
        #expect(model.hasUnsentWork)
        model.newProject()
        #expect(model.selectedID == empty)

        await model.select(original)
        #expect(model.photos == [photo])
        model.removePhoto(photo.id)
        #expect(!model.hasUnsentWork)
    }

    @Test func creatingProjectKeepsPhotosAddedWhileSending() async throws {
        let (model, fake) = await make([F.paseo("j1")])
        model.newProject()
        model.setBeneficiary("helper")
        model.text = "첫 요청"
        model.addPhotos([file()])
        let gate = StudioGate()
        await fake.hold("create", gate)
        await fake.script("create", .success(F.paseo("j2")))
        let sending = Task { await model.send() }
        #expect(await waitFor { await fake.count("create") == 1 })
        model.addPhotos([file(name: "next.png")])
        await gate.open()
        await sending.value

        #expect(model.selectedID == "j2")
        #expect(model.text.isEmpty)
        #expect(model.photos.map(\.name) == ["next.png"])
        model.removePhoto(try #require(model.photos.first).id)
        #expect(!model.hasUnsentWork)
    }

    @Test func paseoComposerAcceptsPastedPhotosAndSendsThem() async throws {
        let job = F.paseo("j1")
        let (model, fake) = await make([job])
        var bindings = model.paseoComposerBindings { _ in }
        #expect(bindings.attach != nil && bindings.pasteImage != nil && bindings.pasteURLs != nil)
        #expect(bindings.disabledReason.isEmpty, "사진을 붙일 수 있으면 '첨부 지원 안 함' 안내가 없다")
        bindings.pasteImage?(file())
        bindings = model.paseoComposerBindings { _ in }
        #expect(bindings.photos.count == 1 && bindings.photos[0].preview != nil)

        model.text = "이 화면처럼 고쳐 줘"
        await fake.script("message", .success(job))
        await model.send()
        let calls = await fake.photoCalls
        #expect(calls.count == 1 && calls[0].command == "message" && calls[0].mimes == ["image/png"])
        #expect(model.photos.isEmpty, "보낸 뒤에는 칩을 비운다")
    }

    @Test func removingAPhotoDropsItBeforeSending() async {
        let (model, _) = await make([F.paseo("j1")])
        model.addPhotos([file(), file()])
        #expect(model.photos.count == 2)
        model.removePhoto(model.photos[0].id)
        #expect(model.photos.count == 1)
    }

    /// 결과를 모르는 요청은 사진까지 그대로 다시 보내고, 사진이 바뀌면 새 요청이다. 붙이지 못한 사진은 바뀐 것이 아니다.
    @Test func changedPhotosAreSentAsNewRequest() async {
        let (model, fake) = await make([F.paseo("j1")])
        model.text = "이 화면 봐 줘"
        await fake.script("message", .failure(F.lost))
        await model.send()
        model.addPhotos([file("image/heic", name: "a.heic")])
        await fake.script("message", .failure(F.lost))
        await model.send()
        model.addPhotos([file()])
        await fake.script("message", .failure(F.lost))
        await model.send()
        await fake.script("message", .success(F.paseo("j1", revision: 1)))
        await model.send()
        let ids = await fake.calls.filter { $0.command == "message" }.map(\.requestID)
        #expect(ids.count == 4 && ids[0] == ids[1] && ids[1] != ids[2] && ids[2] == ids[3])
        #expect(await fake.photoCalls.map(\.mimes) == [[], [], ["image/png"], ["image/png"]])
        #expect(!model.hasUnsentWork)
    }

    @Test func photoRulesRefuseOtherFormatsAndLimits() async {
        let (model, _) = await make([F.paseo("j1")])
        model.addPhotos([file("image/heic", name: "a.heic")])
        #expect(model.photos.isEmpty && model.error == StudioPhotoRules.formatNote)
        model.addPhotos(Array(repeating: file(), count: ContractConstants.attachmentMaxImages + 1))
        #expect(model.photos.count == ContractConstants.attachmentMaxImages && model.error == StudioPhotoRules.countNote)
        #expect(StudioPhotoRules.check(file(data: Data()), existing: []) == StudioPhotoRules.readNote)
    }

    @Test func photosStayPerComposerSlot() async {
        let (model, _) = await make([F.paseo("j1"), F.paseo("j2")])
        model.addPhotos([file()])
        await model.select("j2")
        #expect(model.photos.isEmpty)
        await model.select("j1")
        #expect(model.photos.count == 1)
    }

    @Test func leadRecipientRefusesPhotosUntilPaseoIsChosen() async {
        let job = F.leadJob("j1", session: "ses-1")
        let (model, fake) = await make([job], lead: F.leadPerson)
        var bindings = model.leadComposerBindings(open: { _ in }, chooseRecipient: {})
        #expect(bindings.attach == nil && bindings.pasteImage == nil)
        #expect(bindings.disabledReason == StudioWorkspaceModel.photoLeadNote)

        model.chooseRecipient("paseo")
        bindings = model.leadComposerBindings(open: { _ in }, chooseRecipient: {})
        #expect(bindings.attach != nil && bindings.disabledReason.isEmpty)
        model.addPhotos([file()])
        model.text = "이 화면 봐 줘"
        #expect(model.canSend)

        // 사진을 붙인 채 받는 쪽을 팀장으로 바꾸면 사진을 뺄 때까지 보내지 않는다.
        model.chooseRecipient("lead")
        #expect(!model.canSend)
        await model.send()
        #expect(await fake.photoCalls.isEmpty)
    }

    @Test func chatAndIsolatedJobsKeepTheOldNote() async {
        let (chat, _) = await make([F.chat("c1")])
        let chatBindings = chat.chatComposerBindings()
        #expect(chatBindings.attach == nil && chatBindings.pasteImage == nil)
        let (isolated, _) = await make([F.job("i1")])
        let bindings = isolated.composerBindings { _ in }
        #expect(bindings.attach == nil && bindings.disabledReason == StudioWorkspaceModel.unsupportedNote)
    }

    @Test func cancellingNewTabDiscardsOnlyItsOwnPhotosAndText() async {
        let job = F.paseo("j1", capabilities: F.paseoCapabilities + ["tab_create"])
        let (model, fake) = await make([job])
        model.text = "기존 초안"
        model.addPhotos([file(name: "main.png")])
        let existing = model.photos
        model.beginNewTab()
        model.text = "새 초안"
        model.addPhotos([file(name: "new.png")])
        #expect(model.photos.map(\.name) == ["new.png"])
        model.cancelNewTab()
        #expect(model.text == "기존 초안" && model.photos == existing)
        model.beginNewTab()
        #expect(model.text.isEmpty && model.photos.isEmpty)
        #expect(await fake.photoCalls.isEmpty)
    }

    @Test func newTabSendsItsPhotosWithTheFirstRequest() async {
        let job = F.paseo("j1", capabilities: F.paseoCapabilities + ["tab_create"])
        let (model, fake) = await make([job])
        model.beginNewTab()
        #expect(model.composingNewTab)
        model.addPhotos([file()])
        model.text = "따로 봐 줘"
        await fake.script("tab_create", .success(job))
        await model.send()
        let calls = await fake.photoCalls
        #expect(calls.map(\.command) == ["tab_create"] && calls[0].mimes == ["image/png"])
    }

    // MARK: 기록

    @Test func timelinePhotosFollowTheirMessage() {
        let photo = StudioDevTimelineImage(id: "upload_1", name: "image.png", mime: "image/png", size: 70)
        let rows = StudioWorkspaceModel.paseoRows([
            Item(seq: 1, kind: "user_message", actor: "user", summary: "봐 줘", text: "봐 줘", origin: "hejo", images: [photo]),
            Item(seq: 2, kind: "user_message", actor: "user", summary: "", text: "", origin: "paseo", images: [photo]),
            Item(seq: 3, kind: "assistant_message", actor: "parent", summary: "봤어요", text: "봤어요")
        ])
        #expect(rows == [
            .message(seq: 1, actor: "user", text: "봐 줘"),
            .photos(seq: 1, images: [photo]),
            .photos(seq: 2, images: [photo]),
            .message(seq: 3, actor: "parent", text: "봤어요")
        ])
        #expect(Set(rows.map(\.id)).count == rows.count, "사진 줄의 id는 메시지 줄과 겹치지 않는다")
    }

    @Test func timelinePhotoCannotCrossConnection() async {
        let job = F.paseo("j1")
        let (model, fake) = await make([job])
        await fake.scriptImage("upload_1", Self.png)
        let photo = StudioDevTimelineImage(id: "upload_1", name: "image.png", mime: "image/png", size: Self.png.count)
        #expect(await model.photo(photo, job: job) != nil)
        await fake.reconnect()
        #expect(await model.photo(photo, job: job) == nil)
        #expect(model.photoCache.isEmpty)
    }

    @Test func timelinePhotoIsReadOnceAndCachedInMemory() async {
        let job = F.paseo("j1")
        let (model, fake) = await make([job])
        await fake.scriptImage("upload_1", Self.png)
        let photo = StudioDevTimelineImage(id: "upload_1", name: "image.png", mime: "image/png", size: Self.png.count)
        #expect(await model.photo(photo, job: job) != nil)
        #expect(await model.photo(photo, job: job) != nil)
        let calls = await fake.imageCalls
        #expect(calls.count == 1 && calls[0].imageID == "upload_1" && calls[0].tab == nil)
        let missing = StudioDevTimelineImage(id: "upload_9", name: "x.png", mime: "image/png", size: 1)
        #expect(await model.photo(missing, job: job) == nil)
    }
}
