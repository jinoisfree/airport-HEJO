import Foundation
import Testing

@testable import HejoApp

/// 가짜 번역기. 실제 기기 번역은 시험에서 부르지 않는다.
private actor T1FakeTranslator: SkillTranslating {
    private var states: [SkillSourceLanguage: SkillTranslationAvailability]
    private var failing: Set<SkillSourceLanguage> = []
    private var holdsNext = false
    private var gate: CheckedContinuation<Void, Never>?
    private let transform: @Sendable (String) -> String
    private(set) var calls: [(language: SkillSourceLanguage, texts: [String])] = []
    private(set) var checks: [SkillSourceLanguage] = []

    /// 기본 변환: 영어 낱말과 한자·가나 덩어리를 `글`로 바꾼다(자리표 `⟦n⟧`은 남는다). `states`에 없는 언어는 `installed`다.
    init(ready: Bool = true, states: [SkillSourceLanguage: SkillTranslationAvailability] = [:],
         transform: @escaping @Sendable (String) -> String = T1FakeTranslator.hangul) {
        self.states = ready ? states : Dictionary(uniqueKeysWithValues: SkillSourceLanguage.allCases.map { ($0, .missing) })
        self.transform = transform
    }

    static let hangul: @Sendable (String) -> String = { text in
        text.replacingOccurrences(of: "[A-Za-z]+|[\\u3041-\\u30FF\\u4E00-\\u9FFF]+", with: "글", options: .regularExpression)
    }

    func set(_ language: SkillSourceLanguage, _ state: SkillTranslationAvailability) { states[language] = state }
    func setFails(_ language: SkillSourceLanguage, _ value: Bool) {
        if value { failing.insert(language) } else { failing.remove(language) }
    }
    /// 다음 묶음을 `release()`까지 붙잡는다.
    func holdNext() { holdsNext = true }
    func release() { gate?.resume(); gate = nil }
    var batches: [[String]] { calls.map(\.texts) }
    var sent: [String] { batches.flatMap { $0 } }
    func sent(_ language: SkillSourceLanguage) -> [String] { calls.filter { $0.language == language }.flatMap(\.texts) }

    func availability(of language: SkillSourceLanguage) async -> SkillTranslationAvailability {
        checks.append(language)
        return states[language] ?? .installed
    }

    func translate(_ texts: [String], from language: SkillSourceLanguage) async throws -> [String] {
        calls.append((language, texts))
        if holdsNext {
            holdsNext = false
            await withCheckedContinuation { gate = $0 }
        }
        if failing.contains(language) { throw SkillTranslationFailure.unavailable }
        return texts.map(transform)
    }
}

private func t1Wait(_ condition: @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<400 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return false
}

private let t1Document = """
# Deploy Helper

Use this skill to deploy the app. Run `npm run deploy` after you
read the [official guide](https://example.com/guide) carefully.

- First install the tool with `brew install tool`
- Then open https://example.com/start.

```bash
echo "Deploy the app now"
```

| Option | Meaning |
| --- | --- |
| `--fast` | Skip the slow checks |
"""

@MainActor
@Suite struct SkillTranslationCenterTests {
    @Test func 낮은_버전이나_언어_자료가_없으면_원문만_보이고_번역기를_부르지_않는다() async {
        let fake = T1FakeTranslator(ready: false)
        let center = SkillTranslationCenter(translator: fake)
        #expect(await center.translate("Find flights quickly.") == nil)
        let plan = SkillDocumentPlan.make(t1Document)
        let translated = await center.translateDocument(plan)
        #expect(translated == nil)
        #expect(await fake.batches.isEmpty)
        #expect(center.cachedCount == 0)

        let line = SkillLineDisplay.resolve(text: "Find flights quickly.", enabled: true, result: nil, cached: center.cached("Find flights quickly."))
        #expect(line == SkillLineShown(text: "Find flights quickly.", translated: false))
        let shown = SkillDocumentDisplay.resolve(markdown: t1Document, language: .korean, original: plan.original, result: nil, originalChosenFor: nil)
        #expect(shown == SkillDocumentShown(text: plan.original, showsTag: false, toggleTitle: nil))
    }

