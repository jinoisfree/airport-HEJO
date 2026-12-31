// HEJO v1 7단계(갈래 D). S5 '동작 줄이기'를 터미널 화면 전체에 전달한다.
import SwiftUI

private struct HejoReduceMotionKey: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

extension EnvironmentValues {
    /// 설정 창의 '동작 줄이기'(`MotionPolicy.isReduced`)를 시스템 값과 합친 결과. 터미널 루트가 정한다. 없으면 시스템 값을 쓴다.
    var hejoReduceMotion: Bool? {
        get { self[HejoReduceMotionKey.self] }
        set { self[HejoReduceMotionKey.self] = newValue }
    }
}

/// 활주로·비행기·반짝임 같은 움직임 뷰가 쓰는 '줄일지' 값. 설정(`hejoReduceMotion`)을 먼저, 없으면 시스템 값을 따른다.
@propertyWrapper
struct EffectiveReduceMotion: DynamicProperty {
    @Environment(\.accessibilityReduceMotion) private var system
    @Environment(\.hejoReduceMotion) private var configured

    var wrappedValue: Bool { configured ?? system }
}

/// 터미널 루트에 붙여 설정이 바뀌면 아래 모든 움직임 뷰가 다시 그려지게 한다.
struct MotionPolicyModifier: ViewModifier {
    let model: TerminalModel
    @Environment(\.accessibilityReduceMotion) private var system

    func body(content: Content) -> some View {
        content.environment(\.hejoReduceMotion, model.isMotionReduced(system: system))
    }
}

extension View {
    func appliesMotionPolicy(of model: TerminalModel) -> some View { modifier(MotionPolicyModifier(model: model)) }
}

/// 정지 그림을 만들 때 비행기와 하위 작업을 같은 시각으로 그린다.
private struct BoardFrameTimeKey: EnvironmentKey {
    static let defaultValue: TimeInterval? = nil
}

extension EnvironmentValues {
    var boardFrameTime: TimeInterval? {
        get { self[BoardFrameTimeKey.self] }
        set { self[BoardFrameTimeKey.self] = newValue }
    }
}
