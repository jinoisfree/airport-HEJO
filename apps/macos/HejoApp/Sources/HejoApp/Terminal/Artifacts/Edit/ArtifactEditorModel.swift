import AppKit
import Observation

/// 문단에 들어갈 때 커서를 둘 자리.
enum ArtifactCaret: Equatable {
    case offset(Int)
    /// 첫 줄·마지막 줄에서 가로 위치가 가장 가까운 곳(위·아래 방향키).
    case firstLine(x: CGFloat)
    case lastLine(x: CGFloat)

    static let end = ArtifactCaret.offset(.max)
}

/// 문서 편집기의 상태. 글자를 칠 때는 고치는 문단만 바꾸고, 그 문단을 떠날 때 문서를 한 번 다시 나눈다.
@MainActor @Observable
final class ArtifactEditorModel {
    /// 글을 바꾼 일 하나. 문서 전체의 자리로 적어 문단을 오가도 이어서 되돌린다.
    private struct Step {
        var offset: Int
        var removed: [UInt8]
        var inserted: [UInt8]
        var caretBefore: Int
        var caretAfter: Int

        init?(from old: String, to new: String, caretBefore: Int, caretAfter: Int) {
            let a = Array(old.utf8), b = Array(new.utf8)
            let shared = min(a.count, b.count)
            var front = 0
            while front < shared, a[front] == b[front] { front += 1 }
            guard front < a.count || front < b.count else { return nil }
            var back = 0
            while back < shared - front, a[a.count - 1 - back] == b[b.count - 1 - back] { back += 1 }
            offset = front
            removed = Array(a[front..<(a.count - back)])
            inserted = Array(b[front..<(b.count - back)])
            self.caretBefore = caretBefore
            self.caretAfter = caretAfter
        }
    }

    private enum EditKind { case insert, delete }
    private static let undoLimit = 500

    /// 마지막으로 나눈 문서. 고치는 문단의 새 글은 아직 들어 있지 않다.
    private(set) var document = ArtifactSegments()
    private(set) var activeID: Int?
    /// 글자를 칠 때마다 오른다(입력칸의 높이를 다시 잰다).
    private(set) var revision = 0
    /// 입력칸의 글과 커서를 이쪽에서 바꿀 때마다 오른다.
    private(set) var push = 0
    /// 화면 밖일 수 있는 문단으로 옮길 때마다 오른다.
    private(set) var reveal = 0

    /// 입력칸의 글(줄바꿈은 `\n`).
    @ObservationIgnored private(set) var draft = ""
    /// 지금까지 고친 문서 전체.
    @ObservationIgnored private(set) var output = ""
    /// 입력칸이 커서를 받으면 비운다.
    @ObservationIgnored var pendingCaret: ArtifactCaret?
    @ObservationIgnored var write: (String) -> Void = { _ in }
    /// 고치는 문단이 없을 때 키를 받는 뷰.
    @ObservationIgnored weak var restingView: NSView?

    @ObservationIgnored private var activeIndex: Int?
    @ObservationIgnored private var original = ""
    @ObservationIgnored private var head = ""
    @ObservationIgnored private var tail = ""
    @ObservationIgnored private var without = ""
    /// 고치는 문단이 문서에 들어간 글. 비어서 빠졌으면 `nil`.
    @ObservationIgnored private var emitted: String?
    @ObservationIgnored private var dropped = 0
    /// 마지막 고침이 문단 앞뒤의 빈 줄만 바꿔 문서에는 나타나지 않았는가(되돌리기가 이것부터 지운다).
    @ObservationIgnored private var onlyBlankLines = false

    @ObservationIgnored private var undoSteps: [Step] = []
    @ObservationIgnored private var redoSteps: [Step] = []
    /// 한 번에 되돌릴, 이어서 친 글의 시작.
    @ObservationIgnored private var group: (before: String, caret: Int)?
    @ObservationIgnored private var lastKind: EditKind?
    @ObservationIgnored private var lastEnd = 0
    @ObservationIgnored private var editStart = 0

