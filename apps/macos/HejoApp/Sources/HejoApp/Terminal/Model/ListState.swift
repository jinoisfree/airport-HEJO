// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore

/// 화면이 읽는 목록 상태. HejoCore `PageLoaderState`는 바깥에서 빈 값을 만들 수 없어(공개 이니셜라이저 없음)
/// 같은 필드를 값 타입으로 옮겨 두고, 로더가 내는 스냅샷으로 갱신한다.
struct ListState<Item: Sendable>: Sendable {
    var items: [Item] = []
    var hasMoreAbove = false
    var hasMoreBelow = false
    var phase: PageLoadPhase = .idle
    var failure: PageLoadFailure?
    var generation = 0
    var counts: TopicCounts?
    var hasLoadedInitialPage = false

    init() {}

    init(_ state: PageLoaderState<Item>) {
        items = state.items
        hasMoreAbove = state.hasMoreAbove
        hasMoreBelow = state.hasMoreBelow
        phase = state.phase
        failure = state.failure
        generation = state.generation
        counts = state.counts
        hasLoadedInitialPage = state.hasLoadedInitialPage
    }
}
