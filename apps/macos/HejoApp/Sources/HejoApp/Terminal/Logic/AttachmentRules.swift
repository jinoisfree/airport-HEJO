// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore
import UniformTypeIdentifiers

/// 올리려고 읽어 둔 파일(메모리에만 있다. 디스크·로그에 쓰지 않는다). 업로드가 끝나면 버린다.
struct PendingFile: Sendable, Equatable {
    var name: String
    var mime: String
    var data: Data
    /// 문서 미리보기에만 쓰며 서버에 보내지 않는다.
    var sourceURL: URL? = nil
}

/// 입력창 첨부 칩 하나(I7). 원본 대신 메모리의 축소본과 업로드 상태만 둔다.
struct AttachmentChip: Identifiable, Equatable, Sendable {
    enum State: Equatable, Sendable {
        case uploading
        case uploaded(Attachment)
        case failed(String)
    }

    var id: String
    var name: String
    var mime: String
    var size: Int
    var kind: AttachmentKind
    var state: State
    var previewPNG: Data? = nil

    var isUploading: Bool { if case .uploading = state { return true } else { return false } }
    var isFailed: Bool { if case .failed = state { return true } else { return false } }
    var uploaded: Attachment? { if case .uploaded(let attachment) = state { return attachment } else { return nil } }
    var uploadedID: String? { uploaded?.id }
}

enum AttachmentRejection: Error, Equatable, Sendable {
    case tooLarge(name: String)
    case empty(name: String)
    case tooManyImages
    case tooMany
    case unreadable(name: String)
    case notAFile(name: String)
    /// 질문창(hejo-v1-2): 한 요청에 싣는 첨부의 합계가 16 MiB(`ATTACHMENT_MAX_BYTES`)를 넘는다.
    case totalTooLarge(name: String)

    var text: String {
        switch self {
        case .tooLarge(let name): return "\(name): 파일 하나는 \(AttachmentRules.limitText)까지 올릴 수 있어요."
        case .empty(let name): return "\(name): 빈 파일은 올릴 수 없어요."
        case .tooManyImages: return "이미지는 한 메시지에 \(ContractConstants.attachmentMaxImages)개까지 붙일 수 있어요."
        case .tooMany: return "첨부는 한 메시지에 \(ContractConstants.attachmentMaxTotal)개까지 붙일 수 있어요."
        case .unreadable(let name): return "\(name): 파일을 읽지 못했어요."
        case .notAFile(let name): return "\(name): 폴더는 올릴 수 없어요."
        case .totalTooLarge(let name): return "\(name): 한 번에 보내는 첨부는 모두 합쳐 \(AttachmentRules.limitText)까지예요."
        }
    }
}

/// 첨부 한도 검사와 파일 읽기(I7). 한도는 계약 상수(`ContractConstants`)를 그대로 쓴다.
enum AttachmentRules {
    static var limitText: String { "\(ContractConstants.attachmentMaxBytes / (1024 * 1024))MB" }

    static func kind(forMime mime: String) -> AttachmentKind { mime.lowercased().hasPrefix("image/") ? .image : .file }

    /// 칩을 더하기 전 검사. 실패한 칩은 개수에 세지 않는다(지우거나 다시 올릴 것이므로).
    static func check(name: String, mime: String, size: Int, existing: [AttachmentChip]) -> AttachmentRejection? {
        if size <= 0 { return .empty(name: name) }
        if size > ContractConstants.attachmentMaxBytes { return .tooLarge(name: name) }
        let live = existing.filter { !$0.isFailed }
        if live.count >= ContractConstants.attachmentMaxTotal { return .tooMany }
        if kind(forMime: mime) == .image, live.filter({ $0.kind == .image }).count >= ContractConstants.attachmentMaxImages {
            return .tooManyImages
        }
        return nil
    }

    /// 파일 크기를 먼저 보고(크면 읽지 않는다) 읽는다.
    static func read(url: URL) -> Result<PendingFile, AttachmentRejection> {
        let name = url.lastPathComponent
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey, .contentTypeKey]) else {
            return .failure(.unreadable(name: name))
        }
        if values.isDirectory == true { return .failure(.notAFile(name: name)) }
        let size = values.fileSize ?? 0
        if size > ContractConstants.attachmentMaxBytes { return .failure(.tooLarge(name: name)) }
        guard let data = try? Data(contentsOf: url) else { return .failure(.unreadable(name: name)) }
        let mime = values.contentType?.preferredMIMEType
            ?? UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        return .success(PendingFile(name: name, mime: mime, data: data, sourceURL: url.isFileURL ? url : nil))
    }

    /// 칩에 보이는 크기(`1.2MB`).
    static func sizeText(_ bytes: Int) -> String {
        if bytes >= 1024 * 1024 { return trimmed(Double(bytes) / (1024 * 1024)) + "MB" }
        if bytes >= 1024 { return trimmed(Double(bytes) / 1024) + "KB" }
        return "\(bytes)B"
    }

    private static func trimmed(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
    }
}
