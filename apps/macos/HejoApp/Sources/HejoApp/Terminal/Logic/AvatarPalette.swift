// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation

/// 직원 아바타 색·글자 선택. 프로필 이름으로 항상 같은 색이 나온다(Swift의 `hashValue`는 실행마다 달라 쓰지 않는다).
enum AvatarPalette {
    /// 시안 v23의 직원 색 다섯 가지(mira·nova·atlas·rumi·juno 순서).
    static let hexColors: [UInt32] = [0xB86A4B, 0x3D8F82, 0x4A78B5, 0x8A6FB0, 0x7D8A3C]

    /// 사용자 본인(`me`) 색.
    static let userHex: UInt32 = 0x6B6B70

    /// 화면이 그리는 가장 큰 아바타 지름(pt). 직원 사진은 이 크기의 2배 화소로 줄여 둔다.
    static let largestSize: CGFloat = 28

    /// FNV-1a(32비트)로 프로필 이름을 색 번호로 바꾼다.
    static func index(for profile: String) -> Int {
        var hash: UInt32 = 2_166_136_261
        for byte in profile.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        return Int(hash % UInt32(hexColors.count))
    }

    static func hex(for profile: String) -> UInt32 { hexColors[index(for: profile)] }

    /// 아바타에 쓰는 첫 글자(대문자). 이름이 비어 있으면 `?`.
    static func initial(for name: String) -> String {
        guard let first = name.trimmingCharacters(in: .whitespaces).first else { return "?" }
        return String(first).uppercased()
    }
}
