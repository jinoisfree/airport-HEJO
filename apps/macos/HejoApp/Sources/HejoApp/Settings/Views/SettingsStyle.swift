import SwiftUI

/// 지연 로딩으로 늦게 만들어지는 행도 실제 배치 후 검색 위치로 이동한다.
struct SettingsRows: PreferenceKey {
    static let defaultValue: [SettingsAnchor: [CGRect]] = [:]
    static func reduce(value: inout [SettingsAnchor: [CGRect]], nextValue: () -> [SettingsAnchor: [CGRect]]) {
        value.merge(nextValue(), uniquingKeysWith: +)
    }
}

struct HighlightedSetting: PreferenceKey {
    static let defaultValue: SettingsAnchor? = nil
    static func reduce(value: inout SettingsAnchor?, nextValue: () -> SettingsAnchor?) {
        value = nextValue() ?? value
    }
}

private struct SettingsRow: ViewModifier {
    let anchor: SettingsAnchor
    @EnvironmentObject private var navigation: SettingsNavigation
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 5)
            .overlay {
                if navigation.target == anchor {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(palette.accent, lineWidth: 2)
                        .padding(-4)
                        .allowsHitTesting(false)
                        .preference(key: HighlightedSetting.self, value: anchor)
                }
            }
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(key: SettingsRows.self, value: [
                        anchor: [geometry.frame(in: .named("settings.viewport"))]
                    ])
                }
            }
            .id(anchor)
    }
}

extension View {
    func settingsAnchor(_ anchor: SettingsAnchor) -> some View {
        modifier(SettingsRow(anchor: anchor))
    }
}

struct SettingsPage<Content: View>: View {
    @EnvironmentObject private var navigation: SettingsNavigation
    @Environment(\.palette) private var palette
    @SettingsLocal private var rows: Set<SettingsAnchor> = []
    @ViewBuilder let content: Content

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(navigation.selected.menuTitle).font(.largeTitle.bold())
                    content
                }
                .frame(maxWidth: 900, alignment: .leading)
                .padding(.horizontal, 40)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
            .coordinateSpace(name: "settings.viewport")
            .onPreferenceChange(SettingsRows.self) { frames in
                let available = Set(frames.keys)
                if let target = navigation.target, available.contains(target), !rows.contains(target) {
                    reader.scrollTo(target, anchor: .center)
                }
                if rows != available { rows = available }
            }
            .onChange(of: navigation.revision) { _, _ in
                if let target = navigation.target, rows.contains(target) {
                    reader.scrollTo(target, anchor: .center)
                }
            }
        }
        .foregroundStyle(palette.ink)
        .toggleStyle(.switch)
    }
}

struct SettingsCard<Content: View>: View {
    @Environment(\.palette) private var palette
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).foregroundStyle(palette.dim)
            VStack(alignment: .leading, spacing: 10) { content }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.room, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(palette.line))
        }
    }
}
