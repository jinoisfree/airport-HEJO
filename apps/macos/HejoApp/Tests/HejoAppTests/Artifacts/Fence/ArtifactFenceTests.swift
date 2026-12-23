// 시험 T-01의 Swift 쪽: 플러그인과 앱이 함께 쓰는 펜스 사례와, 채팅 조각·긴 글 판정.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

private struct FenceCases: Decodable {
    struct Expected: Decodable {
        var slug: String
        var kind: String
        var title: String
        var note: String
        var content: String
        var path: String?
        var detected: Bool
    }

    struct Repeat: Decodable {
        var token: String
        var char: String
        var count: Int
    }

    struct Case: Decodable {
        var name: String
        var text: String
        var expected: [Expected]
        var outside: String
        var `repeat`: Repeat?

        func expanded(_ value: String) -> String {
            guard let rule = `repeat` else { return value }
            return value.replacingOccurrences(of: rule.token, with: String(repeating: rule.char, count: rule.count))
        }
    }

    var cases: [Case]

    static func load() throws -> [Case] {
        // 이 파일 → Fence → Artifacts → HejoAppTests → Tests → HejoApp → macos → apps → 저장소 최상위.
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<8 { url.deleteLastPathComponent() }
        let data = try Data(contentsOf: url.appendingPathComponent("docs/artifact-fence-cases.json"))
        return try JSONDecoder().decode(FenceCases.self, from: data).cases
    }
}

@Suite("아티팩트 펜스")
struct ArtifactFenceTests {
    private func blocks(_ segments: [ArtifactFenceSegment]) -> [ArtifactFenceBlock] {
        segments.compactMap { if case .artifact(let block) = $0 { block } else { nil } }
    }

    private func document(_ slug: String, _ title: String = "제목", _ content: String = "안") -> String {
        "````hejo-artifact id=\"\(slug)\" type=\"document\" title=\"\(title)\"\n\(content)\n````"
    }

    private func making(_ title: String, _ kind: ArtifactKind = .document) -> ArtifactChatPiece {
        .chip(ArtifactChipModel(title: title, kind: kind, state: .making))
    }

    @Test func 공통_사례와_같은_결과를_낸다() throws {
        let cases = try FenceCases.load()
        #expect(cases.count > 40)
        for item in cases {
            let name = Comment(rawValue: item.name)
            let text = item.expanded(item.text)
            let segments = ArtifactFence.segments(text)
            let found = blocks(segments)
            try #require(found.count == item.expected.count, name)
            for (block, expected) in zip(found, item.expected) {
                #expect(block.slug == expected.slug, name)
                #expect(block.kind.rawValue == expected.kind, name)
                #expect(block.title == expected.title, name)
                #expect(block.note == expected.note, name)
                // 글이 길어 값 대신 같은지만 보인다.
                let sameContent = block.content == item.expanded(expected.content)
                #expect(sameContent, name)
                #expect(block.path == expected.path, name)
                #expect(block.detected == expected.detected, name)
            }
            let sameOutside = ArtifactFence.plainText(text).replacingOccurrences(of: "\r\n", with: "\n") == item.expanded(item.outside)
            #expect(sameOutside, name)

            var joined = ""
            var hasPending = false
            for segment in segments {
                switch segment {
                case .text(let value): joined += value
                case .artifact(let block): joined += block.raw
                case .pending: hasPending = true
                }
            }
            #expect(hasPending || Array(joined.utf8) == Array(text.utf8), name)
            #expect(hasPending == (item.name == "안 닫힘"), name)
        }
    }

