// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import AppKit
import SwiftUI

/// 놓은 파일을 폴더와 나머지로 나눈다(폴더는 받지 않는다).
enum ChatDropFiles {
    static func split(_ urls: [URL]) -> (files: [URL], folders: [String]) {
        var files: [URL] = []
        var folders: [String] = []
        for url in urls {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                folders.append(url.lastPathComponent)
            } else {
                files.append(url)
            }
        }
        return (files, folders)
    }

    /// 받지 않은 폴더 안내 한 줄(기존 첨부 규칙의 문구). 폴더가 없으면 `nil`.
    static func folderNotice(_ folders: [String]) -> String? {
        guard let first = folders.first else { return nil }
        let name = folders.count == 1 ? first : "\(first) 외 \(folders.count - 1)개"
        return AttachmentRejection.notAFile(name: name).text
    }
}

/// 채팅 칸에 끌어 온 것의 종류(순수 판정). 파일이 있으면 파일이 먼저다(Finder는 파일과 함께 이름 글도 싣는다).
enum ChatDropContent: Equatable {
    case files([URL])
    case text(String)
    case none

    static func read(_ board: NSPasteboard) -> ChatDropContent {
        let urls = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if !urls.isEmpty { return .files(urls) }
        // 왼쪽 GATES의 프로젝트 고정 순서 끌기(`ProjectPins.dragPayload`)는 글이 아니다.
        if let text = board.string(forType: .string), !text.isEmpty, ProjectPins.projectID(fromDragPayload: text) == nil {
            return .text(text)
        }
        return .none
    }

    /// 받을 수 있으면 `.copy`. 보관된 주제(`enabled == false`)는 아무것도 받지 않는다.
    func operation(enabled: Bool) -> NSDragOperation {
        guard enabled else { return [] }
        if case .none = self { return [] }
        return .copy
    }

    /// 강조 테두리는 파일을 받을 수 있을 때만 보인다(글은 입력칸으로 들어가는 기존 동작이라 강조하지 않는다).
    func highlights(enabled: Bool) -> Bool {
        guard enabled, case .files = self else { return false }
        return true
    }
}

/// 채팅 칸 전체(메시지 목록과 입력창)를 덮는 끌어다 놓기 받는 곳. 클릭·스크롤은 통과시키고(`hitTest`가 `nil`)
/// 끌기만 받는다. 채팅 칸 맨 앞에 놓이므로 그 안쪽의 다른 놓기 처리보다 먼저 선택되어, 놓기 한 번은 여기서 한 번만 처리된다.
final class ChatDropView: NSView {
    static let acceptedTypes: [NSPasteboard.PasteboardType] = [.fileURL, .string]

    var isEnabled = true {
        didSet { if !isEnabled { setTargeted(false) } }
    }
    /// 참이면 끌기 유형을 등록하지 않아 덮인 뷰가 끌기를 직접 받는다(채팅 카드 뒷면의 개발실 입력창).
    /// `isEnabled`가 거짓인 '막힘'은 다르다: 등록한 채 받아 거절해야 놓은 파일이 아래 입력칸에 글로 들어가지 않는다.
    var passthrough = false {
        didSet {
            guard passthrough != oldValue else { return }
            if passthrough {
                setTargeted(false)
                unregisterDraggedTypes()
            } else {
                registerForDraggedTypes(Self.acceptedTypes)
            }
        }
    }
    var onTargetChange: ((Bool) -> Void)?
    /// 놓은 파일들(한 번 놓을 때 한 번).
    var onDropFiles: (([URL]) -> Void)?
    /// 놓은 글과 놓은 자리(창 좌표). 받았으면 `true`.
    var onDropText: ((String, NSPoint) -> Bool)?
    private(set) var isTargeted = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes(Self.acceptedTypes)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func setTargeted(_ value: Bool) {
        guard isTargeted != value else { return }
        isTargeted = value
        onTargetChange?(value)
    }

