import AppKit
import SwiftUI

/// 탭마다 별도 초안과 허용된 동작만 전달한다.
struct ComposerBindings {
    var text: Binding<String>
    var placeholder: String
    var running: Bool
    var canSend: Bool
    var model: String
    var reasoning: String
    var permission: String
    var disabledReason: String
    var send: () -> Void
    var stop: () -> Void
    var usage: Double? = nil
    var attach: (() -> Void)? = nil
    var chooseModel: (() -> Void)? = nil
    var chooseReasoning: (() -> Void)? = nil
    var choosePermission: (() -> Void)? = nil
    var compact: (() -> Void)? = nil
    /// 붙인 사진 칩(개발실). 비어 있으면 칩 줄을 그리지 않는다.
    var photos: [ComposerPhoto] = []
    var removePhoto: ((String) -> Void)? = nil
    /// 입력칸에 붙여넣은 그림·파일. nil이면 붙여넣기는 글만 받는다.
    var pasteImage: ((PendingFile) -> Void)? = nil
    var pasteURLs: (([URL]) -> Void)? = nil
}

/// 입력창에 붙인 사진 칩 하나(축소본만).
struct ComposerPhoto: Identifiable, Equatable {
    let id: String
    let name: String
    let preview: NSImage?
}
