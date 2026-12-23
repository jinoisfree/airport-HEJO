import Foundation
import HejoCore
import Testing
@testable import HejoApp

/// T6: 앱에 든 쉬운 설명 185개(공식 142 + 기본 제공 43)의 자동 검사.
/// 기준은 handoff 4.4절과 REQ-SM-05 AC-01·07이다. 사실 대조는 `text-review.md`가 따로 맡는다.
/// 식별자 목록은 Hermes의 스킬 폴더에서 사람이 옮겨 적은 것이다(시험은 `~/.hermes`를 읽지 않는다).
@Suite("스킬 쉬운 설명 자료")
struct SkillTextTests {
    // MARK: 전체 묶음

    @Test("합쳐 185개이고 식별자 집합이 공식 142개·기본 제공 43개 목록과 정확히 같다")
    func identifiersMatchTheLists() throws {
        #expect(K4SkillTextList.official.count == 142, "시험의 공식 목록이 142개가 아니다")
        #expect(K4SkillTextList.bundled.count == 43, "시험의 기본 제공 목록이 43개가 아니다")

        let library = try SkillTextLibrary.load(bundle: .module)
        let keys = Set(library.entries.keys)
        let official = keys.filter { $0.hasPrefix("official/") }
        let bundled = keys.filter { $0.hasPrefix("bundled/") }
        let other = keys.subtracting(official).subtracting(bundled)

        #expect(official == K4SkillTextList.official,
                "공식 스킬 식별자가 다르다. \(K4SkillTextList.difference(official, K4SkillTextList.official))")
        #expect(bundled == K4SkillTextList.bundled,
                "기본 제공 스킬 식별자가 다르다. \(K4SkillTextList.difference(bundled, K4SkillTextList.bundled))")
        #expect(other.isEmpty, "official/·bundled/ 로 시작하지 않는 열쇠: \(other.sorted())")
        #expect(keys.count == 185, "설명이 185개가 아니라 \(keys.count)개다")
    }

    @Test("파일끼리, 그리고 한 파일 안에서 열쇠가 겹치지 않는다")
    func keysDoNotOverlap() throws {
        var owner: [String: String] = [:]
        var problems: [String] = []
        for file in SkillTextLibrary.files {
            let data = try K4SkillTextFile.data(file)
            let part = try JSONDecoder().decode([String: SkillExplanation].self, from: data)
            for key in part.keys.sorted() {
                if let first = owner[key] {
                    problems.append("\(key): \(first)와 \(file)에 모두 있다")
                } else {
                    owner[key] = file
                }
            }
            // 해독기는 한 파일 안에서 겹친 열쇠를 말없이 하나로 합치므로 원문에서 센다.
            for (key, count) in K4SkillTextFile.rawKeyCounts(data) where count > 1 {
                problems.append("\(key): \(file) 안에 \(count)번 있다")
            }
        }
        #expect(problems.isEmpty, "\(K4SkillTextRules.report(problems))")
    }

    @Test("title이 185개 모두 서로 다르다")
    func titlesAreDistinctAcrossFiles() throws {
        let library = try SkillTextLibrary.load(bundle: .module)
        let problems = K4SkillTextRules.duplicateTitles(library.entries)
        #expect(problems.isEmpty, "\(K4SkillTextRules.report(problems))")
    }

    // MARK: 파일별 (갈래마다 자기 파일만 따로 확인할 수 있다)

    @Test("파일별: 형식·길이·문장·금지 낱말·영어 낱말 규칙을 지킨다", arguments: SkillTextLibrary.files)
    func fileFollowsTheRules(file: String) throws {
        let part = try JSONDecoder().decode([String: SkillExplanation].self, from: K4SkillTextFile.data(file))
        #expect(!part.isEmpty, "\(file): 설명이 하나도 없다")

        var problems: [String] = []
        let known = K4SkillTextList.official.union(K4SkillTextList.bundled)
        for key in part.keys.sorted() {
            if !known.contains(key) { problems.append("\(key): 목록에 없는 식별자") }
            guard let entry = part[key] else { continue }
            problems += K4SkillTextRules.problems(entry).map { "\(key): \($0)" }
        }
        problems += K4SkillTextRules.duplicateTitles(part)
        #expect(problems.isEmpty, "\(file) \(problems.count)건\n\(K4SkillTextRules.report(problems))")
    }

    @Test("ko-4에는 기본 제공 43개가 빠짐없이 있다")
    func bundledFileIsComplete() throws {
        let part = try JSONDecoder().decode([String: SkillExplanation].self, from: K4SkillTextFile.data("ko-4"))
        let keys = Set(part.keys)
        #expect(keys == K4SkillTextList.bundled, "\(K4SkillTextList.difference(keys, K4SkillTextList.bundled))")
    }

    // MARK: 검사기 자체 시험 (검사가 실제로 잡아내는지)

    @Test("검사기가 좋은 글은 통과시킨다")
    func rulesAcceptGoodText() {
        let good = SkillExplanation(
            title: "PDF 파일 다루기",
            does: "Node.js 20으로 그림을 그려요. Python 3.12도 쓸 수 있어요.",
            uses: ["그림이 필요할 때"],
            say: "API 문서를 PDF로 만들어 줘",
            needs: "따로 준비할 것은 없어요.")
        #expect(K4SkillTextRules.problems(good) == [])
    }

    @Test("검사기가 어긋난 글을 이유와 함께 잡는다", arguments: [
        ("does", "이 스킬은 문서를 정리합니다.", "요로 끝나지 않는 문장"),
        ("does", "문서를 정리해요", "요로 끝나지 않는 문장"),
        ("does", "아주 긴 문장은 읽기 어려워서 마흔다섯 글자를 넘기면 안 되는데 이 문장은 그보다 훨씬 더 길어요.", "45자를 넘는 문장"),
        ("does", "여러 일을 파이프라인으로 이어요.", "금지 낱말 '파이프라인'"),
        ("does", "에이전트가 대신 해 줘요.", "금지 낱말 '에이전트'"),
        ("does", "Hermes API를 불러요.", "금지 낱말 'API'"),
        ("does", "workflow를 만들어요.", "영어 낱말 'workflow'"),
        ("does", " 문서를 정리해요.", "앞뒤 공백"),
        ("does", "", "빈 칸"),
        ("needs", "키가 필요함.", "요로 끝나지 않는 문장"),
        ("needs", "Foobar 키가 필요해요.", "영어 낱말 'Foobar'"),
        ("title", "", "빈 칸"),
        ("title", "아주 길고 길고 길고 길고 길고 길고 길고 길고 길고 길고 길고 길고 긴 제목", "40자를 넘음"),
        ("title", "Dashboard 만들기", "영어 낱말 'Dashboard'"),
        ("say", "\"문서 정리해 줘\"", "따옴표"),
        ("say", "문서를 워크플로로 정리해 줘", "금지 낱말 '워크플로'"),
        ("uses", "문서를 정리하고 싶어요", "때로 끝나지 않음"),
    ])
    func rulesCatchBadText(field: String, value: String, reason: String) {
        var entry = SkillExplanation(
            title: "문서 정리", does: "문서를 정리해요.", uses: ["문서가 많을 때"], say: "문서 정리해 줘", needs: "따로 준비할 것은 없어요.")
        switch field {
        case "title": entry.title = value
        case "does": entry.does = value
        case "needs": entry.needs = value
        case "say": entry.say = value
        default: entry.uses = [value]
        }
        let problems = K4SkillTextRules.problems(entry)
        #expect(problems.contains { $0.contains(field) && $0.contains(reason) },
                "'\(value)'에서 '\(field) … \(reason)'을 기대했지만 나온 것: \(problems)")
    }

    @Test("검사기가 uses 개수와 겹친 title을 잡는다")
    func rulesCatchCountsAndDuplicates() {
        var entry = SkillExplanation(
            title: "문서 정리", does: "문서를 정리해요.", uses: [], say: "문서 정리해 줘", needs: "따로 준비할 것은 없어요.")
        #expect(K4SkillTextRules.problems(entry).contains { $0.contains("uses") && $0.contains("개수") })
        entry.uses = ["하나일 때", "둘일 때", "셋일 때", "넷일 때"]
        #expect(K4SkillTextRules.problems(entry).contains { $0.contains("uses") && $0.contains("개수") })
        entry.uses = ["하나일 때"]
        let duplicates = K4SkillTextRules.duplicateTitles(["bundled/a": entry, "bundled/b": entry])
        #expect(duplicates.count == 1)
        #expect(duplicates.first?.contains("bundled/a") == true && duplicates.first?.contains("bundled/b") == true)
    }

    @Test("문장은 마침표 뒤가 공백이거나 글 끝일 때만 나눈다")
    func sentencesSplitOnlyAtRealEnds() {
        #expect(K4SkillTextRules.sentences("Node.js가 있어야 해요. Python 3.12도 돼요.") == ["Node.js가 있어야 해요.", "Python 3.12도 돼요."])
        #expect(K4SkillTextRules.sentences("정말 될까요? 돼요!") == ["정말 될까요?", "돼요!"])
        #expect(K4SkillTextRules.sentences("끝이 없어요") == ["끝이 없어요"])
    }
}

