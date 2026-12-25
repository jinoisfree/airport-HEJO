import AppKit
import HejoCore
import UniformTypeIdentifiers
import SwiftUI

// 개발실 사진(계약 **개발실 사진**). 입력창에 붙인 사진은 Paseo 세션으로 가는 글에만 싣고, 기록의 사진은 image 명령으로
// 읽어 메모리에서만 보여 준다. 사진 바이트는 디스크·로그에 쓰지 않는다.

/// 입력창에 붙인 사진 하나. 원본 바이트와 칩에 쓰는 축소본만 메모리에 둔다.
struct StudioPhoto: Identifiable, Equatable {
    let id: String
    let name: String
    let mime: String
    let data: Data
    let preview: NSImage?

    static func == (a: StudioPhoto, b: StudioPhoto) -> Bool { a.id == b.id && a.data == b.data }

    var upload: StudioDevImageUpload { StudioDevImageUpload(mime: mime, data: data) }
}

/// 사진 한도와 형식 검사. 한도는 계약 상수(`ContractConstants`)를 그대로 쓴다.
enum StudioPhotoRules {
    static let mimes: Set<String> = ["image/png", "image/jpeg", "image/gif", "image/webp"]
    static let formatNote = "PNG·JPEG·GIF·WEBP 사진만 붙일 수 있어요."
    static var countNote: String { "사진은 한 번에 \(ContractConstants.attachmentMaxImages)장까지 붙일 수 있어요." }
    static var sizeNote: String { "사진은 모두 합쳐 \(AttachmentRules.limitText)까지 보낼 수 있어요." }
    static let readNote = "사진 파일을 읽지 못했어요."

    /// 더할 수 있으면 nil, 아니면 이유. existing은 이미 붙인 사진이다.
    static func check(_ file: PendingFile, existing: [StudioPhoto]) -> String? {
        guard mimes.contains(file.mime.lowercased()) else { return formatNote }
        guard !file.data.isEmpty else { return readNote }
        guard existing.count < ContractConstants.attachmentMaxImages else { return countNote }
        let total = existing.reduce(file.data.count) { $0 + $1.data.count }
        guard total <= ContractConstants.attachmentMaxBytes else { return sizeNote }
        return nil
    }

    /// 칩·기록에 쓰는 축소본(긴 변 max 픽셀). 그리지 못하면 nil.
    static func thumbnail(_ data: Data, max: CGFloat = 320) -> NSImage? {
        guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = min(1, max / Swift.max(image.size.width, image.size.height))
        let size = NSSize(width: Swift.max(1, (image.size.width * scale).rounded()),
                          height: Swift.max(1, (image.size.height * scale).rounded()))
        let small = NSImage(size: size)
        small.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: size))
        small.unlockFocus()
        return small
    }

    /// "+" 버튼의 사진 고르기 창.
    @MainActor static func openPanel() -> [URL] {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.png, .jpeg, .gif, .webP]
        return panel.runModal() == .OK ? panel.urls : []
    }
}

extension StudioWorkspaceModel {
    /// 지금 입력창 자리에 붙인 사진.
    var photos: [StudioPhoto] { textKey.flatMap { photoDrafts[$0] } ?? [] }

    static let photoLeadNote = "팀장에게는 사진을 보낼 수 없어요. 받는 쪽을 Paseo로 바꾸면 돼요."
    static let photoChatNote = "대화 모드에서는 사진을 보낼 수 없어요."
    static let photoIsolatedNote = "이 작업에는 사진을 보낼 수 없어요."

    /// 사진을 붙일 수 없는 이유. nil이면 붙일 수 있다. 사진은 Paseo 세션으로 가는 글에만 싣는다(계약).
    var photoBlocker: String? {
        guard developer != nil, selectedID != nil else { return Self.noTopicNote }
        if selectedDraft != nil {
            if notReady { return Self.photoChatNote }
            if let lead, lead.profile == developer { return Self.photoLeadNote }   // 팀장 작업의 첫 글은 팀장에게 간다
            return nil
        }
        guard let job = selectedJob else { return Self.noTopicNote }
        if job.isChat { return Self.photoChatNote }
        if !job.isPaseo { return Self.photoIsolatedNote }
        if composingNewTab || otherTab != nil { return nil }
        if job.isLead, recipient(for: job) == "lead" { return Self.photoLeadNote }
        return nil
    }

    /// 입력창 머리의 사진 안내. 붙일 수 있으면 빈 글, 이전 격리 실행 작업은 그 입력창의 기존 안내(note)다.
    func photoReason(otherwise note: String) -> String {
        guard let blocker = photoBlocker else { return "" }
        return blocker == Self.photoIsolatedNote ? note : blocker
    }

    /// 입력창 칩·붙여넣기·"+"를 입력창 값에 싣는다. 붙일 수 없는 자리면 붙이는 동작이 없다.
    func photoBindings(_ bindings: inout ComposerBindings) {
        bindings.photos = photos.map { ComposerPhoto(id: $0.id, name: $0.name, preview: $0.preview) }
        bindings.removePhoto = { [weak self] id in self?.removePhoto(id) }
        guard photoBlocker == nil else { return }
        bindings.attach = { [weak self] in
            guard let self else { return }
            self.addPhotoURLs(self.pickPhotoFiles())
        }
        bindings.pasteImage = { [weak self] file in self?.addPhotos([file]) }
        bindings.pasteURLs = { [weak self] urls in self?.addPhotoURLs(urls) }
    }

