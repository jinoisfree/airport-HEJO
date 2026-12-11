// 다크·라이트 색 대비(WCAG, 4.5:1 이상).
import Testing

@testable import HejoApp

@Suite struct MarkdownContrastTests {
    @Test func contrastMathMatchesKnownValues() {
        #expect(abs(MarkdownContrast.ratio(0x000000, 0xFFFFFF) - 21) < 0.001)
        #expect(abs(MarkdownContrast.ratio(0x777777, 0xFFFFFF) - 4.48) < 0.02)
        #expect(MarkdownContrast.ratio(0xFFFFFF, 0xFFFFFF) == 1)
        #expect(MarkdownContrast.hexString(0x0A0B0C) == "#0A0B0C")
    }

    // 규칙: 모든 글자 색은 놓이는 모든 바탕 위에서 4.5:1 이상(다크·라이트 두 계열).
    @Test(arguments: [MarkdownScheme.dark, .light])
    func everyTextColorHasAtLeast4_5ToOneOnItsBackgrounds(scheme: MarkdownScheme) {
        let theme = MarkdownTheme.make(scheme)
        #expect(theme.textPairs.count >= 20)
        for pair in theme.textPairs {
            for background in pair.backgrounds {
                let ratio = MarkdownContrast.ratio(pair.foreground, background)
                #expect(ratio >= 4.5, "\(scheme) \(pair.name) \(MarkdownContrast.hexString(pair.foreground)) on \(MarkdownContrast.hexString(background)) = \(ratio)")
            }
        }
    }

    // 규칙: 5색은 기존 hejo 원색에서 출발해 필요한 만큼만 밝게(다크)·어둡게(라이트) 한다. 원색이 이미 충분하면 그대로.
    @Test func fiveColorsStartFromOriginalHuesAndOnlyShiftTowardContrast() {
        for scheme in [MarkdownScheme.dark, .light] {
            let theme = MarkdownTheme.make(scheme)
            for name in MarkdownColorName.allCases {
                let base = MarkdownTheme.baseColors[name]!
                let adjusted = theme.color(name)
                let backgrounds = theme.colorBackgrounds
                if backgrounds.allSatisfy({ MarkdownContrast.ratio(base, $0) >= 4.5 }) {
                    #expect(adjusted == base)
                } else {
                    // 섞은 비율이 절반 이하: 색상이 남아 있다.
                    let target: UInt32 = scheme == .dark ? 0xFFFFFF : 0x000000
                    let halfway = MarkdownContrast.mix(base, target, 0.6)
                    #expect(MarkdownContrast.ratio(adjusted, base) <= MarkdownContrast.ratio(halfway, base) + 0.001)
                }
                #expect(backgrounds.allSatisfy { MarkdownContrast.ratio(adjusted, $0) >= 4.5 })
            }
        }
        // 다크는 원색보다 밝고, 라이트는 원색보다 어둡거나 같다.
        for name in MarkdownColorName.allCases {
            #expect(MarkdownContrast.luminance(MarkdownTheme.dark.color(name)) >= MarkdownContrast.luminance(MarkdownTheme.baseColors[name]!))
            #expect(MarkdownContrast.luminance(MarkdownTheme.light.color(name)) <= MarkdownContrast.luminance(MarkdownTheme.baseColors[name]!))
        }
    }

    // 규칙: 팔레트 값은 기존 터미널 팔레트와 같은 값(다크 카드 글자, 라이트 카드 글자, 호박색).
    @Test func themeReusesTerminalPaletteValues() {
        #expect(MarkdownTheme.dark.ink == 0xE4E6EB && MarkdownTheme.dark.surfaces.contains(0x2B2D34) && MarkdownTheme.dark.surfaces.contains(0x3A3D46))
        #expect(MarkdownTheme.light.ink == 0x171717 && MarkdownTheme.light.surfaces.contains(0xFFFFFF) && MarkdownTheme.light.surfaces.contains(0xF7F8FA))
        #expect(MarkdownTheme.dark.accent == 0xF2B01E && MarkdownTheme.light.accent == 0x8A5C00)
    }
}