// MARK: - 자료 읽기

private enum K4SkillTextFile {
    /// `SkillTextLibrary.load(bundle:)`와 같은 자리에서 파일 하나만 읽는다.
    static func data(_ file: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: file, withExtension: "json", subdirectory: "Skills") else {
            throw HejoError.unexpected("쉬운 설명 자료가 없다: \(file)")
        }
        return try Data(contentsOf: url)
    }

    static func rawKeyCounts(_ data: Data) -> [String: Int] {
        let text = String(decoding: data, as: UTF8.self)
        guard let pattern = try? NSRegularExpression(pattern: "\"((?:official|bundled)/[^\"]+)\"\\s*:\\s*\\{") else { return [:] }
        var counts: [String: Int] = [:]
        let whole = NSRange(text.startIndex..., in: text)
        for match in pattern.matches(in: text, range: whole) {
            if let range = Range(match.range(at: 1), in: text) { counts[String(text[range]), default: 0] += 1 }
        }
        return counts
    }
}

// MARK: - 규칙 (handoff 4.4절)

private enum K4SkillTextRules {
    /// 풀어 쓰지 않으면 안 되는 전문 용어. 4.4절의 예와 작업 지시의 목록이다.
    static let bannedKorean = [
        "프레임워크", "파이프라인", "임베딩", "오케스트레이션", "추론", "워크플로", "에이전트",
        "리포지토리", "리포지터리", "레포지토리", "인스턴스", "배포", "렌더링", "토큰", "엔드포인트",
    ]
    /// 영어 약어는 제품·명령 이름의 일부가 아닐 때만 건다(이름은 `allowedNames`에 적힌 그대로만 예외).
    static let bannedLatin = ["API", "CLI", "SDK"]

