import Foundation
import HejoCore

/// 상태 모델이 쓰는 문구와 오류 해석.
enum ArtifactLibraryText {
    static let offline = "연결이 끊겼어요. 연결되면 다시 해 주세요"
    static let revising = "지금 고치고 있어요. 끝나면 보낼 수 있어요"
    static let trashed = "지운 결과물이에요. 되살리면 고칠 수 있어요"
    static let protected = "개인 기억을 참고한 대화의 결과물이라 다른 대화에서 쓸 수 없어요"
    static let missing = "없거나 완전히 지워진 결과물이에요"
    static let conflict = "그 사이 새 판이 생겼어요. 쓰던 글은 그대로 있어요"

    static func reviseLock(_ block: ArtifactReviseBlock) -> String {
        switch block {
        case .trashed: trashed
        case .topicDeleted: "이 결과물이 나온 대화가 지워져 고쳐 달라고 할 수 없어요"
        case .topicArchived: "보관한 대화예요. 보관을 풀면 고칠 수 있어요"
        case .notMember: "이 직원이 프로젝트에서 빠져 고칠 수 없어요"
        case .unknown: "지금은 고칠 수 없어요"
        }
    }

    /// 아티팩트 오류 코드. 서버의 409는 `HejoError.http`가 아니라 `.conflict`로 오므로 `artifactCode` 대신 본문의 코드를 본다.
    static func code(_ error: any Error) -> ArtifactErrorCode? {
        (error as? HejoError)?.serverMessage?.code.flatMap(ArtifactErrorCode.init(rawValue:))
    }

    /// 충돌 응답이 알려 준 최신 판.
    static func latestVersion(_ error: any Error) -> Int? {
        guard case .number(let value)? = (error as? HejoError)?.serverMessage?.details["version"] else { return nil }
        return Int(exactly: value)
    }

    static func phase(for error: any Error) -> ArtifactPhase {
        guard let error = error as? HejoError else { return .failed("아티팩트를 불러오지 못했어요") }
        if error.isConnectionProblem { return .offline }
        if error.isUnsupportedByServer { return .unsupported }
        if error.isAuthenticationProblem { return .failed("로그인이 끝났어요. 다시 로그인해 주세요") }
        return .failed("아티팩트를 불러오지 못했어요")
    }

    /// 까닭을 아는 오류는 그 까닭을, 모르면 `fallback`을 보인다.
    static func failure(_ error: any Error, _ fallback: String) -> String {
        switch code(error) {
        case .notFound: return missing
        case .versionNotFound: return "그 판을 찾지 못했어요"
        case .collectionNotFound: return "없어진 묶음이에요"
        case .versionConflict: return "그 사이 새 판이 생겼어요. 확인한 뒤 다시 해 주세요"
        case .busy: return "직원이 고치거나 답하는 중이에요. 끝나면 할 수 있어요"
        case .unavailable:
            switch (error as? HejoError)?.serverMessage?.details["reason"]?.stringValue {
            case "topic_deleted": return "이 결과물이 나온 대화가 지워졌어요"
            case "trashed": return "지운 결과물이에요. 먼저 되살려 주세요"
            default: return fallback
            }
        case nil: break
        }
        guard let error = error as? HejoError else { return fallback }
        if error.isConnectionProblem { return offline }
        if error.isUnsupportedByServer { return "서버가 이 기능을 아직 몰라요. 서버의 플러그인을 업데이트해 주세요" }
        switch error {
        case .conflict(.topicArchived, _): return "보관한 대화예요. 먼저 보관을 풀어 주세요"
        case .notAMember: return "이 직원이 프로젝트에서 빠졌어요"
        default: return fallback
        }
    }

    /// 처리한 뒤의 알림. 알릴 것이 없으면 `nil`.
    static func done(_ action: ArtifactBatchAction, count: Int) -> String? {
        switch action {
        case .trash: "\(count)개를 지웠어요"
        case .restore: "되살렸어요"
        case .pin: "고정했어요"
        case .unpin: "고정을 풀었어요"
        case .collect: "묶음에 넣었어요"
        case .uncollect: "묶음에서 뺐어요"
        case .open, .dismiss: nil
        }
    }

    static func failed(_ action: ArtifactBatchAction) -> String {
        switch action {
        case .trash: "지우지 못했어요"
        case .restore: "되살리지 못했어요"
        case .pin: "고정하지 못했어요"
        case .unpin: "고정을 풀지 못했어요"
        case .collect: "묶음에 넣지 못했어요"
        case .uncollect: "묶음에서 빼지 못했어요"
        case .open, .dismiss: "확인 표시를 하지 못했어요"
        }
    }
}

/// 다른 대화에 붙일 파일.
enum ArtifactAttachment {
    /// 파일 이름(확장자 제외)의 최대 UTF-8 바이트. 파일 시스템의 한도 255에 확장자 자리를 남긴다.
    static let nameBytes = 200

    /// 글로 된 결과물의 파일. 파일 종류와 모르는 종류는 `nil`.
    static func text(_ content: ArtifactContent, title: String) -> PendingFile? {
        let form: (ext: String, mime: String)
        switch content.kind {
        case .document: form = ("md", "text/markdown")
        case .table: form = ("csv", "text/csv")
        case .web: form = ("html", "text/html")
        case .image: form = ("svg", "image/svg+xml")
        case .file, .unknown: return nil
        }
        return PendingFile(name: "\(baseName(title)).\(form.ext)", mime: form.mime, data: Data(content.content.utf8))
    }

    /// 사본 파일. 원래 이름을 쓰되 이름과 확장자를 따로 다듬는다.
    static func original(_ file: ArtifactFile, data: Data) -> PendingFile {
        let ext = (file.name as NSString).pathExtension
        let base = baseName(ext.isEmpty ? file.name : (file.name as NSString).deletingPathExtension)
        return PendingFile(name: ext.isEmpty ? base : "\(base).\(ext)", mime: file.mime, data: data)
    }

    /// 제목을 파일 이름으로 쓸 수 있게 다듬는다.
    static func baseName(_ title: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in title.unicodeScalars {
            let bad = "/:\\".unicodeScalars.contains(scalar) || CharacterSet.controlCharacters.contains(scalar)
                && scalar.properties.generalCategory != .format || CharacterSet.newlines.contains(scalar)
            scalars.append(bad ? "-" : scalar)
        }
        var name = String(scalars).trimmingCharacters(in: .whitespaces)
        let dots = name.prefix { $0 == "." }.count
        if dots > 0 { name = String(repeating: "-", count: dots) + name.dropFirst(dots) }
        var short = ""
        var bytes = 0
        for character in name {
            bytes += String(character).utf8.count
            if bytes > nameBytes { break }
            short.append(character)
        }
        short = short.trimmingCharacters(in: .whitespaces)
        return short.isEmpty ? "결과물" : short
    }
}
