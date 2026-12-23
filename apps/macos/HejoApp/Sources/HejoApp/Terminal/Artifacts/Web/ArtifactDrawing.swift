import Foundation

/// 직원이 그린 SVG를 그리기 전에 살펴본 것. `<use>`를 겹친 작은 그림 하나가 앱을 멈출 수 있어,
/// 읽을 수 없거나 펼친 모양이 너무 많으면 `nil`이고 그리는 일은 격리된 웹 프로세스에 맡긴다(`ArtifactWebSnapshot.drawing`).
struct ArtifactDrawing {
    /// `<use>`를 모두 펼쳤을 때 그려지는 요소의 한도.
    static let maxElements = 100_000.0

    /// 그림이 스스로 정한 크기. 없으면 브라우저처럼 300×150이다.
    let size: CGSize
    /// 이름 공간을 채운 원문. 빠져 있으면 그림으로 열리지 않는다.
    let source: String

    init?(_ source: String) {
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        // 스스로 이름을 붙인 글(엔티티)도 겹쳐 부풀릴 수 있다. 그림에는 쓸 일이 없다.
        guard !text.contains("<!ENTITY") else { return nil }
        let reader = Reader(), parser = XMLParser(data: Data(text.utf8))
        parser.delegate = reader
        guard parser.parse(), reader.isDrawing, reader.fits(Self.maxElements) else { return nil }
        size = Self.size(reader.root)
        var missing = ""
        if reader.root["xmlns"] == nil { missing += #" xmlns="http://www.w3.org/2000/svg""# }
        if reader.root["xmlns:xlink"] == nil, text.contains("xlink:") { missing += #" xmlns:xlink="http://www.w3.org/1999/xlink""# }
        if !missing.isEmpty, let open = Self.root(in: text) {
            self.source = text.replacingCharacters(in: open, with: "<svg" + missing)
        } else {
            self.source = text
        }
    }

    /// 첫 요소를 여는 자리. 그 앞의 주석과 선언에도 `<svg`가 있을 수 있어 건너뛴다.
    private static func root(in text: String) -> Range<String.Index>? {
        var rest = text[...]
        while true {
            rest = rest.drop { $0.isWhitespace }
            let end = rest.hasPrefix("<!--") ? "-->" : rest.hasPrefix("<?") ? "?>" : rest.hasPrefix("<!") ? ">" : nil
            guard let end else { return rest.hasPrefix("<svg") ? rest.startIndex..<rest.index(rest.startIndex, offsetBy: 4) : nil }
            guard let close = rest.range(of: end) else { return nil }
            rest = rest[close.upperBound...]
        }
    }

    /// 그림 하나만 담은 페이지. `<img>`로 넣은 SVG는 스크립트가 돌지 않고 바깥 것을 읽지 않는다.
    func page(background: UInt32) -> String {
        """
        <!doctype html><style>html,body{margin:0;height:100%;overflow:hidden;background:#\(String(format: "%06X", background))}\
        img{display:block;width:100%;height:100%;object-fit:contain}</style>\
        <img src="data:image/svg+xml;base64,\(Data(source.utf8).base64EncodedString())">
        """
    }

    private static func size(_ root: [String: String]) -> CGSize {
        let box = (root["viewBox"] ?? "").split { $0 == "," || $0.isWhitespace }.compactMap { Double($0) }
        let view = box.count == 4 && box[2] > 0 && box[3] > 0 ? CGSize(width: box[2], height: box[3]) : nil
        let size = switch (length(root["width"]), length(root["height"])) {
        case (let width?, let height?): CGSize(width: width, height: height)
        case (let width?, nil): CGSize(width: width, height: view.map { width * $0.height / $0.width } ?? 150)
        case (nil, let height?): CGSize(width: view.map { height * $0.width / $0.height } ?? 300, height: height)
        case (nil, nil): view ?? CGSize(width: 300, height: 150)
        }
        return CGSize(width: min(max(size.width, 1), 100_000), height: min(max(size.height, 1), 100_000))
    }

    private static func length(_ text: String?) -> Double? {
        guard let text = text?.trimmingCharacters(in: .whitespaces) else { return nil }
        let units = ["px": 1, "pt": 4.0 / 3, "pc": 16, "in": 96, "cm": 96 / 2.54, "mm": 96 / 25.4]
        let unit = units.first { text.hasSuffix($0.key) }
        guard let value = Double(unit == nil ? text : String(text.dropLast(2))), value > 0, value.isFinite else { return nil }
        return value * (unit?.value ?? 1)
    }

    /// 요소의 부모와 `<use>`가 가리키는 이름만 모은다.
    private final class Reader: NSObject, XMLParserDelegate {
        private(set) var root: [String: String] = [:]
        private(set) var isDrawing = false
        private var parents: [Int] = []
        private var targets: [Set<String>] = []
        private var names: [String: Int] = [:]
        private var open: [Int] = []

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String]) {
            if parents.isEmpty {
                root = attributes
                isDrawing = name == "svg"
            }
            let isUse = name == "use" || name.hasSuffix(":use")
            // `xlink`는 다른 이름으로도 부를 수 있고 주소는 `%67`처럼도 적힌다. 가리킬 수 있는 것을 모두 센다.
            let links = isUse ? attributes.filter { $0.key == "href" || $0.key.hasSuffix(":href") }.values : [:].values
            if let id = attributes["id"], names[id] == nil { names[id] = parents.count }
            targets.append(Set(links.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.hasPrefix("#") }.flatMap {
                [String($0.dropFirst()), $0.dropFirst().removingPercentEncoding].compactMap { $0 }
            }))
            parents.append(open.last ?? -1)
            open.append(parents.count - 1)
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) { open.removeLast() }

        /// `<use>`를 한 단씩 펼치며 센다. 스스로를 부르거나 너무 깊게 겹치면 받지 않는다.
        func fits(_ limit: Double) -> Bool {
            var counts = [Double](repeating: 1, count: parents.count)
            for _ in 0..<32 {
                var next = [Double](repeating: 1, count: parents.count)
                for index in parents.indices.reversed() {
                    for name in targets[index] { if let target = names[name] { next[index] += counts[target] } }
                    if parents[index] >= 0 { next[parents[index]] += next[index] }
                }
                if next[0] > limit { return false }
                if next == counts { return true }
                counts = next
            }
            return false
        }
    }
}
