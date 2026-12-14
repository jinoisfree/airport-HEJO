import Foundation
import Testing
@testable import HejoApp

struct StudioAttachmentsTests {
    private let valid = PendingFile(name: "sample.swift", mime: "text/plain", data: Data("let 수 = 1\n".utf8))

    @Test func rejectedEntryPreventsPartialSubmission() {
        let invalid = [
            PendingFile(name: "notes.md", mime: "text/plain", data: Data("ｐａｓｓｗｏｒｄ".utf8)),
            PendingFile(name: "notes.txt", mime: "text/plain", data: Data("user@example.com".utf8)),
            PendingFile(name: "notes.txt", mime: "text/plain", data: Data([0xff])),
            PendingFile(name: "notes.txt", mime: "text/plain", data: Data([65, 0, 66])),
            PendingFile(name: "notes.txt", mime: "text/plain", data: Data()),
            PendingFile(name: "notes.txt", mime: "image/png", data: valid.data),
            PendingFile(name: "picture.png", mime: "text/plain", data: valid.data)
        ]
        for file in invalid {
            var attachments = StudioAttachments()
            #expect(attachments.payload == [:])
            attachments.add(file)
            attachments.add(valid)
            #expect(attachments.names.count == 2)
            #expect(attachments.blocked)
            #expect(attachments.payload == nil)
            attachments.remove(0)
            #expect(!attachments.blocked)
            #expect(attachments.names == ["input-1.txt"])
            #expect(attachments.payload == ["input-1.txt": valid.data])
        }
    }

    @Test func boundedInput() {
        var attachments = StudioAttachments()
        var file = valid
        file.data = Data(String(repeating: "a ", count: 32768).utf8)
        for _ in 0..<4 { attachments.add(file) }
        #expect(attachments.payload?.count == 4)
        attachments.add(valid)
        #expect(attachments.payload == nil)
        attachments.remove(4)
        #expect(attachments.payload?.count == 4)

        attachments = StudioAttachments()
        file.data.append(65)
        attachments.add(file)
        #expect(attachments.payload == nil)
        attachments.remove(0)
        for _ in 0..<20 { attachments.add(valid) }
        #expect(attachments.payload?["input-20.txt"] == valid.data)
        attachments.add(valid)
        #expect(attachments.payload == nil)
        attachments.remove(20)
        #expect(attachments.payload?.count == 20)
    }

    @Test func fileSelectionKeepsOnlyCheckedBytes() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: folder) }
        let file = folder.appendingPathComponent("sample.md")
        let link = folder.appendingPathComponent("link.md")
        try valid.data.write(to: file)
        try manager.createSymbolicLink(at: link, withDestinationURL: file)
        var attachments = StudioAttachments()
        attachments.add([file, link, folder.appendingPathComponent("missing.txt")])
        try manager.removeItem(at: file)
        #expect(attachments.names.count == 3)
        #expect(attachments.payload == nil)
        attachments.remove(2)
        #expect(attachments.payload == nil)
        attachments.remove(1)
        #expect(attachments.payload == ["input-1.txt": valid.data])
    }
}
