import SwiftUI

/// 예약이 하나도 없을 때. 견본 문장을 누르면 채워진 창이 열린다.
struct ScheduleEmptyView: View {
    struct Example: Identifiable, Equatable {
        let title: String
        let when: String
        /// 창에 채울 문장. 일정은 창이 읽는다.
        let text: String
        var id: String { title }
    }

    let staff: [ScheduleStaff]
    let canChange: Bool
    let send: ScheduleSend
    @Environment(\.palette) private var palette

    static let examples = [
        Example(title: "아침 브리핑", when: "매일 오전 7:00", text: "매일 아침 7시에 오늘 일정, 날씨, 급한 메일을 정리해 줘"),
        Example(title: "중요한 메일만 알림", when: "3시간마다", text: "3시간마다 메일을 보고 답이 급한 것만 알려 줘"),
        Example(title: "한 주 정리", when: "매주 일 오후 6:00", text: "매주 일요일 오후 6시에 이번 주에 한 일과 남은 일을 정리해 줘"),
        Example(title: "관심 소식 모음", when: "평일 오후 6:00", text: "평일 오후 6시에 관심 분야의 새 소식 다섯 개를 골라 줘"),
        Example(title: "가격 지켜보기", when: "6시간마다", text: "6시간마다 이 상품 가격을 보고 내려가면 알려 줘: "),
        Example(title: "내는 날 알림", when: "매월 25일 오전 10:00", text: "매월 25일 오전 10시에 관리비 낼 날이라고 알려 줘"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            Text("아직 예약이 없어요").font(.system(size: 17, weight: .bold)).foregroundStyle(palette.ink)
                .accessibilityAddTraits(.isHeader)
            Text("정해 둔 시간에 직원이 알아서 일하고 결과를 대화로 보내요.\n아래 견본으로 시작하거나 헤드에게 말로 부탁해도 돼요.")
                .foregroundStyle(palette.dim).multilineTextAlignment(.center).padding(.top, 6)
            HStack(spacing: 8) {
                SchedulePill(title: "새 예약", symbol: "plus", prominent: true, id: "schedule.empty.new") {
                    send(.newSchedule(text: "", profile: nil))
                }
                SchedulePill(title: "헤드에게 말하기", id: "schedule.empty.talk") { send(.talkToHead) }
            }
            .disabled(!canChange)
            .padding(.top, 18)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(236), spacing: 10), count: 3), spacing: 10) {
                ForEach(Array(Self.examples.enumerated()), id: \.element.id) { index, example in
                    card(example, id: "schedule.empty.example.\(index)")
                }
            }
            .disabled(!canChange)
            .padding(.top, 26)
            Button { send(.selectTab(.templates)) } label: {
                Text("견본 16개 모두 보기").foregroundStyle(palette.ink).underline().padding(.horizontal, 8).frame(height: 28)
            }
            .buttonStyle(.hejo)
            .accessibilityIdentifier("schedule.empty.templates")
            .padding(.top, 12)
        }
        .font(.system(size: 13))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func card(_ example: Example, id: String) -> some View {
        Button { send(.newSchedule(text: example.text, profile: nil)) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(example.title).fontWeight(.semibold).foregroundStyle(palette.ink)
                Text(example.when).font(.system(size: 12)).foregroundStyle(palette.dim)
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.hejo(.row))
        .roomBox(radius: 12)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .help(example.text)
        .accessibilityLabel("\(example.title), \(example.when)")
        .accessibilityHint("문장이 채워진 새 예약 창을 열어요")
        .accessibilityIdentifier(id)
    }
}
