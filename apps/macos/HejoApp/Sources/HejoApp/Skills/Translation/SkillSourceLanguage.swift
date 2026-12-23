// 원문이 어느 언어인지, 번역할 글과 이름인지 정한다. 글자만 한 번 훑는 순수 함수라 줄을 만들 때마다 불러도 된다.
import Foundation

/// 번역할 수 있는 원문 언어. 값은 macOS 번역에 주는 언어 이름이다.
enum SkillSourceLanguage: String, CaseIterable, Sendable {
    case english = "en"
    case chinese = "zh-Hans"
    case japanese = "ja"

    /// 번역할 글의 언어. 한글이 있거나 영어 낱말(두 글자 이상)·한자·가나가 하나도 없으면 `nil`.
    ///
    /// 섞인 글은 이렇게 정한다.
    /// - 한자·가나의 글자 수가 영어 낱말 수보다 적으면 영어다. `Search Zhihu (知乎) posts`는 영어 문장이고,
    ///   `使用 React Native 开发应用`은 제품 이름이 섞인 중국어 문장이다. 주소 안의 낱말은 세지 않는다.
    /// - 그 밖에는 가나가 있으면 일본어, 한자만 있으면 중국어다. 중국어 글에 멋으로 넣은 `の` 하나에 끌려가지 않게
    ///   가나가 한자의 10분의 1보다 적으면 중국어로 본다.
    static func of(_ text: String) -> SkillSourceLanguage? {
        var run = 0, words = 0, han = 0, kana = 0
        var hasWord = false, inAddress = false
        var last: UInt32 = 0, beforeLast: UInt32 = 0
        for scalar in text.unicodeScalars {
            let value = scalar.value
            defer { (beforeLast, last) = (last, value) }
            if inAddress {
                // 주소는 빈칸에서 끝난다. 중국어·일본어 글은 주소 뒤에 빈칸 없이 이어지기도 한다.
                if value > 0x20, value < 0x7F { continue }
                inAddress = false
            }
            if value == 0x2F, last == 0x2F, beforeLast == 0x3A {
                // `https://`의 `https`도 뺀다.
                words = max(0, words - 1)
                run = 0
                inAddress = true
                continue
            }
            switch SkillScript.of(scalar) {
            case .hangul: return nil
            case .latin:
                run += 1
                if run == 2 { words += 1; hasWord = true }
                continue
            case .han: han += 1
            case .kana: kana += 1
            case .other: break
            }
            run = 0
        }
        if han + kana > 0, han + kana >= words { return kana > 0 && kana * 10 >= han ? .japanese : .chinese }
        return hasWord ? .english : nil
    }
}

/// 번역을 시도할 글인가: 한글이 없고 영어 낱말이나 한자·가나가 있다.
enum SkillTranslatable {
    static func check(_ text: String) -> Bool { SkillSourceLanguage.of(text) != nil }
}

/// 목록 줄의 이름 가운데 번역할 것을 고른다(핸드오프 6.4절).
enum SkillNameTranslation {
    /// 번역기에 보낼 글(`-`·`_`는 빈칸). 번역하지 않는 이름이면 `nil`.
    /// 한 낱말 영어 이름은 제품 이름일 수 있어 그대로 둔다. 숫자뿐인 조각은 낱말로 세지 않는다(`gpt-4`).
    static func source(_ name: String) -> String? {
        var out = String.UnicodeScalarView()
        var words = 0, run = 0
        var counted = false, hasWord = false, foreign = false, gap = false
        for scalar in name.unicodeScalars {
            if scalar == "-" || scalar == "_" || scalar == " " || scalar.properties.isWhitespace {
                gap = !out.isEmpty
                counted = false
                run = 0
                continue
            }
            switch SkillScript.of(scalar) {
            case .hangul: return nil
            case .han, .kana:
                foreign = true
                run = 0
            case .latin:
                if !counted { words += 1; counted = true }
                run += 1
                if run >= 2 { hasWord = true }
            case .other: run = 0
            }
            if gap { out.append(" "); gap = false }
            out.append(scalar)
        }
        return foreign || (words >= 2 && hasWord) ? String(out) : nil
    }
}

/// 글자 하나의 갈래.
enum SkillScript {
    case latin, hangul, han, kana, other

    static func of(_ scalar: Unicode.Scalar) -> SkillScript {
        let value = scalar.value
        if value < 0x80 { return (0x61...0x7A).contains(value | 0x20) ? .latin : .other }
        switch value {
        case 0xAC00...0xD7A3, 0x1100...0x11FF, 0x3130...0x318F: return .hangul
        // 가운뎃점(`・`)은 중국어 이름에도 쓰여 가나로 세지 않는다.
        case 0x3041...0x3096, 0x309D...0x309F, 0x30A1...0x30FA, 0x30FC...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9D: return .kana
        case 0x3005, 0x3007, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF: return .han
        default: return .other
        }
    }

    /// 낱말 사이에 빈칸을 두지 않는 글자(한자·가나와 그 문장 부호).
    static func isUnspaced(_ scalar: Unicode.Scalar?) -> Bool {
        guard let scalar else { return false }
        let script = of(scalar)
        return script == .han || script == .kana || (0x3000...0x303F).contains(scalar.value) || (0xFF00...0xFFEF).contains(scalar.value)
    }
}
