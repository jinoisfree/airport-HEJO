import SwiftUI

extension StudioReadiness {
    /// 격리 실행 환경의 준비 상태 설명. 개발 모델·추론 목록의 원본은 아니다(그것은 서버 작업의 models다).
    var limitation: String? {
        switch environment {
        case .unavailable: return "이 환경에서는 개발실의 격리 실행을 사용할 수 없어요."
        case .imageUnapproved: return "이 앱에는 승인된 개발실 이미지 정보가 없어요."
        case .available:
            if models.isEmpty && reasoningLevels.isEmpty { return "개발실에서 지원하는 모델과 추론 단계가 없어요." }
            if models.isEmpty { return "개발실에서 지원하는 모델이 없어요." }
            if reasoningLevels.isEmpty { return "개발실에서 지원하는 추론 단계가 없어요." }
            return nil
        }
    }
}

/// 통합 전 호환용 자리. 설정 화면이 이 이름을 쓰는 동안만 남긴다.
/// 실제 개발실은 `StudioWorkspace(model:client:push:content:)`이고, 이 뷰는 아무 요청도 보내지 않는다.
struct StudioDevelopmentView: View {
    @ObservedObject var model: AgentSettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("AI 개발실", systemImage: "sparkles").font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text("개발 작업은 AI 개발실 작업 화면에서 주제별로 진행해요.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(8)
    }
}
