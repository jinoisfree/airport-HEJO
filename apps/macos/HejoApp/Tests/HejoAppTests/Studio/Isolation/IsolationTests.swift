import CryptoKit
import Darwin
import Foundation
import Testing
import Virtualization
@testable import StudioIsolation

@Test func isolationRejectsTraversalAndAliases() throws {
    try GuestFiles.check(["src/a.py": Data()])
    for name in ["../file", "/file", "a//b", ".git/config", "a/../file", "a\\b"] {
        #expect(throws: IsolationError.self) { try GuestFiles.check([name: Data()]) }
    }
    #expect(throws: IsolationError.self) { try GuestFiles.check(["a": Data(), "A": Data()]) }
}

private func hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

private func component(_ seed: String) -> [String: String] {
    ["source": "https://example.com/\(seed)", "version": "1", "sha256": hex(Data(seed.utf8))]
}

private func manifest(_ object: [String: Any]) throws -> (Data, String) {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    return (data, hex(data))
}

private func developmentObject(kernel: Data = Data("kernel".utf8), root: Data = Data("root".utf8)) -> [String: Any] {
    ["purpose": "development-v2",
     "kernel": ["source": "https://example.com/k", "version": "1", "sha256": hex(kernel)],
     "root": ["source": "https://example.com/r", "version": "1", "sha256": hex(root)],
     "executor": component("executor"), "observer": component("observer")]
}

@Test func developmentManifestAcceptsOnlyDevelopmentV2() throws {
    let (good, pin) = try manifest(developmentObject())
    let parsed = try DevelopmentManifest.check(good, pin: pin)
    #expect(parsed.executor.version == "1" && parsed.root.sha256 == hex(Data("root".utf8)))

    var cases: [String: [String: Any]] = [:]
    var old = developmentObject()
    old.removeValue(forKey: "purpose")
    old.removeValue(forKey: "executor")
    old["paseo"] = component("paseo")
    old["provider"] = component("provider")
    cases["old format"] = old
    var mixed = developmentObject()
    mixed["paseo"] = component("paseo")
    cases["mixed"] = mixed
    var extra = developmentObject()
    extra["notes"] = "x"
    cases["extra top-level key"] = extra
    var extraField = developmentObject()
    var kernel = component("kernel")
    kernel["signature"] = "x"
    extraField["kernel"] = kernel
    cases["extra component key"] = extraField
    var missing = developmentObject()
    missing.removeValue(forKey: "executor")
    cases["missing executor"] = missing
    var wrongPurpose = developmentObject()
    wrongPurpose["purpose"] = "development-v1"
    cases["wrong purpose"] = wrongPurpose
    var noPurpose = developmentObject()
    noPurpose.removeValue(forKey: "purpose")
    cases["no purpose"] = noPurpose
    var badDigest = developmentObject()
    badDigest["observer"] = ["source": "s", "version": "1", "sha256": "ABC"]
    cases["bad digest format"] = badDigest
    var empty = developmentObject()
    empty["executor"] = ["source": "", "version": "1", "sha256": hex(Data())]
    cases["empty source"] = empty
    cases["tool-v1 as development"] = ["purpose": "tool-v1", "kernel": component("k"), "root": component("r"),
                                       "observer": component("o")]
    for (name, object) in cases {
        let (data, pin) = try manifest(object)
        #expect(throws: IsolationError.self, "\(name)") { try DevelopmentManifest.check(data, pin: pin) }
    }
    #expect(throws: IsolationError.self) { try DevelopmentManifest.check(good, pin: hex(Data("other".utf8))) }
    #expect(throws: IsolationError.self) { try DevelopmentManifest.check(good, pin: pin.uppercased()) }
}

@Test func toolManifestPathIsUnchanged() throws {
    let (tool, toolPin) = try manifest(["purpose": "tool-v1", "kernel": component("k"), "root": component("r"),
                                        "observer": component("o")])
    let parsed = try ImageManifest.checkTool(tool, pin: toolPin)
    #expect(parsed.purpose == "tool-v1" && parsed.observer?.sha256 == hex(Data("o".utf8)))
    let (development, developmentPin) = try manifest(developmentObject())
    #expect(throws: IsolationError.self) { try ImageManifest.checkTool(development, pin: developmentPin) }
    #expect(throws: IsolationError.self) { try ImageManifest.checkTool(tool, pin: developmentPin) }
    let (extra, extraPin) = try manifest(["purpose": "tool-v1", "kernel": component("k"), "root": component("r"),
                                          "observer": component("o"), "executor": component("e")])
    #expect(throws: IsolationError.self) { try ImageManifest.checkTool(extra, pin: extraPin) }
}

