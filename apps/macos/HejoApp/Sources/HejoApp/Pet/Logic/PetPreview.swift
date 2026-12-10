// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: PetController.swift의 previewNames).
import Foundation

/// 설정 창의 '동작 미리보기'가 차례로 보여 주는 자세 이름. 실제 작업과는 별개다.
enum PetPreview {
    static let names = PetAnimation.allCases.map(\.name) + ["방향 보기 1", "방향 보기 2", "조는 중"]
    /// 졸기 행은 한 바퀴를 다 보여 주고, 나머지는 2초씩.
    static func seconds(forRow row: Int) -> TimeInterval { row == PetAnimationTimeline.dozeRow ? PetAnimationTimeline.dozeCycle : 2 }
    static let pointerSeconds: TimeInterval = 15
}
