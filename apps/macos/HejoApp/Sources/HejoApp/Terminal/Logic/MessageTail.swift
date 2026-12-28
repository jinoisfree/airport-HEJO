/// 게으른 목록 밖, 목록 끝에 따로 두는 글. 연 뒤에 붙은 글과, 열 때 이미 쓰는 중이던 마지막 답이 든다. 없으면 모두 게으른 목록에 있다.
/// 행이 두 곳 사이를 옮겨 가면 새로 만들어져 움직임·펼친 줄·읽던 자리를 잃으므로, 한 번 정한 자리는 다시 받아도 그대로 둔다.
/// 예외는 하나다: 지난 글이 화면에 하나도 보이지 않을 때만 받아 둔 글을 모두 옮긴다(`takeOlder`). 보이던 글이 새로 만들어지지 않으므로
/// 잃을 것이 없다.
@MainActor final class MessageTail {
    private var older: Set<String> = []
    private var members: Set<String> = []

    /// 지난 글을 모두 끝쪽으로 옮긴다. 옮길 글이 없으면 거짓을 돌려준다.
    /// 일부만 옮기면 안 된다: 화면 밖에 남은 게으른 목록이 배치할 때마다 높이를 새로 어림해, 맨 아래로 내린 자리가 수천 pt씩 밀린다.
    func takeOlder() -> Bool {
        guard !older.isEmpty else { return false }
        members.formUnion(older)
        older = []
        return true
    }

    /// 끝에 따로 둘 첫 글의 자리(없으면 `ids.count`). 아래에 더 받을 글이 있으면 끝이 아니므로 모두 게으른 목록에 둔다.
    /// `lastGrows`는 마지막 글이 아직 쓰는 중인가다. 목록을 그릴 때마다 부른다. 같은 상태로 여러 번 불러도 결과가 같다.
    func start(in ids: [String], hasMoreBelow: Bool, lastGrows: Bool) -> Int {
        guard !hasMoreBelow, !ids.isEmpty else {
            older = []
            members = []
            return ids.count
        }
        // 지난 글과 끝쪽 글 사이에 끼어든 글(열 때부터 쓰는 중이던 답 앞의 내 글)도 연 뒤에 붙은 글이라 끝쪽에 둔다.
        // 게으른 목록에 넣으면 높이를 다시 어림해 보던 자리가 밀린다.
        let known = [ids.firstIndex(where: members.contains), ids.lastIndex(where: older.contains).map { $0 + 1 }].compactMap { $0 }
        let index = known.min() ?? ids.count - (lastGrows ? 1 : 0)
        older = Set(ids[..<index])
        members = Set(ids[index...])
        return index
    }
}