    /// 실제 제품·서비스·프로그램·명령·모델 이름. 글을 통과시키려고 일반 낱말을 넣지 않는다.
    static let allowedNames: [String] = [
        // 기본 제공 스킬
        "Claude Code", "Claude Opus", "Claude", "Anthropic", "Codex", "OpenAI", "Git", "git", "GitHub", "gh", "Hermes",
        "cua-driver", "memo", "remindctl", "imsg", "iCloud", "Python", "NumPy", "ffmpeg", "Manim", "LaTeX", "p5.js",
        "Node.js", "Node", "node", "Stripe", "Linear", "Suno", "Gmail", "Outlook", "Himalaya", "Obsidian", "OpenStreetMap",
        "LibreOffice", "Microsoft", "Teams", "teams-pipeline", "prlens.dev", "arXiv", "X Premium", "X", "xurl", "pygount", "Wayback Machine", "Jina",
        // 공식 스킬
        "Actual Computer", "Actual", "Antigravity", "Archify", "Auteur", "Blackbox", "Blender", "Brag Slim", "Brag",
        "Chrome", "Comfy Cloud", "ComfyUI", "DESIGN.md", "Docker", "Excalidraw", "Grok Build", "Grok", "HeartMuLa",
        "HyperFrames", "Hyperframes", "Hyperliquid", "Impeccable", "JupyterLab", "NVIDIA", "OpenCode", "OpenHands",
        "Pillow", "Playwright", "Pretext", "SuperGrok", "Unreal Editor", "Unreal MCP", "Xcode", "agy", "boxes", "cowsay",
        "cryptography", "hamelnb", "imgflip", "inference.sh", "infsh", "pyfiglet", "tldraw offline", "tldraw", "uv", "xAI",
        "Accelerate", "AgentMail", "agentmail", "Alpha Vantage", "Axolotl", "Chroma", "DSPy", "FAISS", "FastMCP",
        "Flash Attention", "GLM", "Go", "Google", "Homebrew", "Hugging Face", "Lambda", "PyTorch Lightning", "Lightning",
        "Stripe Link", "Link", "Stripe Projects", "Projects", "Modal", "Muse", "NeMo Curator", "NeuroSkill", "OBLITERATUS",
        "Ollama", "OpenBCI", "PEFT", "Pinggy", "Polymarket", "PyTorch", "Qwen", "SAELens", "SAM", "SimPO", "Tenor",
        "TensorRT-LLM", "TorchTitan", "USDA", "Unsloth", "Yahoo", "bash", "curl", "jq", "llama.cpp", "lm-eval", "mcporter",
        "pokemon-agent", "slime", "songsee", "ssh", "vLLM",
        "Bland", "Box", "box", "Browserbase", "Canvas", "Cloudflare", "cloudflared", "Hue", "KIE AI", "Netlify",
        "OpenRouter", "Parallel", "parallel-cli", "1Password", "op", "Reddit", "Shop", "shop", "SiYuan", "Twilio", "Vapi",
        "ast-grep", "blogwatcher-cli", "debugpy", "file", "here.now", "nmap", "openhue", "page-agent", "qmd", "scrapling",
        "sherlock", "sqlite", "tmux", "whatweb",
        // 화면에서 그대로 찾아 눌러야 하거나, 지워지는 것을 정확히 알려야 하는 이름
        "Develop 메뉴", "AllToolsets", ".claude 폴더",
    ]
    /// 한글로 바꾸면 오히려 알아보기 어려운 일상 약어와 단위. MCP는 앱의 분류 이름("MCP 연결")과 같은 말이다.
    static let everydayAbbreviations = ["AI", "PDF", "GIF", "MP4", "GB", "MCP"]

