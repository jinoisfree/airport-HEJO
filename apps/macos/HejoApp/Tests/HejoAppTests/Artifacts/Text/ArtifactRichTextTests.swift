// T-10b 문서: 마크다운이 종이 위의 서식 글로 빠짐없이 바뀌는가. 자료와 기대값은 손으로 만들었다.
import AppKit
import Testing

@testable import HejoApp

@Suite struct ArtifactRichTextTests {
    /// `text`가 처음 나오는 자리의 서식.
    private func attributes(_ rich: NSAttributedString, _ text: String, sourceLocation: SourceLocation = #_sourceLocation) throws -> [NSAttributedString.Key: Any] {
        let range = (rich.string as NSString).range(of: text)
        try #require(range.location != NSNotFound, "'\(text)'가 없다", sourceLocation: sourceLocation)
        return rich.attributes(at: range.location, effectiveRange: nil)
    }

    private func hex(_ value: Any?) -> UInt32? {
        guard let color = (value as? NSColor)?.usingColorSpace(.sRGB) else { return nil }
        func channel(_ value: CGFloat) -> UInt32 { UInt32((value * 255).rounded()) }
        return channel(color.redComponent) << 16 | channel(color.greenComponent) << 8 | channel(color.blueComponent)
    }

    private func cell(_ attributes: [NSAttributedString.Key: Any]) -> NSTextTableBlock? {
        (attributes[.paragraphStyle] as? NSParagraphStyle)?.textBlocks.last as? NSTextTableBlock
    }

    private func traits(_ attributes: [NSAttributedString.Key: Any]) -> NSFontDescriptor.SymbolicTraits {
        (attributes[.font] as? NSFont)?.fontDescriptor.symbolicTraits ?? []
    }

    // MARK: 글자

    @Test func 제목과_문단은_시안의_크기와_종이_색을_쓴다() throws {
        let rich = ArtifactRichText.make("# 큰 제목\n\n## 중간 제목\n\n### 작은 제목\n\n본문 글")
        #expect(rich.string == "큰 제목\n중간 제목\n작은 제목\n본문 글\n")
        let expected: [(String, CGFloat, Bool)] = [("큰 제목", 28, true), ("중간", 17, true), ("작은", 15, true), ("본문", 15, false)]
        for (text, size, bold) in expected {
            let found = try attributes(rich, text)
            #expect((found[.font] as? NSFont)?.pointSize == size, "\(text)")
            #expect(traits(found).contains(.bold) == bold, "\(text)")
            #expect(hex(found[.foregroundColor]) == 0x23262D)
        }
    }

