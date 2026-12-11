import Foundation

/// 서식 색 계열. 글이 얹히는 바탕이 어두우면 `.dark`(다크 테마 카드·말풍선, 라이트 테마의 검은 사용자 말풍선),
/// 밝으면 `.light`.
enum MarkdownScheme: Hashable, Sendable {
    case dark, light
}

/// 서식 색 토큰(`0xRRGGBB`). 터미널 팔레트(`TerminalPalette`)의 카드·호박색 값과 시안 markdown-mock.html에서 가져왔고,
/// 모든 글자 색은 놓이는 바탕 위에서 4.5:1 이상이다(`MarkdownContrast`, 시험이 확인).
struct MarkdownTheme: Sendable {
    let scheme: MarkdownScheme
    let ink: UInt32
    let headingInk: UInt32
    let subheadingInk: UInt32
    let meta: UInt32
    let quoteInk: UInt32
    let quoteBackground: UInt32
    let quoteBar: UInt32
    let inlineCodeInk: UInt32
    let inlineCodeBackground: UInt32
    let codeBlockInk: UInt32
    let codeBlockBackground: UInt32
    let codeBlockBorder: UInt32
    let codeLanguageInk: UInt32
    let tableLine: UInt32
    let tableHeaderBackground: UInt32
    let linkInk: UInt32
    let chipInk: UInt32
    let chipBackground: UInt32
    /// 글머리·번호 색(호박색).
    let accent: UInt32
    /// ☑ 색.
    let checkDone: UInt32
    let rule: UInt32
    let headingRule: UInt32
    let cautionBackground: UInt32
    let cautionBorder: UInt32
    let cautionTitle: UInt32
    let noteBackground: UInt32
    let noteBorder: UInt32
    let noteTitle: UInt32
    let doneBackground: UInt32
    let doneBorder: UInt32
    let doneTitle: UInt32
    /// 글이 얹힐 수 있는 가장 가까운 바탕들(말풍선·카드).
    let surfaces: [UInt32]
    /// 기존 hejo 5색 원색(`MessageFormat.colors`).
    static let baseColors: [MarkdownColorName: UInt32] = [
        .red: 0xE05252, .orange: 0xCC7A29, .green: 0x309968, .blue: 0x4285E8, .purple: 0xA16BDD,
    ]

    static let dark = MarkdownTheme(
        scheme: .dark,
        ink: 0xE4E6EB, headingInk: 0xFFFFFF, subheadingInk: 0xC9D1E3, meta: 0xA9AEBB,
        quoteInk: 0xCFD6E6, quoteBackground: 0x222B40, quoteBar: 0x5B8DEF,
        inlineCodeInk: 0xFFD27A, inlineCodeBackground: 0x20232B,
        codeBlockInk: 0xCFE3FF, codeBlockBackground: 0x0F1526, codeBlockBorder: 0x2C3550, codeLanguageInk: 0x8E9AB5,
        tableLine: 0x4A5170, tableHeaderBackground: 0x383F55,
        linkInk: 0x8FB8FF, chipInk: 0xB7CEFF, chipBackground: 0x26365E,
        accent: 0xF2B01E, checkDone: 0x4CC38A, rule: 0x4A5170, headingRule: 0x4A5170,
        cautionBackground: 0x3A2F12, cautionBorder: 0x6B5420, cautionTitle: 0xFFC94D,
        noteBackground: 0x1B2A44, noteBorder: 0x35507F, noteTitle: 0x8FB8FF,
        doneBackground: 0x16342A, doneBorder: 0x2E6B52, doneTitle: 0x5FE0A0,
        surfaces: [0x2B2D34, 0x3A3D46, 0x1F2126])

