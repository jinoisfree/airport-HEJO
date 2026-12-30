import Foundation
import HejoCore

/// 서버가 가린 값만 사용한다. 요약에 없는 인자도 본문에 모두 남긴다.
struct HubPermission {
    let summary: String
    let body: String

    static func visible(_ text: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x061C, 0x200E...0x200F, 0x202A...0x202E, 0x2066...0x2069:
                result += String(format: "⟦U+%04X⟧", scalar.value)
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    init(_ request: HubRequest) {
        let raw = Self.visible(request.detail)
        let title = Self.visible(request.title)
        guard let object = try? JSONSerialization.jsonObject(with: Data(request.detail.utf8)) as? [String: Any] else {
            summary = title + "\n" + raw
            body = raw
            return
        }
        let name = object["name"] as? String ?? title
        let input = object["input"] ?? object["detail"]
        let fields = input as? [String: Any] ?? object
        let keys = ["command", "cmd", "file_path", "filePath", "path", "url", "address"]
        var lines = keys.compactMap { fields[$0] as? String }
        if let value = input as? String { lines.append(value) }
        if let desc = object["description"] as? String { lines.append(desc) }
        if let desc = fields["description"] as? String, !lines.contains(desc) { lines.append(desc) }
        let action = lines.isEmpty ? raw : lines.joined(separator: "\n")
        summary = Self.visible(name + "\n" + action)
        // 짧은 단일 인자는 모든 필드를 그대로 풀어 쓴다. 추가 인자가 있으면 원문도 남긴다.
        if Set(object.keys) == ["name", "input"], object["name"] is String,
           fields.count == 1, let key = fields.keys.first, keys.contains(key),
           let value = fields[key] as? String, !value.isEmpty, !value.contains("\n") {
            let label = ["command", "cmd"].contains(key) ? "명령" : (["url", "address"].contains(key) ? "주소" : "경로")
            body = Self.visible(name + "\n" + label + "  " + value)
            return
        }
        if let diff = fields["unifiedDiff"] as? String { lines.append(diff) }
        if let plan = fields["plan"] as? String { lines.append(plan) }
        body = lines.isEmpty ? raw : Self.visible(name + "\n" + lines.joined(separator: "\n")) + "\n\n요청 원문\n" + raw
    }
}

extension HubRequest {
    var preview: String {
        if let first = questions.first { return HubPermission.visible(first.question) }
        return HubPermission(self).summary
    }
}
