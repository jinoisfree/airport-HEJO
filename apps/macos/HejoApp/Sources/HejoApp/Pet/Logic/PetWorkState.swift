// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: PetState.swift). 변경: 이름을 PetWorkState로 바꾸고 화면 문구·순위를 뺐다(자세 행만 남김).
import Foundation

/// 펫이 보여 줄 작업 상태. 자세 표의 행 번호(`row`)가 원본과 같다.
enum PetWorkState: String, Equatable {
    case idle, running, waiting, responded, failed, interrupted, unknown

    /// 스프라이트 시트의 행. 작업 중 7, 허락 대기 6, 응답 3(손 흔들기), 오류 5, 나머지 0(쉬기).
    var row: Int {
        switch self {
        case .running: return 7
        case .waiting: return 6
        case .responded: return 3
        case .failed: return 5
        default: return 0
        }
    }
}