    @Test func 번역이_실패하면_원문으로_남고_결과를_저장하지_않는다() async {
        let fake = T1FakeTranslator()
        await fake.setFails(.english, true)
        let center = SkillTranslationCenter(translator: fake)
        #expect(await center.translate("Find flights quickly.") == nil)
        #expect(await center.translateDocument(SkillDocumentPlan.make(t1Document)) == nil)
        #expect(center.cachedCount == 0)
        // 같은 글을 화면에 나올 때마다 다시 보내지 않는다.
        let before = await fake.sent.filter { $0 == "Find flights quickly." }.count
        #expect(await center.translate("Find flights quickly.") == nil)
        #expect(await fake.sent.filter { $0 == "Find flights quickly." }.count == before)
    }

    @Test func 번역기가_원문과_같은_글이나_빈_글을_주면_번역으로_치지_않는다() async {
        let center = SkillTranslationCenter(translator: T1FakeTranslator(transform: { $0.hasPrefix("Same") ? $0 : " " }))
        #expect(await center.translate("Same text here") == nil)
        #expect(await center.translate("Other text here") == nil)
        #expect(center.cachedCount == 0)
    }

    @Test func 화면에서_사라진_줄은_취소되어_번역기로_가지_않는다() async {
        let fake = T1FakeTranslator()
        await fake.holdNext()
        let center = SkillTranslationCenter(translator: fake)
        let first = Task { await center.translate("First visible row") }
        #expect(await t1Wait { await fake.batches.count == 1 })
        let gone = Task { await center.translate("Row scrolled away") }
        let stays = Task { await center.translate("Row still visible") }
        await Task.yield()
        gone.cancel()
        #expect(await gone.value == nil)
        await fake.release()
        #expect(await first.value == "글 글 글")
        #expect(await stays.value == "글 글 글")
        #expect(await fake.sent.contains("Row scrolled away") == false)
        #expect(center.cached("Row scrolled away") == nil)
    }

    @Test func 보내는_중에_취소되면_결과를_받지_않는다() async {
        let fake = T1FakeTranslator()
        await fake.holdNext()
        let center = SkillTranslationCenter(translator: fake)
        let task = Task { await center.translate("Row being translated") }
        #expect(await t1Wait { await fake.batches.count == 1 })
        task.cancel()
        #expect(await task.value == nil)
        await fake.release()
    }

    @Test func 취소된_설명서_번역은_결과가_없다() async {
        let fake = T1FakeTranslator()
        await fake.holdNext()
        let center = SkillTranslationCenter(translator: fake)
        let plan = SkillDocumentPlan.make(t1Document)
        let task = Task { await center.translateDocument(plan) }
        #expect(await t1Wait { await fake.batches.count == 1 })
        task.cancel()
        await fake.release()
        #expect(await task.value == nil)
    }