    @Test func 닫히지_않은_결과물은_앞글과_제목만_남긴다() {
        let head = "앞\n"
        #expect(ArtifactFence.segments(head + "````hejo-artifact id=\"a\" type=\"table\" title=\"비교표\"\n가,나")
            == [.text(head), .pending(title: "비교표", kind: .table)])
        // 잘못된 펜스와 이미 쓴 id는 닫혀도 결과물이 되지 않는다.
        let invalid = "````hejo-artifact id=\"A\" type=\"table\" title=\"비교표\"\n가,나"
        #expect(ArtifactFence.segments(invalid) == [.text(invalid)])
        let again = document("a") + "\n````hejo-artifact id=\"a\" type=\"document\" title=\"둘째\"\n2"
        #expect(ArtifactFence.segments(again).count == 2)
        #expect(!ArtifactFence.segments(again).contains(.pending(title: "둘째", kind: .document)))
    }

    // MARK: 채팅 조각

    @Test func 답이_오는_중이면_펜스는_만드는_중_칩이다() {
        let html = "```html\n<html></html>\n```"
        let text = "앞\n\n" + document("a", "첫째") + "\n\n" + html + "\n````hejo-artifact id=\"b\" type=\"web\" title=\"둘째\"\n<ht"
        #expect(ArtifactFence.pieces(text, artifacts: [], streaming: true)
            == [.markdown("앞"), making("첫째"), .markdown(html), making("둘째", .web)])
        // 여는 줄이 다 오기 전에도 원문을 보이지 않는다.
        #expect(ArtifactFence.pieces("````hejo-artifact id=\"b\" ty", artifacts: [], streaming: true) == [making("새 결과물")])
        #expect(ArtifactFence.pieces("````hejo-artifact id=\"b\" type=\"web\" title=\"요금\"", artifacts: [], streaming: true)
            == [making("요금", .web)])
    }

    @Test func 저장된_것은_서버의_제목과_판으로_보인다() {
        let svg = "```svg\n<svg>1</svg>\n```"      // 사례 파일의 id: image-efb22151
        let text = document("a", "답의 제목") + "\n" + svg + "\n끝"
        let artifacts = [
            MessageArtifact(artifactID: "art_1", version: 3, slug: "a", kind: .document, title: "바꾼 이름"),
            MessageArtifact(artifactID: "art_2", version: 1, slug: "image-efb22151", kind: .image, title: "그림"),
        ]
        #expect(ArtifactFence.pieces(text, artifacts: artifacts, streaming: false) == [
            .chip(ArtifactChipModel(title: "바꾼 이름", kind: .document, state: .saved(artifactID: "art_1", version: 3))),
            .chip(ArtifactChipModel(title: "그림", kind: .image, state: .saved(artifactID: "art_2", version: 1))),
            .markdown("끝"),
        ])
    }

    @Test func 저장되지_않은_것은_원문으로_남고_파일만_못_가져왔다고_알린다() {
        let kept = "앞\n" + document("a") + "\n```svg\n<svg/>\n```"
        #expect(ArtifactFence.pieces(kept, artifacts: [], streaming: false) == [.markdown(kept)])
        let file = "````hejo-artifact id=\"r\" type=\"file\" title=\"보고서\" path=\"out/a.pdf\"\n````"
        #expect(ArtifactFence.pieces(kept + "\n" + file, artifacts: [], streaming: false)
            == [.markdown(kept), .chip(ArtifactChipModel(title: "보고서", kind: .file, state: .fileMissing))])
        let unclosed = "앞\n````hejo-artifact id=\"a\" type=\"document\" title=\"t\"\n안"
        #expect(ArtifactFence.pieces(unclosed, artifacts: [], streaming: false) == [.markdown(unclosed)])
        #expect(ArtifactFence.pieces("", artifacts: [], streaming: false).isEmpty)
    }

    @Test func 긴_글은_결과물을_빼고_모든_조각을_더해_정한다() {
        let half = String(repeating: "가", count: 10_000), big = document("a", "t", String(repeating: "나", count: 50_000))
        #expect(ArtifactFence.isLong(ArtifactFence.pieces(half + "\n" + big + "\n" + half, artifacts: [], streaming: true)))
        #expect(!ArtifactFence.isLong(ArtifactFence.pieces(half + "\n" + big + "\n끝", artifacts: [], streaming: true)))
    }

    @Test func 십만_자_답이_조금씩_늘어도_빠르다() {
        let line = "가나다라마바사 아자차카타파하, 값 1234.\n"
        let head = "정리했어요.\n" + document("a", "첫째", String(repeating: line, count: 1_800))
            + "\n````hejo-artifact id=\"b\" type=\"document\" title=\"둘째\"\n"
        var text = head + String(repeating: line, count: 1_800)
        #expect(ArtifactLimits.count(text) > 90_000)
        var last: [ArtifactChatPiece] = []
        let time = ContinuousClock().measure {
            for _ in 0..<50 {
                text += line
                last = ArtifactFence.pieces(text, artifacts: [], streaming: true)
            }
        }
        #expect(last == [.markdown("정리했어요."), making("첫째"), making("둘째")])
        // 최적화하지 않은 시험 빌드와 바쁜 기기를 감안한 넉넉한 한도(한 번에 20ms).
        #expect(time < .seconds(1))
    }
}