    static let quotes: Set<Character> = ["\"", "'", "“", "”", "‘", "’", "「", "」", "『", "』"]

    static func problems(_ entry: SkillExplanation) -> [String] {
        var out: [String] = []
        let fields: [(name: String, value: String, limit: Int)] =
            [("title", entry.title, 40), ("does", entry.does, 200), ("say", entry.say, 100), ("needs", entry.needs, 200)]
            + entry.uses.enumerated().map { ("uses[\($0.offset)]", $0.element, 60) }

        if !(1...3).contains(entry.uses.count) { out.append("uses 개수가 1~3이 아님(\(entry.uses.count)개)") }

        for field in fields {
            let value = field.value
            if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                out.append("\(field.name) 빈 칸")
                continue
            }
            if value != value.trimmingCharacters(in: .whitespacesAndNewlines) { out.append("\(field.name) 앞뒤 공백") }
            if value.contains(where: \.isNewline) { out.append("\(field.name) 줄바꿈이 있음") }
            if value.count > field.limit { out.append("\(field.name) \(field.limit)자를 넘음(\(value.count)자)") }
            for word in bannedKorean where value.contains(word) { out.append("\(field.name) 금지 낱말 '\(word)'") }

            // say는 직원에게 그대로 말해 볼 예시라 영어를 허용한다.
            if field.name != "say" {
                let rest = withoutAllowedNames(value)
                var reported: Set<String> = []
                for word in latinWords(rest) where reported.insert(word).inserted {
                    out.append(bannedLatin.contains(word) ? "\(field.name) 금지 낱말 '\(word)'" : "\(field.name) 영어 낱말 '\(word)'")
                }
            }
        }

