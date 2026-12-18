import AppKit
import Testing
@testable import HejoApp

@MainActor
struct VaultResponseCopyTests {
    @Test func preservesExactResponseAndClearsLatestCopy() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let copy = VaultResponseCopy(pasteboard: board)
        #expect(copy.copy("first"))
        let response = "aB+/09=="
        #expect(copy.copy(response))
        let items = try #require(board.pasteboardItems)
        #expect(items.count == 1)
        let item = try #require(items.first)
        #expect(item.string(forType: .string) == response)
        #expect(item.types.contains(.init("org.nspasteboard.ConcealedType")))
        #expect(item.types.contains(.init("org.nspasteboard.TransientType")))

        copy.clear()
        #expect(board.string(forType: .string) == nil)
    }

    @Test func preservesLaterCopyEvenWithIdenticalText() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let copy = VaultResponseCopy(pasteboard: board)
        #expect(copy.copy("same"))
        board.clearContents()
        #expect(board.setString("same", forType: .string))
        let count = board.changeCount

        copy.clear()
        #expect(!copy.copy(""))
        #expect(board.changeCount == count)
        #expect(board.string(forType: .string) == "same")
    }
}