/// /tmp 아래 짧은 실제 경로(심볼릭 링크 없는 경로)의 0700 임시 폴더.
func shortTemporaryDirectory(_ prefix: String = "hkvm") throws -> URL {
    var template = Array("/private/tmp/\(prefix).XXXXXX".utf8CString)
    guard mkdtemp(&template) != nil else { throw IsolationError.devices }
    let path = String(decoding: template.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    return URL(fileURLWithPath: path, isDirectory: true)
}

private struct ImageFixture {
    let base, sealed: URL
    let pin: String
    let kernel = Data("kernel".utf8)
    let root = Data("root".utf8)

    init(_ object: [String: Any]? = nil) throws {
        let top = try shortTemporaryDirectory()
        base = top.appendingPathComponent("Images", isDirectory: true)
        sealed = top.appendingPathComponent("run", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: sealed, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let (data, pin) = try manifest(object ?? developmentObject())
        self.pin = pin
        try write("manifest.json", data)
        try write("Image", kernel)
        try write("root.img", root)
    }

    func write(_ name: String, _ data: Data, mode: Int = 0o444) throws {
        let url = base.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
        try data.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    func seal() throws -> SealedImage { try DevelopmentImage.seal(from: base, pin: pin, into: sealed) }
    func sealedNames() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: sealed.path)) ?? [] }
    func remove() { try? FileManager.default.removeItem(at: base.deletingLastPathComponent()) }
}

@Test func developmentImageBootsOnlyVerifiedSealedBytes() throws {
    let fixture = try ImageFixture()
    defer { fixture.remove() }
    let image = try fixture.seal()
    #expect(try Data(contentsOf: image.kernel) == fixture.kernel)
    #expect(try Data(contentsOf: image.root) == fixture.root)
    for url in [image.kernel, image.root] {
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o400)
    }
    // 검증 뒤 원본이 바뀌어도 부팅 대상(봉인 사본)은 검증한 바이트 그대로다.
    try fixture.write("root.img", Data("swapped".utf8))
    try DevelopmentImage.verifySealed(image)
    // 봉인 사본을 바꾸면 부팅 직전·종료 후 확인에서 걸린다.
    chmod(image.root.path, 0o600)
    try Data("tampered".utf8).write(to: image.root)
    chmod(image.root.path, 0o400)
    #expect(throws: IsolationError.self) { try DevelopmentImage.verifySealed(image) }
}

@Test(arguments: ["digest", "symlink", "writable", "hardlink", "manifest-symlink", "tool-v1", "missing"])
func developmentImageRejects(_ fault: String) throws {
    let tool: [String: Any] = ["purpose": "tool-v1", "kernel": component("k"), "root": component("r"),
                               "observer": component("o")]
    let fixture = try ImageFixture(fault == "tool-v1" ? tool : nil)
    defer { fixture.remove() }
    let root = fixture.base.appendingPathComponent("root.img")
    switch fault {
    case "digest": try fixture.write("root.img", Data("other".utf8))
    case "symlink":
        let real = fixture.base.deletingLastPathComponent().appendingPathComponent("real.img")
        try fixture.root.write(to: real)
        chmod(real.path, 0o444)
        try FileManager.default.removeItem(at: root)
        try FileManager.default.createSymbolicLink(at: root, withDestinationURL: real)
    case "writable": try fixture.write("root.img", fixture.root, mode: 0o644)
    case "hardlink":
        try FileManager.default.linkItem(at: root, to: fixture.base.deletingLastPathComponent().appendingPathComponent("l"))
    case "manifest-symlink":
        let manifestURL = fixture.base.appendingPathComponent("manifest.json")
        let moved = fixture.base.deletingLastPathComponent().appendingPathComponent("m.json")
        try FileManager.default.moveItem(at: manifestURL, to: moved)
        try FileManager.default.createSymbolicLink(at: manifestURL, withDestinationURL: moved)
    case "missing": try FileManager.default.removeItem(at: fixture.base.appendingPathComponent("Image"))
    default: break
    }
    #expect(throws: IsolationError.self) { try fixture.seal() }
    #expect(fixture.sealedNames().isEmpty)
}

@MainActor @Test func developmentVMHasNoNetworkStorageOrShares() throws {
    let fixture = try ImageFixture()
    defer { fixture.remove() }
    let image = try fixture.seal()
    var pair: [Int32] = [-1, -1]
    try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
    defer { close(pair[0]) }
    let observer = FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)
    let configuration = try StudioJobVM.configuration(image: image, observer: observer)
    try StudioJobVM.checkDevices(configuration, image: image)
    #expect(configuration.networkDevices.isEmpty && configuration.storageDevices.isEmpty)
    #expect(configuration.directorySharingDevices.isEmpty && configuration.socketDevices.count == 1)
    #expect(StudioJobVM.controlPort == 4050)
    configuration.networkDevices = [VZVirtioNetworkDeviceConfiguration()]
    #expect(throws: IsolationError.self) { try StudioJobVM.checkDevices(configuration, image: image) }
    configuration.networkDevices = []
    configuration.directorySharingDevices = [VZVirtioFileSystemDeviceConfiguration(tag: "share")]
    #expect(throws: IsolationError.self) { try StudioJobVM.checkDevices(configuration, image: image) }
}

@Test func runDirectorySweepRemovesOnlyDeadOwners() throws {
    let base = try shortTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: base) }
    chmod(base.path, 0o700)
    let dead = base.appendingPathComponent("run.999999.abcdef")
    let other = base.appendingPathComponent("keep.txt")
    try FileManager.default.createDirectory(at: dead, withIntermediateDirectories: false)
    try Data().write(to: other)
    let mine = try StudioRunDirectory.create(in: base)
    #expect(!FileManager.default.fileExists(atPath: dead.path))
    #expect(FileManager.default.fileExists(atPath: other.path) && FileManager.default.fileExists(atPath: mine.path))
    StudioRunDirectory.remove(mine)
    #expect(!FileManager.default.fileExists(atPath: mine.path))
}