        for (name, value) in [("does", entry.does), ("needs", entry.needs)] {
            for sentence in sentences(value) {
                if sentence.count > 45 { out.append("\(name) 45자를 넘는 문장(\(sentence.count)자): \(sentence)") }
                if !endsPolitely(sentence) { out.append("\(name) 요로 끝나지 않는 문장: \(sentence)") }
            }
        }
        for (index, use) in entry.uses.enumerated() where !use.isEmpty && !use.hasSuffix("때") {
            out.append("uses[\(index)] 때로 끝나지 않음: \(use)")
        }
        if entry.say.contains(where: { quotes.contains($0) }) { out.append("say 따옴표가 있음") }
        return out
    }

    /// 마침표·물음표·느낌표 뒤가 공백이거나 글 끝일 때만 자른다(`Node.js`, `Python 3.12` 같은 이름을 자르지 않는다).
    static func sentences(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        let characters = Array(text)
        for (index, character) in characters.enumerated() {
            current.append(character)
            let ends = character == "." || character == "?" || character == "!"
            let nextIsBreak = index + 1 == characters.count || characters[index + 1].isWhitespace
            if ends && nextIsBreak {
                out.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
                current = ""
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { out.append(tail) }
        return out
    }

    static func endsPolitely(_ sentence: String) -> Bool {
        sentence.hasSuffix("요.") || sentence.hasSuffix("요?") || sentence.hasSuffix("요!")
    }

    /// 허용 이름을 적힌 그대로(대소문자 구분, 영어 글자에 붙어 있지 않을 때만) 지운다.
    static func withoutAllowedNames(_ text: String) -> String {
        let names = (allowedNames + everydayAbbreviations).sorted { $0.count > $1.count }
        let alternatives = names.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        guard let pattern = try? NSRegularExpression(pattern: "(?<![A-Za-z])(?:\(alternatives))(?![A-Za-z])") else { return text }
        return pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
    }

    static func latinWords(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        for character in text {
            if character.isASCII && character.isLetter {
                current.append(character)
            } else if !current.isEmpty {
                out.append(current)
                current = ""
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    static func duplicateTitles(_ entries: [String: SkillExplanation]) -> [String] {
        var byTitle: [String: [String]] = [:]
        for (key, entry) in entries { byTitle[entry.title, default: []].append(key) }
        return byTitle.filter { $0.value.count > 1 }
            .map { "\($0.value.sorted().joined(separator: ", ")): title이 같음 '\($0.key)'" }
            .sorted()
    }

    static func report(_ problems: [String]) -> String { problems.joined(separator: "\n") }
}

// MARK: - 식별자 목록 (사람이 옮겨 적음)

private enum K4SkillTextList {
    static func difference(_ actual: Set<String>, _ expected: Set<String>) -> String {
        "빠진 것: \(expected.subtracting(actual).sorted()) / 목록에 없는 것: \(actual.subtracting(expected).sorted())"
    }

    static let official: Set<String> = Set(officialByCategory.flatMap { category, names in
        names.split(separator: " ").map { "official/\(category)/\($0)" }
    })

    static let bundled: Set<String> = Set(bundledNames.split(separator: " ").map { "bundled/\($0)" })

    /// Hermes `optional-skills/` 아래 142개. 분류 폴더 → 스킬 경로.
    static let officialByCategory: [(String, String)] = [
        ("autonomous-ai-agents", "agent-merge-conflict-arbiter antigravity-cli blackbox dynamic-workflow grok opencode openhands"),
        ("blockchain", "evm hyperliquid solana"),
        ("communication", "one-three-one-rule"),
        ("creative", """
            ai-presenter-video anatomy archify ascii-art auteur baoyu-article-illustrator baoyu-comic brag brag-slim comfyui \
            concept-diagrams creative-ideation design-md draw-your-font dream-loop excalidraw heartmula hyperframes impeccable \
            ip-as-logo kanban-video-orchestrator meme-generation mono-color pixel-art pretext simple-english sketch \
            social-media-content-calendar system-atlas tldraw-offline unreal-mcp
            """),
        ("data-science", "jupyter-notebook"),
        ("devops", """
            actual-setup docker-management hermes-s6-container-supervision inference-sh-cli pinggy-tunnel \
            setup-wizard-generator watchers
            """),
        ("dogfood", "adversarial-ux-test"),
        ("email", "agentmail"),
        ("finance", "3-statement-model comps-analysis dcf-model excel-author lbo-model merger-model polymarket pptx-author stocks"),
        ("gaming", "minecraft-modpack-server pokemon-player"),
        ("health", "fitness-nutrition neuroskill-bci"),
        ("mcp", "fastmcp mcp-oauth-remote-gateway mcporter"),
        ("media", "gif-search songsee"),
        ("mlops", """
            accelerate chroma evaluation/evaluating-llms-harness faiss flash-attention inference/llama-cpp \
            inference/serving-llms-vllm lambda-labs modal models/segment-anything-model nemo-curator obliteratus peft \
            pytorch-fsdp pytorch-lightning research/dspy saelens simpo slime tensorrt-llm torchtitan training/axolotl \
            training/unsloth
            """),
        ("payments", "stripe-link-cli stripe-projects"),
        ("productivity", """
            box canvas decision-questionnaire google-workspace here-now live-dashboard memento-flashcards property-listings \
            shop siyuan telephony
            """),
        ("research", """
            bioinformatics blogwatcher darwinian-evolver domain-intel drug-discovery gitnexus-explorer llm-wiki \
            osint-investigation parallel-cli qmd research-paper-writing rss-feeds scrapling
            """),
        ("security", "1password godmode oss-forensics sherlock unbroker web-pentest"),
        ("smart-home", "openhue"),
        ("social-media", "reddit-reading"),
        ("software-development", """
            ast-grep code-wiki grill-me hermes-agent-skill-authoring inspecting-hermes-desktop-dom node-inspect-debugger \
            pr-lens python-debugpy rest-graphql-debug subagent-driven-development
            """),
        ("web-development", "cloudflare-temporary-deploy har-derived-api-client page-agent publish-site scrollcraft"),
    ]

    /// Hermes `skills/` 아래 43개. 머리말의 `name`.
    static let bundledNames = """
        apple-notes apple-reminders findmy imessage claude-code codex computer-use hermes-agent architecture-diagram \
        ascii-video baoyu-infographic claude-design humanizer manim-video p5js popular-web-designs songwriting-and-ai-music \
        sdlc-review email-inbox-triage himalaya youtube-content obsidian document-to-action-items maps meeting-action-items \
        microsoft-office pdf product-price-monitor teams-meeting-pipeline weekly-review-planning arxiv \
        competitor-news-monitor grounded-citations xurl codebase-inspection dogfood github requesting-code-review \
        simplify-code spike systematic-debugging test-driven-development blocked-page-recovery
        """
}