    static let light = MarkdownTheme(
        scheme: .light,
        ink: 0x171717, headingInk: 0x000000, subheadingInk: 0x3B4558, meta: 0x5F6675,
        quoteInk: 0x3A4256, quoteBackground: 0xE9EFFB, quoteBar: 0x3B6FD8,
        inlineCodeInk: 0x8A5C00, inlineCodeBackground: 0xEFE6CC,
        codeBlockInk: 0xCFE3FF, codeBlockBackground: 0x0F1526, codeBlockBorder: 0x2C3550, codeLanguageInk: 0x8E9AB5,
        tableLine: 0xB8C0D2, tableHeaderBackground: 0xECEFF5,
        linkInk: 0x1B5BD0, chipInk: 0x1B3F8F, chipBackground: 0xDCE6FB,
        accent: 0x8A5C00, checkDone: 0x187548, rule: 0xB8C0D2, headingRule: 0xD0D5E0,
        cautionBackground: 0xFFF4D6, cautionBorder: 0xE0B850, cautionTitle: 0x7A5200,
        noteBackground: 0xE7F0FF, noteBorder: 0x9DB8EA, noteTitle: 0x1B4FB0,
        doneBackground: 0xE3F6EC, doneBorder: 0x8CCBA9, doneTitle: 0x14693F,
        surfaces: [0xFFFFFF, 0xF7F8FA])

    static func make(_ scheme: MarkdownScheme) -> MarkdownTheme { scheme == .dark ? dark : light }

    /// 글자 색 5색이 얹힐 수 있는 모든 바탕(말풍선·인용·표 머리·안내 상자).
    var colorBackgrounds: [UInt32] {
        surfaces + [quoteBackground, tableHeaderBackground, cautionBackground, noteBackground, doneBackground]
    }

    /// 원색을 놓일 바탕 모두에서 4.5:1 이상이 될 때까지 (다크는 흰색 쪽, 라이트는 검정 쪽으로) 섞은 값.
    func color(_ name: MarkdownColorName) -> UInt32 {
        let base = Self.baseColors[name] ?? ink
        return MarkdownContrast.adjust(base, against: colorBackgrounds, toward: scheme == .dark ? 0xFFFFFF : 0x000000)
    }

    /// `ink` 위 모든 글자 색(시험용 목록): (이름, 글자, 바탕들).
    var textPairs: [(name: String, foreground: UInt32, backgrounds: [UInt32])] {
        var pairs: [(String, UInt32, [UInt32])] = [
            ("ink", ink, surfaces + [quoteBackground, tableHeaderBackground, cautionBackground, noteBackground, doneBackground]),
            ("headingInk", headingInk, surfaces),
            ("subheadingInk", subheadingInk, surfaces),
            ("meta", meta, surfaces + [quoteBackground]),
            ("quoteInk", quoteInk, [quoteBackground]),
            ("inlineCode", inlineCodeInk, [inlineCodeBackground]),
            ("codeBlock", codeBlockInk, [codeBlockBackground]),
            ("codeLanguage", codeLanguageInk, [codeBlockBackground]),
            ("link", linkInk, surfaces + [quoteBackground, chipBackground, tableHeaderBackground]),
            ("chip", chipInk, [chipBackground]),
            ("accent", accent, surfaces),
            ("checkDone", checkDone, surfaces),
            ("cautionTitle", cautionTitle, [cautionBackground]),
            ("noteTitle", noteTitle, [noteBackground]),
            ("doneTitle", doneTitle, [doneBackground]),
        ]
        for name in MarkdownColorName.allCases { pairs.append(("color." + name.rawValue, color(name), colorBackgrounds)) }
        return pairs
    }
}

/// WCAG 상대 휘도와 대비.
enum MarkdownContrast {
    static func luminance(_ hex: UInt32) -> Double {
        func channel(_ value: UInt32) -> Double {
            let s = Double(value & 0xFF) / 255
            return s <= 0.03928 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(hex >> 16) + 0.7152 * channel(hex >> 8) + 0.0722 * channel(hex)
    }

    static func ratio(_ a: UInt32, _ b: UInt32) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// `target` 쪽으로 2%씩 섞어 모든 바탕에서 `minimum` 이상이 되는 첫 값.
    static func adjust(_ base: UInt32, against backgrounds: [UInt32], toward target: UInt32, minimum: Double = 4.5) -> UInt32 {
        for step in 0...50 {
            let color = mix(base, target, Double(step) / 50)
            if backgrounds.allSatisfy({ ratio(color, $0) >= minimum }) { return color }
        }
        return target
    }

    static func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 {
        func channel(_ shift: UInt32) -> UInt32 {
            let x = Double((a >> shift) & 0xFF), y = Double((b >> shift) & 0xFF)
            return UInt32((x + (y - x) * t).rounded())
        }
        return channel(16) << 16 | channel(8) << 8 | channel(0)
    }

    static func hexString(_ hex: UInt32) -> String { String(format: "#%06X", hex & 0xFFFFFF) }
}