    // MARK: 문단 오가기

    func open(_ id: Int, caret: ArtifactCaret) {
        guard id != activeID, let index = document.blocks.firstIndex(where: { $0.id == id }) else { return }
        open(index: index, caret: caret, reveals: false)
    }

    /// 옆 문단으로 옮긴다. 옆이 없으면 `false`.
    @discardableResult
    func move(_ offset: Int, caret: ArtifactCaret) -> Bool {
        guard let activeIndex, document.blocks.indices.contains(activeIndex + offset) else { return false }
        open(index: activeIndex + offset, caret: caret, reveals: true)
        return true
    }

    /// 고치는 문단이 없을 때 키보드로 들어간다. 빈 문서면 첫 문단을 만든다.
    func enter(fromEnd: Bool = false) {
        guard activeID == nil else { return }
        guard !document.blocks.isEmpty else { return add() }
        open(index: fromEnd ? document.blocks.count - 1 : 0, caret: .end, reveals: true)
    }

    /// 문서 끝에 새 문단을 만들어 고친다. 아무것도 쓰지 않으면 문서는 그대로다.
    func add() {
        commit()
        document.appendEmpty()
        activate(document.blocks.count - 1, caret: .end, reveals: true)
    }

    /// 문단 고치기를 마친다.
    func finish() {
        commit()
        rest()
    }

    private func open(index: Int, caret: ArtifactCaret, reveals: Bool) {
        // 떠나는 문단 때문에 문서가 다시 나뉘면 번호가 달라지므로 자리로 찾는다.
        var place = document.start(of: index)
        if let activeIndex, index > activeIndex {
            place += output.utf8.count - (head.utf8.count + document.blocks[activeIndex].text.utf8.count + tail.utf8.count)
        }
        commit()
        guard let found = document.locate(place) else { return rest() }
        var caret = caret
        if case .offset(let offset) = caret, offset != .max { caret = .offset(found.caret + offset) }
        activate(found.index, caret: caret, reveals: reveals)
    }

    private func activate(_ index: Int, caret: ArtifactCaret, reveals: Bool) {
        attach(index)
        let block = document.blocks[index]
        original = ArtifactSegments.shown(block.text)
        draft = original
        emitted = block.text.isEmpty ? nil : block.text
        dropped = 0
        onlyBlankLines = false
        lastKind = nil
        activeID = block.id
        pendingCaret = caret
        push += 1
        if reveals { reveal += 1 }
    }

    private func attach(_ index: Int) {
        activeIndex = index
        (head, tail) = document.surroundings(of: index)
        without = document.text(removing: index)
    }

    /// 고치던 문단을 문서에 넣는다.
    private func commit() {
        guard let activeIndex else { return }
        closeGroup()
        if emitted != document.blocks[activeIndex].text {
            document = ArtifactSegments(output).keepingIDs(of: document)
        }
        self.activeIndex = nil
        activeID = nil
        pendingCaret = nil
        onlyBlankLines = false
    }

    private func rest() {
        guard let view = restingView, let window = view.window, window.firstResponder is ArtifactParagraphTextView else { return }
        window.makeFirstResponder(view)
    }

    // MARK: 글자 치기

    /// 글이 바뀌기 직전. 앞의 고침과 이어지지 않으면 되돌리기 묶음을 새로 시작한다.
    func willEdit(_ range: NSRange, replacement: String, composing: Bool) {
        let kind: EditKind = replacement.isEmpty && !composing ? .delete : .insert
        let follows = switch kind {
        case .insert: NSMaxRange(range) == lastEnd && (range.length == 0 || composing)
        case .delete: NSMaxRange(range) == lastEnd || range.location == lastEnd
        }
        if kind != lastKind || !follows { closeGroup() }
        editStart = NSMaxRange(range)
        lastKind = kind
        lastEnd = range.location + replacement.utf16.count
    }

