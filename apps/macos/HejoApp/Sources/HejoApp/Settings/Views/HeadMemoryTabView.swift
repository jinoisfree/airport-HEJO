import SwiftUI

/// 설정 > 업무 관리 > 관제 기록부. 바깥 틀(제목과 검색 위치 표식)은 여기서, 기록부 화면은 터미널이 이어 준 것(`SettingsContext.headMemoryPanel`)을 그린다.
struct HeadMemoryTabView: View {
    /// 기록부 화면. 없으면(터미널에 잇기 전) 안내만 보인다.
    let panel: AnyView?
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(SettingsTab.headMemory.menuTitle).font(.largeTitle.bold())
                .settingsAnchor(.headMemory)
                .padding(.horizontal, 24).padding(.top, 18)
            Group {
                if let panel {
                    panel
                } else {
                    ContentUnavailableView("Hermes에 연결한 뒤 볼 수 있어요", systemImage: "bolt.horizontal.circle",
                        description: Text("연결되면 헤드가 정리한 기억을 여기서 찾고 고칠 수 있어요."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .coordinateSpace(name: "settings.viewport")
        .foregroundStyle(palette.ink)
    }
}
