// 맥 원본 OfficeDaylight.swift를 고치지 않고 단독으로 컴파일하기 위한 대역. 앱에서는 다른 파일이 주는 이름들이다.
import Foundation

let environment = ProcessInfo.processInfo.environment

extension Bundle {
    static let module = Bundle(path: environment["DAYLIGHT_RESOURCES"] ?? "") ?? .main
}

/// 그리기 코드가 쓰는 이름만 있으면 된다.
enum OfficeMotion: String {
    case look, work, glasses
    case phoneHunt = "phone-hunt"
}

/// 원본의 `static let seed = Int.random(in:)`가 표준 함수 대신 이것을 부른다. 그래야 기록을 다시 만들 때 같은 값이 나온다.
extension Int {
    static func random(in range: Range<Int>) -> Int {
        guard let seed = environment["DAYLIGHT_SEED"].flatMap(Int.init), range.contains(seed) else {
            fatalError("DAYLIGHT_SEED가 필요하다")
        }
        return seed
    }
}