    /// 입력칸의 글이 바뀌었다.
    func edit(_ text: String) {
        guard activeIndex != nil, text != draft else { return }
        if group == nil { group = (output, place(ofCaret: editStart)) }
        redoSteps = []
        let addsLine = text.utf8.count > draft.utf8.count && text.utf16.prefix(lastEnd).last == 0x0A
        draft = text
        let trimmed = ArtifactSegments.trimmed(text)
        let previous = emitted
        defer { onlyBlankLines = emitted == previous }
        dropped = trimmed.dropped
        if trimmed.text.isEmpty {
            emitted = nil
        } else if text == original, let activeIndex {
            emitted = document.blocks[activeIndex].text
        } else {
            emitted = document.newline == "\n" ? trimmed.text : trimmed.text.replacingOccurrences(of: "\n", with: document.newline)
        }
        output = emitted.map { head + $0 + tail } ?? without
        write(output)
        revision += 1
        if addsLine { closeGroup() }
    }

    private func place(ofCaret caret: Int) -> Int {
        head.utf8.count + (emitted.map { ArtifactSegments.byte(in: $0, caret: caret - dropped) } ?? 0)
    }

    // MARK: 되돌리기

    var canUndo: Bool { group != nil || onlyBlankLines || !undoSteps.isEmpty }
    var canRedo: Bool { !redoSteps.isEmpty }

    /// 다음 고침은 따로 되돌린다(붙여넣기·잘라내기).
    func closeGroup() {
        guard let group else { return }
        self.group = nil
        guard let step = Step(from: group.before, to: output, caretBefore: group.caret, caretAfter: place(ofCaret: lastEnd)) else { return }
        undoSteps.append(step)
        if undoSteps.count > Self.undoLimit { undoSteps.removeFirst() }
    }

    func undo() {
        closeGroup()
        if onlyBlankLines {
            onlyBlankLines = false
            draft = ArtifactSegments.shown(emitted ?? "")
            pendingCaret = .offset(max(0, editStart - dropped))
            dropped = 0
            lastKind = nil
            push += 1
            return
        }
        guard let step = undoSteps.popLast() else { return }
        redoSteps.append(step)
        replace(step.inserted.count, at: step.offset, with: step.removed, caret: step.caretBefore)
    }

    func redo() {
        guard let step = redoSteps.popLast() else { return }
        undoSteps.append(step)
        replace(step.removed.count, at: step.offset, with: step.inserted, caret: step.caretAfter)
    }

    private func replace(_ count: Int, at offset: Int, with bytes: [UInt8], caret: Int) {
        var all = Array(output.utf8)
        all.replaceSubrange(offset..<(offset + count), with: bytes)
        output = String(decoding: all, as: UTF8.self)
        document = ArtifactSegments(output).keepingIDs(of: document)
        write(output)
        if let found = document.locate(caret) {
            activate(found.index, caret: .offset(found.caret), reveals: true)
        } else {
            activeIndex = nil
            activeID = nil
            rest()
        }
    }

    // MARK: 밖에서 바뀐 글

    /// 우리가 보낸 글이 그대로 돌아온 것이면 아무것도 하지 않는다. 고치던 문단이 새 글에도 그대로 있으면 계속 고친다.
    func reload(_ text: String) {
        guard text != output else { return }
        undoSteps = []
        redoSteps = []
        group = nil
        onlyBlankLines = false
        lastKind = nil
        if let activeIndex { document.setText(emitted ?? "", at: activeIndex) }
        document = ArtifactSegments(text).keepingIDs(of: document)
        output = text
        guard let activeID else { return }
        if let index = document.blocks.firstIndex(where: { $0.id == activeID }), document.blocks[index].text == emitted {
            attach(index)
            original = ArtifactSegments.shown(document.blocks[index].text)
        } else {
            activeIndex = nil
            self.activeID = nil
            pendingCaret = nil
            rest()
        }
    }
}
