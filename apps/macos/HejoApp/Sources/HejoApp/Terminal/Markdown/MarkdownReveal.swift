import Foundation

enum MarkdownReveal {
    static func count(_ blocks: [MarkdownBlock]) -> Int { 0 }
    static func visible(_ blocks: [MarkdownBlock], frame: RevealFrame) -> [RevealedBlock] { blocks.map { RevealedBlock(block: $0) } }
}