    func addPhotoURLs(_ urls: [URL]) {
        var files: [PendingFile] = []
        for url in urls {
            switch AttachmentRules.read(url: url) {
            case .success(let file): files.append(file)
            case .failure(let rejection):
                notePhoto(rejection.text)
                return
            }
        }
        addPhotos(files)
    }

    /// 사진을 지금 입력창 자리에 더한다. 하나라도 규칙에 맞지 않으면 그 이유를 보이고 그 뒤는 더하지 않는다.
    func addPhotos(_ files: [PendingFile]) {
        guard let key = textKey, photoBlocker == nil else { return }
        var list = photoDrafts[key] ?? []
        for file in files {
            if let reason = StudioPhotoRules.check(file, existing: list) {
                notePhoto(reason)
                break
            }
            list.append(StudioPhoto(id: UUID().uuidString, name: file.name, mime: file.mime.lowercased(), data: file.data,
                                    preview: StudioPhotoRules.thumbnail(file.data, max: 96)))
        }
        photoDrafts[key] = list
    }

    func removePhoto(_ id: String) {
        guard let key = textKey else { return }
        photoDrafts[key]?.removeAll { $0.id == id }
        if photoDrafts[key]?.isEmpty == true { photoDrafts[key] = nil }
    }

    /// 보낸 뒤 그 자리의 사진을 비운다. 보내는 동안 바뀐 사진은 남긴다.
    func clearPhotos(_ key: String?, sent: [StudioPhoto]) {
        guard let key, !sent.isEmpty else { return }
        let ids = Set(sent.map(\.id))
        photoDrafts[key]?.removeAll { ids.contains($0.id) }
        if photoDrafts[key]?.isEmpty == true { photoDrafts[key] = nil }
    }

    /// 같은 요청 판정용 열쇠 조각. 사진이 다르면 다른 요청이다.
    nonisolated static func photoKey(_ photos: [StudioPhoto]) -> String {
        photos.isEmpty ? "" : "|photos:" + photos.map(\.id).joined(separator: ",")
    }

    // MARK: 기록 사진

    /// 기록 사진의 축소본. 지금 보는 탭(다른 탭이면 그 탭, 아니면 주 세션)에서 읽는다. 실패하면 nil.
    func photo(_ image: StudioDevTimelineImage, job: StudioDevJob) async -> NSImage? {
        guard jobs.contains(where: { $0.jobID == job.jobID }) else { return nil }
        let token = generation
        let tab = otherTab?.id
        let key = [job.jobID, tab ?? "", image.id].joined(separator: "|")
        if let cached = photoCache[key] { return cached }
        guard let found = try? await client.image(job: job, imageID: image.id, tab: tab),
              token == generation, jobs.contains(where: { $0.jobID == job.jobID }),
              let small = StudioPhotoRules.thumbnail(found.data, max: 640) else { return nil }
        photoCache[key] = small
        return small
    }
}

/// 기록의 사진 줄. 사용자 메시지 바로 뒤에 오른쪽으로 붙고, 누르면 크게 본다. 읽기는 처음 보일 때 한 번이다.
struct StudioTimelinePhotos: View {
    let workspace: StudioWorkspaceModel
    let job: StudioDevJob
    let images: [StudioDevTimelineImage]

    var body: some View {
        HStack(spacing: 8) {
            ForEach(images) { image in
                StudioTimelinePhoto(workspace: workspace, job: job, image: image)
            }
        }
        .padding(.leading, 30)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityIdentifier("studio.paseo.photos")
    }
}

struct StudioTimelinePhoto: View {
    let workspace: StudioWorkspaceModel
    let job: StudioDevJob
    let image: StudioDevTimelineImage
    @Local private var loaded: NSImage? = nil
    @Local private var failed = false
    @Local private var enlarged = false
    @Environment(\.palette) private var palette

    var body: some View {
        Button { if loaded != nil { enlarged = true } } label: {
            Group {
                if let loaded {
                    Image(nsImage: loaded).resizable().scaledToFit()
                } else {
                    VStack(spacing: 4) {
                        Image(systemName: failed ? "exclamationmark.triangle" : "photo")
                        Text(verbatim: failed ? "사진을 불러오지 못했어요" : image.name)
                            .font(.caption2).lineLimit(1).truncationMode(.middle)
                    }
                    .foregroundStyle(palette.cardSubtle)
                    .frame(width: 160, height: 100)
                }
            }
            .frame(maxWidth: 220, maxHeight: 160)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.agentBubbleBorder))
        }
        .buttonStyle(.plain)
        .help(image.name)
        .accessibilityLabel("보낸 사진 " + image.name)
        .task(id: image.id) {
            guard loaded == nil else { return }
            loaded = await workspace.photo(image, job: job)
            failed = loaded == nil
        }
        .popover(isPresented: $enlarged) {
            if let loaded {
                Image(nsImage: loaded).resizable().scaledToFit()
                    .frame(maxWidth: 640, maxHeight: 640).padding(8)
            }
        }
    }
}
