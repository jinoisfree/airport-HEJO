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
}