    @Test func 여러_줄의_요청은_묶어서_차례로_보내고_같은_글은_한_번만_보낸다() async {
        let fake = T1FakeTranslator()
        await fake.holdNext()
        let center = SkillTranslationCenter(translator: fake, batchSize: 16)
        let texts = (0..<40).map { "Skill number \($0) does work" }
        let tasks = (texts + texts).map { text in Task { await center.translate(text) } }
        #expect(await t1Wait { await fake.batches.count == 1 })
        // 첫 묶음이 붙잡힌 동안 나머지가 모두 줄을 선다.
        for _ in 0..<50 { await Task.yield() }
        await fake.release()
        for task in tasks { #expect(await task.value != nil) }
        let batches = await fake.batches
        #expect(batches.allSatisfy { $0.count <= 16 })
        #expect(batches.count < texts.count)
        #expect(batches.flatMap { $0 }.sorted() == texts.sorted())

        // 이미 번역한 글은 다시 보내지 않는다.
        #expect(await center.translate(texts[3]) != nil)
        #expect(await fake.batches.count == batches.count)
    }

    @Test func 저장하는_번역은_개수와_글자_수_한도를_넘지_않는다() async {
        let center = SkillTranslationCenter(translator: T1FakeTranslator(), entryLimit: 3)
        let texts = (0..<6).map { "Entry \($0) text" }
        for text in texts { #expect(await center.translate(text) != nil) }
        #expect(center.cachedCount == 3)
        #expect(center.cached(texts[0]) == nil)
        #expect(center.cached(texts[5]) != nil)

        // 최근에 본 글은 남기고 오래된 글부터 지운다.
        #expect(center.cached(texts[3]) != nil)
        #expect(await center.translate("Entry new text") != nil)
        #expect(center.cached(texts[3]) != nil)
        #expect(center.cached(texts[4]) == nil)

        let small = SkillTranslationCenter(translator: T1FakeTranslator(), characterLimit: 60)
        for text in texts { #expect(await small.translate(text) != nil) }
        #expect(small.cachedCharacters <= 60)
        #expect(small.cachedCount < texts.count)
        // 한도보다 큰 글 하나는 저장하지 않는다.
        let long = String(repeating: "word ", count: 30)
        #expect(await small.translate(long) != nil)
        #expect(small.cached(long) == nil)
        #expect(small.cachedCharacters <= 60)
    }

    @Test func 한글이_있거나_영어_낱말이_없는_글은_번역기로_보내지_않는다() async {
        let fake = T1FakeTranslator()
        let center = SkillTranslationCenter(translator: fake)
        #expect(await center.translate("항공권을 찾아요 flights") == nil)
        #expect(await center.translate("12 / 34") == nil)
        #expect(await center.translate("") == nil)
        #expect(await fake.batches.isEmpty)
    }

    @Test func 언어_자료를_나중에_넣으면_다시_확인해_번역한다() async {
        let fake = T1FakeTranslator(ready: false)
        let clock = T1Clock()
        let center = SkillTranslationCenter(translator: fake, readinessLifetime: 60, now: { clock.now })
        #expect(await center.translate("Find flights quickly.") == nil)
        await fake.set(.english, .installed)
        // 잠깐은 앞선 확인 결과를 쓴다.
        #expect(await center.translate("Find flights quickly.") == nil)
        #expect(await fake.checks == [.english])
        #expect(center.revision.value == 0)
        clock.now += 61
        #expect(await center.translate("Find flights quickly.") == "글 글 글.")
        // 화면이 보이는 줄을 다시 요청하도록 알린다.
        #expect(center.revision.value == 1)
    }

    @Test func 처음부터_자료가_있으면_다시_요청하라고_알리지_않는다() async {
        let center = SkillTranslationCenter(translator: T1FakeTranslator())
        #expect(await center.translate("Find flights quickly.") != nil)
        #expect(await center.availability(of: .english, fresh: true) == .installed)
        #expect(center.revision.value == 0)
    }

    @Test func 새로_생긴_언어의_못_한_글만_다시_해_본다() async {
        let fake = T1FakeTranslator()
        await fake.setFails(.english, true)
        await fake.setFails(.chinese, true)
        let center = SkillTranslationCenter(translator: fake)
        #expect(await center.translate("Find flights quickly.") == nil)
        #expect(await center.translate("快速查找航班") == nil)
        await fake.setFails(.english, false)
        await fake.setFails(.chinese, false)

        // 중국어 자료가 지워졌다가 다시 생겼다.
        await fake.set(.chinese, .missing)
        #expect(await center.availability(of: .chinese, fresh: true) == .missing)
        await fake.set(.chinese, .installed)
        #expect(await center.availability(of: .chinese, fresh: true) == .installed)
        #expect(await center.translate("快速查找航班") == "글")
        // 영어는 그대로라 다시 보내지 않는다.
        #expect(await center.translate("Find flights quickly.") == nil)
        #expect(await fake.sent(.english).count == 1)
    }

    @Test(arguments: [SkillTranslationAvailability.missing, .unsupported])
    func 한_언어의_자료가_없어도_다른_언어는_번역한다(state: SkillTranslationAvailability) async {
        let texts: [(SkillSourceLanguage, String)] = [
            (.english, "Find flights quickly."), (.chinese, "快速查找航班"), (.japanese, "航空券をすばやく探す"),
        ]
        for (blocked, _) in texts {
            let fake = T1FakeTranslator(states: [blocked: state])
            let center = SkillTranslationCenter(translator: fake)
            for (language, text) in texts {
                #expect(await (center.translate(text) == nil) == (language == blocked), "\(blocked) 없음, \(language)")
            }
            #expect(await fake.sent(blocked).isEmpty)
        }
    }

    @Test func 한_언어가_실패해도_다른_언어는_번역한다() async {
        let fake = T1FakeTranslator()
        await fake.setFails(.chinese, true)
        let center = SkillTranslationCenter(translator: fake)
        #expect(await center.translate("快速查找航班") == nil)
        #expect(await center.translate("Find flights quickly.") == "글 글 글.")
        #expect(await center.translate("航空券をすばやく探す") == "글")
    }

    @Test func 한_언어가_오래_걸려도_다른_언어는_기다리지_않는다() async {
        let fake = T1FakeTranslator()
        await fake.holdNext()
        let center = SkillTranslationCenter(translator: fake)
        let slow = Task { await center.translate("快速查找航班") }
        #expect(await t1Wait { await fake.calls.count == 1 })
        #expect(await center.translate("Find flights quickly.") == "글 글 글.")
        await fake.release()
        #expect(await slow.value == "글")
    }

    @Test func 한_묶음에는_한_언어만_보낸다() async {
        let fake = T1FakeTranslator()
        let center = SkillTranslationCenter(translator: fake, batchSize: 8)
        let texts = (0..<12).flatMap { ["Skill number \($0) does work", "第\($0)个技能", "スキル\($0)を使う"] }
        let tasks = texts.map { text in Task { await center.translate(text) } }
        for task in tasks { #expect(await task.value != nil) }
        let calls = await fake.calls
        for call in calls {
            #expect(call.texts.count <= 8)
            #expect(call.texts.allSatisfy { SkillSourceLanguage.of($0) == call.language })
        }
        #expect(calls.flatMap(\.texts).sorted() == texts.sorted())
        #expect(Set(calls.map(\.language)) == Set(SkillSourceLanguage.allCases))
    }

    @Test func 줄이_밀리면_가장_최근에_보인_글부터_번역한다() async {
        let fake = T1FakeTranslator()
        await fake.holdNext()
        let center = SkillTranslationCenter(translator: fake, batchSize: 4)
        let first = Task { await center.translate("First visible row") }
        #expect(await t1Wait { await fake.calls.count == 1 })
        let texts = (0..<12).map { "Row number \($0) here" }
        var tasks: [Task<String?, Never>] = []
        for text in texts {
            tasks.append(Task { await center.translate(text) })
            await Task.yield()
        }
        // 처음 줄이 다시 보이면 맨 앞으로 온다.
        for _ in 0..<50 { await Task.yield() }
        tasks.append(Task { await center.translate(texts[0]) })
        for _ in 0..<50 { await Task.yield() }
        await fake.release()
        _ = await first.value
        for task in tasks { #expect(await task.value != nil) }
        let batches = await fake.batches.dropFirst()
        // 묶음 안에서는 요청한 차례를 지킨다.
        #expect(Array(batches) == [Array(texts[9...11]) + [texts[0]], Array(texts[5...8]), Array(texts[1...4])])
    }

    @Test func 설명서의_중국어와_일본어도_코드와_주소를_두고_번역한다() async throws {
        let fake = T1FakeTranslator(states: [.japanese: .missing])
        let center = SkillTranslationCenter(translator: fake)
        let plan = SkillDocumentPlan.make("""
        # 部署助手

        使用此技能部署应用。请先运行 `npm run deploy`，
        然后打开https://example.com/start，查看结果。

        Read the guide first.

        このスキルを使います。
        """)
        #expect(plan.sources == ["部署助手", "使用此技能部署应用。请先运行 ⟦1⟧，然后打开⟦2⟧，查看结果。", "Read the guide first.", "このスキルを使います。"])
        let translated = try #require(await center.translateDocument(plan))
        #expect(translated.contains("### 글"))
        #expect(translated.contains("글。글 `npm run deploy`，글[https://example.com/start](https://example.com/start)，글。"))
        #expect(translated.contains("글 글 글 글."))
        // 자료가 없는 언어의 문단만 원문으로 남는다.
        #expect(translated.contains("このスキルを使います。"))
        #expect(await fake.sent(.chinese).count == 2)
    }

    @Test func 설명서는_코드와_주소를_그대로_두고_글만_번역한다() async throws {
        let fake = T1FakeTranslator()
        let center = SkillTranslationCenter(translator: fake)
        let plan = SkillDocumentPlan.make(t1Document)
        let translated = try #require(await center.translateDocument(plan))

        // 번역기로 간 글에는 코드·주소가 없다.
        let sent = await fake.sent.joined(separator: "\n")
        for secret in ["npm run deploy", "brew install tool", "example.com", "echo", "--fast", "```"] {
            #expect(!sent.contains(secret), "번역기로 간 글에 \(secret)")
        }
        // 번역문에는 그대로 있다.
        #expect(translated.contains("`npm run deploy`"))
        #expect(translated.contains("`brew install tool`"))
        #expect(translated.contains("[글 글](https://example.com/guide)"))
        #expect(translated.contains("글 글 [https://example.com/start](https://example.com/start)."))
        #expect(translated.contains("```bash\necho \"Deploy the app now\"\n```"))
        #expect(translated.contains("| `--fast` | 글 글 글 글 |"))
        #expect(translated.contains("### 글 글"))
        #expect(!translated.contains("⟦"))

        let blocks = MarkdownParser.parse(translated)
        #expect(blocks.contains(.code(language: "bash", text: "echo \"Deploy the app now\"", closed: true)))
        let links = blocks.flatMap { block -> [MarkdownInline] in
            if case .paragraph(let runs) = block { return runs }
            if case .list(let items) = block { return items.flatMap(\.content) }
            return []
        }.compactMap(\.link?.absoluteString)
        #expect(links.contains("https://example.com/guide"))
        #expect(links.contains("https://example.com/start"))
    }

    @Test func 번역기가_자리표를_잃어버린_곳은_원문으로_둔다() async throws {
        // 자리표가 든 글은 자리표를 지워 돌려주는 번역기.
        let fake = T1FakeTranslator(transform: { text in
            T1FakeTranslator.hangul(text.replacingOccurrences(of: "⟦1⟧", with: ""))
        })
        let center = SkillTranslationCenter(translator: fake)
        let plan = SkillDocumentPlan.make("Run `make build` first.\n\nThen wait for it.")
        let translated = try #require(await center.translateDocument(plan))
        #expect(translated == "Run `make build` first.\n\n글 글 글 글.")
    }
}

/// 시험용 시계.
private final class T1Clock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_000_000)
}

@Suite struct SkillDocumentPlanTests {
    @Test func 원문은_코드_묶음을_그대로_두고_끊긴_문단을_이어_그린다() {
        let plan = SkillDocumentPlan.make(t1Document)
        let original = plan.original
        #expect(original.contains("Use this skill to deploy the app. Run `npm run deploy` after you read the [official guide](https://example.com/guide) carefully."))
        #expect(original.contains("```bash\necho \"Deploy the app now\"\n```"))
        #expect(original.contains("### Deploy Helper"))
        #expect(original.contains("| --- | --- |"))
        #expect(plan.sources.contains("Use this skill to deploy the app. Run ⟦1⟧ after you read the [official guide]⟦2⟧ carefully."))
        #expect(plan.sources.contains("Then open ⟦1⟧."))
    }

    @Test func 맨_앞_설정_묶음과_들여쓴_코드와_닫히지_않은_코드는_번역하지_않는다() {
        let plan = SkillDocumentPlan.make("---\nname: deploy helper\ndescription: Deploy things\n---\n# Title here\n\n    indented code line\n\n~~~sh\nrun the thing\n")
        #expect(plan.sources == ["Title here"])
        #expect(plan.original == "```yaml\nname: deploy helper\ndescription: Deploy things\n```\n### Title here\n\n    indented code line\n\n```sh\nrun the thing\n\n```")
    }

    @Test func 그림은_불러오지_않고_설명_글자만_남기며_골뱅이_이름은_칩이_되지_않는다() {
        let unit = SkillDocumentPlan.unit("See ![Setup screen](https://example.com/a.png) and ask @helper-bot today")
        #expect(unit.masked == "See Setup screen and ask ⟦1⟧ today")
        #expect(unit.original == "See Setup screen and ask \\@helper-bot today")
        let runs = MarkdownInlineParser.parse(unit.original)
        #expect(runs.allSatisfy { $0.chip == nil && $0.link == nil })
        #expect(runs.map(\.text).joined() == "See Setup screen and ask @helper-bot today")
    }

    @Test func 되돌릴_때_자리표가_어긋나면_버리고_링크는_다시_붙인다() {
        let unit = SkillDocumentPlan.unit("Read the [guide](https://example.com/g) and run `go test`.")
        #expect(unit.masked == "Read the [guide]⟦1⟧ and run ⟦2⟧.")
        #expect(SkillDocumentPlan.fill("⟦2⟧를 실행하고 [안내서] ⟦ 1 ⟧를 읽어요.", unit) == "`go test`를 실행하고 [안내서](https://example.com/g)를 읽어요.")
        #expect(SkillDocumentPlan.fill("⟦2⟧를 실행하고 안내서를 읽어요.", unit) == nil)
        #expect(SkillDocumentPlan.fill("⟦2⟧ ⟦2⟧ [안내서]⟦1⟧", unit) == nil)
        #expect(SkillDocumentPlan.fill("⟦2⟧ [안내서]⟦1⟧ ⟦3⟧", unit) == nil)
        #expect(SkillDocumentPlan.fill("⟦2⟧ [안내서]⟦1⟧ ⟧", unit) == nil)
        #expect(SkillDocumentPlan.fill("  ", unit) == nil)

        // 굵게 표시의 짝이 달라지면 별표를 뺀다.
        let bold = SkillDocumentPlan.unit("Use **care** here")
        #expect(SkillDocumentPlan.fill("여기서는 **조심해요", bold) == "여기서는 조심해요")
        #expect(SkillDocumentPlan.fill("여기서는 **조심**해요", bold) == "여기서는 **조심**해요")

        // 원문에 자리표 글자가 있으면 번역하지 않는다.
        #expect(SkillDocumentPlan.unit("Weird ⟦1⟧ text").translatable == false)
    }

    @Test func 긴_문서는_빈_줄에서만_나누고_코드_묶음을_가르지_않는다() {
        let paragraph = String(repeating: "word ", count: 40)
        let code = "```\n" + Array(repeating: "line\n\nline", count: 60).joined(separator: "\n") + "\n```"
        let markdown = ([paragraph, paragraph, code] + Array(repeating: paragraph, count: 20)).joined(separator: "\n\n")
        let chunks = SkillDocumentPlan.chunks(markdown, limit: 300)
        #expect(chunks.count > 3)
        #expect(chunks.allSatisfy { $0.components(separatedBy: "```").count % 2 == 1 })
        #expect(chunks.contains { $0.contains(code) })
        #expect(SkillDocumentPlan.chunks("short", limit: 300) == ["short"])
        #expect(chunks.allSatisfy { $0.count < MarkdownParser.plainTextLimit })
    }
}

@Suite struct SkillTranslationDisplayTests {
    private let translated = SkillTranslationResult(source: "doc A", translated: "문서 가")

    @Test func 번역이_있으면_번역과_표시를_보이고_원문_보기로_바꿀_수_있다() {
        let shown = SkillDocumentDisplay.resolve(markdown: "doc A", language: .korean, original: "doc A", result: translated, originalChosenFor: nil)
        #expect(shown == SkillDocumentShown(text: "문서 가", showsTag: true, toggleTitle: "원문 보기"))
        let raw = SkillDocumentDisplay.resolve(markdown: "doc A", language: .korean, original: "doc A", result: translated, originalChosenFor: "doc A")
        #expect(raw == SkillDocumentShown(text: "doc A", showsTag: false, toggleTitle: "번역 보기"))
    }

    @Test func 원문_언어를_고르면_번역과_버튼이_없다() {
        let shown = SkillDocumentDisplay.resolve(markdown: "doc A", language: .original, original: "doc A", result: translated, originalChosenFor: nil)
        #expect(shown == SkillDocumentShown(text: "doc A", showsTag: false, toggleTitle: nil))
    }

    @Test func 글이_바뀐_뒤_늦게_온_번역은_보이지_않는다() {
        let document = SkillDocumentDisplay.resolve(markdown: "doc B", language: .korean, original: "doc B", result: translated, originalChosenFor: nil)
        #expect(document == SkillDocumentShown(text: "doc B", showsTag: false, toggleTitle: nil))
        // 다른 문서에서 고른 `원문 보기`는 새 문서로 넘어오지 않는다.
        let next = SkillDocumentDisplay.resolve(markdown: "doc B", language: .korean, original: "doc B",
                                                result: SkillTranslationResult(source: "doc B", translated: "문서 나"), originalChosenFor: "doc A")
        #expect(next.toggleTitle == "원문 보기")

        let late = SkillTranslationResult(source: "Old row", translated: "옛 줄")
        #expect(SkillLineDisplay.resolve(text: "New row", enabled: true, result: late) == SkillLineShown(text: "New row", translated: false))
        #expect(SkillLineDisplay.resolve(text: "Old row", enabled: true, result: late) == SkillLineShown(text: "옛 줄", translated: true))
    }

    @Test func 한_줄은_꺼져_있으면_원문이고_저장된_번역이_있으면_바로_보인다() {
        let result = SkillTranslationResult(source: "Row", translated: "줄")
        #expect(SkillLineDisplay.resolve(text: "Row", enabled: false, result: result, cached: "줄") == SkillLineShown(text: "Row", translated: false))
        #expect(SkillLineDisplay.resolve(text: "Row", enabled: true, result: nil, cached: "줄") == SkillLineShown(text: "줄", translated: true))
        #expect(SkillLineDisplay.resolve(text: "Row", enabled: true, result: nil) == SkillLineShown(text: "Row", translated: false))
    }
}
