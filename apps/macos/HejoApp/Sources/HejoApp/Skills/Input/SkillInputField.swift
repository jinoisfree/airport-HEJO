// 스킬 장터의 공용 입력칸(핸드오프 5절). 뼈대: V4 갈래가 채운다. 겉모양(인자)은 다른 갈래가 쓰므로 바꾸지 않는다.
import AppKit
import SwiftUI

struct SkillInputField: View {
    enum Kind: Equatable {
        case singleLine
        /// 최소 높이. 넘치면 칸 안에서 스크롤한다.
        case multiLine(minHeight: CGFloat)
        case secret
    }

    /// 끌어 놓은 것. 폴더는 `acceptsFolder`일 때만 받는다.
    let kind: Kind
    /// VoiceOver 이름이자 칸 위 이름표(`showsLabel`이 거짓이면 이름만).
    let label: String
    @Binding var text: String
    var showsLabel = true
    var placeholder = ""
    var help: String?
    var error: String?
    /// 넘은 글자 수를 보이기만 한다. 자르지 않는다.
    var limit: Int?
    var accessibilityID = ""
    var autofocus = false
    var acceptsFolder = false
    /// 칸 앞에 둘 그림(검색 돋보기 등).
    var symbol: String?
    /// 시험은 이름 있는 클립보드를 넣는다.
    var pasteboard: NSPasteboard = .general
    /// 한 줄·비밀 칸의 Enter(한글 조합 중에는 부르지 않는다).
    var onSubmit: () -> Void = {}
    var onCancel: () -> Void = {}

    var body: some View { TextField(label, text: $text) }
}

/// 붙여 넣은 키 다듬기: 앞뒤 공백·줄바꿈만 뗀다. 가운데 줄바꿈이 있거나 비었으면 저장하지 않는다.
enum SkillSecretText {
    enum Result: Equatable { case value(String), empty, containsNewline }
    static func normalized(_ raw: String) -> Result { .empty }
}
