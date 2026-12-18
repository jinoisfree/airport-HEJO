// Standalone companion to test_windows.py. Never reads any other window's contents.
import AppKit

let application = NSApplication.shared
_ = application.setActivationPolicy(.prohibited)
let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 250, height: 60),
                    styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
panel.isReleasedWhenClosed = false
panel.ignoresMouseEvents = true
panel.hidesOnDeactivate = false
panel.title = "HEJO test"
let document = NSTextView(frame: NSRect(x: 0, y: 0, width: 250, height: 60))
document.string = "control"
panel.contentView = document
panel.orderBack(nil)
guard panel.makeFirstResponder(document) else { exit(2) }

let initial = NSWorkspace.shared.frontmostApplication?.processIdentifier
var changed = false
var samples = 0
let timer = Timer.scheduledTimer(withTimeInterval: 0.025, repeats: true) { _ in
    MainActor.assumeIsolated {
        samples += 1
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != initial ||
            panel.firstResponder !== document || document.string != "control" {
            changed = true
        }
    }
}
let source = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: .main)
source.setEventHandler {
    let done = FileHandle.standardInput.availableData
    if done.isEmpty || done == Data("done\n".utf8) {
        panel.close()
        print("samples", samples, "stable", !changed, "frontmost available", initial != nil)
        exit(changed || samples == 0 || initial == nil ? 1 : 0)
    }
}
source.resume()
FileHandle.standardOutput.write(Data("ready\n".utf8))
application.run()
