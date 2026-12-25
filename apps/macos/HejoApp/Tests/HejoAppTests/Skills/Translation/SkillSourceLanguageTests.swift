import Testing

@testable import HejoApp

@Suite struct SkillSourceLanguageTests {
    @Test(arguments: [
        ("Find flights quickly.", SkillSourceLanguage.english),
        ("Read https://example.com", .english),
        ("快速查找航班", .chinese),
        ("視頻摘要工具", .chinese),
        ("動画を要約する", .japanese),
        ("スキル", .japanese),
        ("東京の天気", .japanese),
    ])
    func 글자로_언어를_정한다(text: String, language: SkillSourceLanguage) {
        #expect(SkillSourceLanguage.of(text) == language)
        #expect(SkillTranslatable.check(text))
    }

    @Test(arguments: [
        // 제품 이름이 섞인 중국어·일본어 문장.
        ("使用 React Native Expo 开发跨平台应用", SkillSourceLanguage.chinese),
        ("用 OpenAI Whisper API 转录", .chinese),
        ("Notion のページを Slack に送る", .japanese),
        // 다른 언어의 낱말이 섞인 영어 문장.
        ("Search Zhihu (知乎) posts and export them", .english),
        ("Learn how to read すし menus in Tokyo", .english),
        // 주소 안의 낱말은 세지 않는다.
        ("请访问 https://www.example.com/docs/getting/started 查看", .chinese),
        ("打开https://www.example.com/docs/getting/started，然后", .chinese),
        // 멋으로 넣은 가나 하나와 이름 사이의 가운뎃점.
        ("这是一个帮助你管理日常任务和提醒事项的小助手の", .chinese),
        ("列夫・托尔斯泰", .chinese),
    ])
    func 섞인_글은_많은_쪽의_언어로_본다(text: String, language: SkillSourceLanguage) {
        #expect(SkillSourceLanguage.of(text) == language)
    }

    @Test(arguments: ["", "  ", "12 / 34", "a 1 b", "🎬 !!", "항공권을 찾아요 flights", "视频 요약", "ㅋㅋ video",
                      "https://example.com/path", "12 https://example.com 34"])
    func 한글이_있거나_옮길_낱말이_없으면_번역하지_않는다(text: String) {
        #expect(SkillSourceLanguage.of(text) == nil)
        #expect(!SkillTranslatable.check(text))
    }

    @Test(arguments: [
        ("video-summary", "video summary"),
        ("Video Summary", "Video Summary"),
        ("__youtube_transcript--helper ", "youtube transcript helper"),
        ("s3-upload", "s3 upload"),
        ("视频总结", "视频总结"),
        ("图", "图"),
        ("動画-要約", "動画 要約"),
        ("知乎-search", "知乎 search"),
    ])
    func 번역할_이름은_이음표를_빈칸으로_바꾼다(name: String, expected: String) {
        #expect(SkillNameTranslation.source(name) == expected)
        #expect(SkillTranslatable.check(expected))
    }

    @Test(arguments: ["", "-", "whisper", "VideoSummary", "-whisper-", "gpt-4", "a-b", "123-456", "유튜브 요약", "youtube-요약-helper"])
    func 한_낱말_이름과_한글_이름은_번역하지_않는다(name: String) {
        #expect(SkillNameTranslation.source(name) == nil)
    }
}