    @Test func 글자_서식이_모두_남는다() throws {
        let rich = ArtifactRichText.make("""
        **굵게** *slanted* *기울임* ~~취소~~ <u>밑줄</u> <span color="빨강">빨강</span> `code` [주소](https://example.com/a) 보통 @민수 HJ001
        """)
        #expect(rich.string == "굵게 slanted 기울임 취소 밑줄 빨강 code 주소 보통 @민수 HJ001\n")
        #expect(traits(try attributes(rich, "굵게")).contains(.bold))
        #expect(traits(try attributes(rich, "slanted")).contains(.italic))
        // 한글에는 기울임꼴이 없어 글자를 기울인다.
        #expect(try attributes(rich, "기울임")[.obliqueness] as? Double ?? 0 > 0)
        #expect(try attributes(rich, "취소")[.strikethroughStyle] as? Int == NSUnderlineStyle.single.rawValue)
        #expect(try attributes(rich, "밑줄")[.underlineStyle] as? Int == NSUnderlineStyle.single.rawValue)
        let red = try #require(hex(try attributes(rich, "빨강")[.foregroundColor]))
        #expect(red >> 16 > (red >> 8) & 0xFF && red >> 16 > red & 0xFF)
        #expect(MarkdownContrast.ratio(red, ArtifactPaper.background) >= 4.5)
        let code = try attributes(rich, "code")
        #expect(traits(code).contains(.monoSpace))
        #expect(hex(code[.backgroundColor]) == ArtifactPaper.headerFill)
        let link = try attributes(rich, "주소")
        #expect((link[.link] as? URL)?.absoluteString == "https://example.com/a")
        #expect(hex(link[.foregroundColor]) == ArtifactPaper.link)
        let plain = try attributes(rich, "보통")
        #expect(traits(plain).isDisjoint(with: [.bold, .italic, .monoSpace]) && plain[.link] == nil && plain[.backgroundColor] == nil)
        // 채팅의 칩 주소는 문서 밖(PDF·Word)으로 나가지 않는다.
        for chip in ["@민수", "HJ001"] { #expect(try attributes(rich, chip)[.link] == nil) }
    }

    @Test func 웹_주소가_아닌_링크와_그림은_글로만_남는다() {
        let rich = ArtifactRichText.make("[파일](file:///tmp/a) ![사진](https://example.com/a.png)")
        #expect(rich.string.contains("[파일](file:///tmp/a)"))
        #expect(rich.string.contains("사진"))
        #expect(!rich.containsAttachments(in: NSRange(location: 0, length: rich.length)))
    }

    // MARK: 블록

    @Test func 목록은_기호와_들여쓰기를_가진다() throws {
        let rich = ArtifactRichText.make("- 하나\n  - 안쪽\n    - 더 안쪽\n\n문단\n\n3. 셋\n10. 열\n\n문단\n\n- [ ] 남은 일\n- [x] 끝낸 일")
        #expect(rich.string == "•\t하나\n◦\t안쪽\n▪\t더 안쪽\n문단\n3.\t셋\n10.\t열\n문단\n☐\t남은 일\n☑\t끝낸 일\n")
        func style(_ text: String) throws -> NSParagraphStyle { try #require(try attributes(rich, text)[.paragraphStyle] as? NSParagraphStyle) }
        let depths = try ["•", "◦", "▪"].map { try style($0).firstLineHeadIndent }
        #expect(depths[0] == 0 && depths[0] < depths[1] && depths[1] < depths[2])
        // 줄이 바뀌면 기호가 아니라 글 아래에서 이어진다.
        for marker in ["•", "◦", "3.", "10.", "☐"] {
            let found = try style(marker)
            #expect(found.headIndent > found.firstLineHeadIndent && found.tabStops.first?.location == found.headIndent, "\(marker)")
        }
    }

    @Test func 인용과_안내_상자와_코드와_가로줄() throws {
        let rich = ArtifactRichText.make("""
        > 인용한 글

        > [!주의] 조심할 것
        > 둘째 줄

        ```swift
        let a = 1

            let b = 2
        ```

        ---

        끝
        """)
        #expect(rich.string == "인용한 글\n⚠ 주의\n조심할 것\n둘째 줄\nlet a = 1\n\n    let b = 2\n\n끝\n")
        #expect(cell(try attributes(rich, "인용한"))?.width(for: .border, edge: .minX) ?? 0 > 0)
        let title = try attributes(rich, "⚠ 주의"), body = try attributes(rich, "둘째 줄")
        #expect(traits(title).contains(.bold))
        #expect(cell(title)?.backgroundColor != nil && cell(title) === cell(body))
        let code = try attributes(rich, "let b"), firstLine = try attributes(rich, "let a")
        #expect(traits(code).contains(.monoSpace))
        #expect(hex(cell(code)?.backgroundColor) == ArtifactPaper.headerFill && cell(code) === cell(firstLine))
        let rule = (rich.string as NSString).range(of: "\n\n끝").location + 1
        #expect(cell(rich.attributes(at: rule, effectiveRange: nil))?.width(for: .border, edge: .minY) ?? 0 > 0)
        #expect(cell(try attributes(rich, "끝")) == nil)
    }

    @Test func 표는_칸과_정렬과_머리_바탕을_가진다() throws {
        let rich = ArtifactRichText.make("| 모델 | 무게 | 색 |\n|---|---:|:---:|\n| **가** | 1.4kg | 검정 |\n| 나 | | 흰색 |")
        #expect(rich.string == "모델\n무게\n색\n가\n1.4kg\n검정\n나\n\n흰색\n")
        let expected: [(String, Int, Int, NSTextAlignment)] = [
            ("모델", 0, 0, .left), ("무게", 0, 1, .right), ("색", 0, 2, .center), ("가", 1, 0, .left), ("1.4kg", 1, 1, .right), ("흰색", 2, 2, .center),
        ]
        let grid = try #require(cell(try attributes(rich, "모델"))?.table)
        #expect(grid.numberOfColumns == 3)
        for (text, row, column, alignment) in expected {
            let found = try attributes(rich, text)
            let block = try #require(cell(found))
            #expect(block.table === grid && block.startingRow == row && block.startingColumn == column, "\(text)")
            #expect((found[.paragraphStyle] as? NSParagraphStyle)?.alignment == alignment, "\(text)")
            #expect(hex(block.backgroundColor) == (row == 0 ? ArtifactPaper.headerFill : nil), "\(text)")
            #expect(block.width(for: .border, edge: .maxY) > 0)
        }
        #expect(traits(try attributes(rich, "가")).contains(.bold))
    }

    @Test func 복사할_글은_표의_칸을_탭으로_가른다() {
        let rich = ArtifactRichText.make("앞 문단\n\n| 가 | 나 |\n|---|---|\n| 1 | 2 |")
        #expect(ArtifactRichText.plainText(rich, in: NSRange(location: 0, length: rich.length)) == "앞 문단\n가\t나\n1\t2\n")
    }

    // MARK: 비교 색

    @Test func 비교_표시는_모든_글에_바탕색을_깔고_지운_글에만_줄을_긋는다() throws {
        let source = "# 제목\n\n글 `code`\n\n- 항목\n\n```\nraw\n```\n\n| 가 |\n|---|\n| 나 |"
        for (mark, fill) in [(ArtifactTextMark.added, ArtifactPaper.addedFill), (.removed, ArtifactPaper.removedFill)] {
            let rich = ArtifactRichText.make(source, mark: mark)
            for text in ["제목", "글", "code", "항목", "raw", "가", "나"] {
                let found = try attributes(rich, text)
                #expect(hex(found[.backgroundColor]) == fill, "\(text)")
                #expect((found[.strikethroughStyle] != nil) == (mark == .removed), "\(text)")
            }
            #expect(hex(cell(try attributes(rich, "raw"))?.backgroundColor) == fill)
            #expect(rich.string == ArtifactRichText.make(source).string)
        }
    }

    // MARK: 긴 글

    @Test func 빈_글은_빈_결과다() {
        #expect(ArtifactRichText.make("").length == 0)
        #expect(ArtifactRichText.make("\n  \n").length == 0)
    }

    @Test func 이만_자가_넘어도_서식이_남고_끊긴_곳이_없다() throws {
        let rows = 1_200
        let table = "| 번호 | 설명 |\n|---|---|\n" + (1...rows).map { "| r\($0)번 | 설명이 있는 칸 \($0) |" }.joined(separator: "\n")
        let items = (1...1_500).map { "- 항목 \($0)번입니다" }.joined(separator: "\n")
        let code = "```\n" + (1...1_500).map { "line \($0) of code" }.joined(separator: "\n") + "\n```"
        let source = "# 첫 제목\n\n" + table + "\n\n" + items + "\n\n" + code + "\n\n## 끝 제목\n\n**굵은 끝**"
        #expect(source.count > 60_000)

        let blocks = ArtifactMarkdownReader.blocks(source)
        #expect(blocks.count == 6)
        guard blocks.count == 6, case .table(let grid) = blocks[1], case .list(let list) = blocks[2], case .code(_, let text, _) = blocks[3] else {
            Issue.record("덩이가 다르다")
            return
        }
        #expect(grid.rows.count == rows && grid.rows.last?.first?.first?.text == "r\(rows)번")
        #expect(list.count == 1_500 && text.components(separatedBy: "\n").count == 1_500)

        let rich = ArtifactRichText.make(source)
        #expect(!rich.string.contains("|") && !rich.string.contains("**") && !rich.string.contains("#"))
        #expect(traits(try attributes(rich, "굵은 끝")).contains(.bold))
    }

    @Test func 닫히지_않은_코드가_있는_긴_글도_글자를_잃지_않는다() {
        let source = String(repeating: "문단입니다.\n\n", count: 3_000) + "```\n마지막 **원문**"
        #expect(ArtifactRichText.make(source).string.hasSuffix("```\n마지막 **원문**\n"))
    }

    @Test func 십만_자를_일_초_안에_바꾼다() {
        let part = "## 절\n\n이것은 **굵은** 글과 `code`와 [주소](https://example.com)가 있는 문단이다.\n\n- 하나\n- 둘\n\n| 가 | 나 |\n|---|---:|\n| 1 | 2 |\n\n"
        let source = String(String(repeating: part, count: 100_000 / part.count + 1).prefix(100_000))
        // 다른 시험이 함께 돌아도 흔들리지 않게 이 스레드가 실제로 쓴 시간을 잰다.
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let rich = ArtifactRichText.make(source)
        let seconds = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e9
        #expect(rich.string.components(separatedBy: "이것은 굵은 글과 code와 주소가 있는 문단이다.").count > 800)
        #expect(seconds < 1, "\(seconds)초")
    }
}
