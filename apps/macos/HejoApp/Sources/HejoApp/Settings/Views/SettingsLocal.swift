// HEJO v1 7단계 신규(갈래 S). 뷰 지역 상태 래퍼. Command Line Tools의 SDK에서는 `@State`가 매크로라 빌드되지 않아 `State`를 직접 감싼다.
// (터미널의 `Local`과 같은 방식. 그 파일은 다른 갈래 소유라 따로 둔다.)
import SwiftUI

@propertyWrapper
struct SettingsLocal<Value>: DynamicProperty {
    private var storage: State<Value>
    init(wrappedValue: Value) { storage = State(initialValue: wrappedValue) }
    var wrappedValue: Value {
        get { storage.wrappedValue }
        nonmutating set { storage.wrappedValue = newValue }
    }
    var projectedValue: Binding<Value> { storage.projectedValue }
}
