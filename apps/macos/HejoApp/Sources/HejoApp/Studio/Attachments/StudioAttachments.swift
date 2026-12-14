import Darwin
import Foundation
import HejoCore

/// 원본 경로·파일명과 거부된 바이트를 보관하지 않는다.
struct StudioAttachments: Sendable {
    private static let fileLimit = 64 * 1024
    private static let totalLimit = 256 * 1024
    private static let extensions: Set<String> = [
        "txt", "md", "markdown", "csv", "json", "yaml", "yml", "toml", "xml",
        "swift", "py", "js", "ts", "jsx", "tsx", "html", "css", "c", "h", "cpp",
        "java", "kt", "go", "rs", "rb", "sh", "sql"
    ]

    private enum Entry: Sendable {
        case accepted(Data)
        case rejected(String)
    }
    private var entries: [Entry] = []

    private static func name(_ index: Int) -> String { "input-\(index + 1).txt" }

    var names: [String] {
        entries.enumerated().map { index, entry in
            switch entry {
            case .accepted: Self.name(index)
            case .rejected(let reason): "첨부 \(index + 1) 차단 · \(reason)"
            }
        }
    }

    var blocked: Bool {
        entries.contains {
            if case .rejected = $0 { return true }
            return false
        }
    }

    /// 빈 목록은 전송 가능하다. 검사 실패 시 일부만 보내는 것도 허용하지 않는다.
    var payload: [String: Data]? {
        var result: [String: Data] = [:]
        for (index, entry) in entries.enumerated() {
            guard case .accepted(let bytes) = entry else { return nil }
            result[Self.name(index)] = bytes
        }
        return result
    }

    mutating func remove(_ index: Int) {
        guard entries.indices.contains(index) else { return }
        entries.remove(at: index)
    }

    mutating func add(_ urls: [URL]) {
        for url in urls {
            guard entries.count < ContractConstants.attachmentMaxTotal else {
                entries.append(.rejected("첨부 개수 초과"))
                return
            }
            do {
                add(try Self.read(url))
            } catch {
                entries.append(.rejected("파일 읽기 또는 크기 검사 실패"))
            }
        }
    }

    private static func read(_ url: URL) throws -> PendingFile {
        guard url.isFileURL, (url.host ?? "").isEmpty, !url.path.contains("\0"),
              extensions.contains(url.pathExtension.lowercased())
        else { throw CocoaError(.fileReadUnsupportedScheme) }
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw CocoaError(.fileReadUnknown) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size > 0, info.st_size <= fileLimit,
              let bytes = try handle.read(upToCount: fileLimit + 1), bytes.count == info.st_size
        else { throw CocoaError(.fileReadCorruptFile) }
        return PendingFile(name: url.lastPathComponent, mime: "text/plain", data: bytes)
    }

    mutating func add(_ file: PendingFile) {
        guard entries.count < ContractConstants.attachmentMaxTotal else {
            entries.append(.rejected("첨부 개수 초과"))
            return
        }
        let mime = file.mime.lowercased()
        guard Self.extensions.contains((file.name as NSString).pathExtension.lowercased()),
              mime.hasPrefix("text/") || ["application/json", "application/xml", "application/javascript"].contains(mime)
        else {
            entries.append(.rejected("텍스트 파일만 지원"))
            return
        }
        let total = entries.reduce(file.data.count) { count, entry in
            if case .accepted(let bytes) = entry { return count + bytes.count }
            return count
        }
        guard file.data.count <= Self.fileLimit, total <= Self.totalLimit else {
            entries.append(.rejected("파일당 64 KiB · 합계 256 KiB 초과"))
            return
        }
        do {
            guard let text = String(data: file.data, encoding: .utf8),
                  StudioDevelopment.safe(text, maxBytes: Self.fileLimit),
                  text.range(of: #"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]|\p{Cf}"#, options: .regularExpression) == nil
            else { throw CocoaError(.fileReadCorruptFile) }
            try StudioPublisher.inspect(Data(text.precomposedStringWithCompatibilityMapping.utf8))
            entries.append(.accepted(file.data))
        } catch {
            entries.append(.rejected("UTF-8 또는 개인정보 검사 실패"))
        }
    }
}
