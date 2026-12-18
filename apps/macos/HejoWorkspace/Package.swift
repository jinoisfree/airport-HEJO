// swift-tools-version: 6.0
import PackageDescription
import Foundation

// Command Line Tools can omit the plugin path when building Swift Testing targets.
let plugins = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let testingFlags: [SwiftSetting] = FileManager.default.fileExists(atPath: plugins + "/libTestingMacros.dylib")
    ? [.unsafeFlags(["-plugin-path", plugins])] : []

let package = Package(
    name: "HejoWorkspace",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "WorkspaceProtocol"),
        .executableTarget(name: "WorkspaceWindow", dependencies: ["WorkspaceProtocol"]),
        .testTarget(name: "WorkspaceWindowTests", dependencies: ["WorkspaceWindow", "WorkspaceProtocol"],
                    swiftSettings: testingFlags)
    ],
    swiftLanguageModes: [.v5]
)