    private func evaluate(_ sender: NSDraggingInfo) -> NSDragOperation {
        let content = ChatDropContent.read(sender.draggingPasteboard)
        setTargeted(content.highlights(enabled: isEnabled))
        return content.operation(enabled: isEnabled)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { evaluate(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { evaluate(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { setTargeted(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { setTargeted(false) }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        ChatDropContent.read(sender.draggingPasteboard).operation(enabled: isEnabled) != []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        setTargeted(false)
        guard isEnabled else { return false }
        switch ChatDropContent.read(sender.draggingPasteboard) {
        case .files(let urls):
            // 폴더·크기·개수 검사와 오류 안내는 기존 첨부 규칙(`AttachmentRules`, `attachURLs`)이 한다.
            onDropFiles?(urls)
            return true
        case .text(let text):
            return onDropText?(text, sender.draggingLocation) ?? false
        case .none:
            return false
        }
    }

    /// 이 받는 곳이 덮고 있는 입력칸(놓은 글을 넣을 곳).
    func composerTextView() -> ComposerNSTextView? {
        guard let root = window?.contentView else { return nil }
        let area = convert(bounds, to: nil)
        func search(_ view: NSView) -> ComposerNSTextView? {
            if let text = view as? ComposerNSTextView, area.intersects(text.convert(text.bounds, to: nil)) { return text }
            for child in view.subviews { if let found = search(child) { return found } }
            return nil
        }
        return search(root)
    }
}

/// `ChatDropView`를 SwiftUI에 잇는다.
struct ChatDropZone: NSViewRepresentable {
    var enabled: Bool
    var passthrough = false
    var onTargetChange: (Bool) -> Void
    var onDropFiles: ([URL]) -> Void

    func makeNSView(context: Context) -> ChatDropView {
        let view = ChatDropView(frame: .zero)
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: ChatDropView, context: Context) {
        view.isEnabled = enabled
        view.passthrough = passthrough
        view.onTargetChange = onTargetChange
        view.onDropFiles = onDropFiles
        view.onDropText = { [weak view] text, point in
            view?.composerTextView()?.insertDroppedText(text, windowPoint: point) ?? false
        }
    }
}

/// 채팅 칸에 끌어다 놓기를 받게 하고, 파일을 받을 수 있을 때 강조 테두리를 그린다.
struct ChatDropModifier: ViewModifier {
    var enabled: Bool
    var passthrough = false
    var cornerRadius: CGFloat
    var onDropFiles: ([URL]) -> Void
    @Local private var targeted = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if targeted && enabled {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .strokeBorder(Color(hex: 0xF2A900), lineWidth: 2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .overlay {
                // 클릭·스크롤은 아래 목록·입력창으로 간다. 끌기는 AppKit이 등록된 뷰를 따로 찾으므로 그대로 받는다.
                ChatDropZone(enabled: enabled, passthrough: passthrough, onTargetChange: { targeted = $0 }, onDropFiles: onDropFiles)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    /// 채팅 칸(메시지 목록과 입력창 어디든)에 파일·글 끌어다 놓기를 받는다. `passthrough`면 받지 않고 덮인 뷰에 맡긴다.
    func chatDrop(enabled: Bool, passthrough: Bool = false, cornerRadius: CGFloat, onDropFiles: @escaping ([URL]) -> Void) -> some View {
        modifier(ChatDropModifier(enabled: enabled, passthrough: passthrough, cornerRadius: cornerRadius, onDropFiles: onDropFiles))
    }
}

/// 채팅 칸에 파일을 놓을 때마다 `attachURLs`로 넘긴 파일과 폴더 안내를 적는 상자(시험용, 기본은 없음). 화면 동작에는 영향이 없다.
final class ChatDropProbe: @unchecked Sendable {
    /// 놓기마다 `attachURLs`로 넘긴 파일(넘기지 않았으면 빈 배열).
    private(set) var drops: [[URL]] = []
    /// 놓기마다 보인 폴더 안내.
    private(set) var notices: [String?] = []

    func record(files: [URL], notice: String?) {
        drops.append(files)
        notices.append(notice)
    }

    /// `attachURLs`를 실제로 부른 횟수.
    var attachCalls: Int { drops.filter { !$0.isEmpty }.count }
}

private struct ChatDropProbeKey: EnvironmentKey {
    static let defaultValue: ChatDropProbe? = nil
}

extension EnvironmentValues {
    var chatDropProbe: ChatDropProbe? {
        get { self[ChatDropProbeKey.self] }
        set { self[ChatDropProbeKey.self] = newValue }
    }
}
