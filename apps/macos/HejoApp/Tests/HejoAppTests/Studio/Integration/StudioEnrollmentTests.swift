import CryptoKit
import Foundation
import HejoCore
import Testing
@testable import HejoApp

/// 등록·해제 명령. 임시 폴더에서만 실행하고 관리자 권한을 쓰지 않는다.
struct StudioDeviceRegistryTests {
    let device = StudioDevice(P256.Signing.PrivateKey().publicKey)
    let phone: StudioPasskey

    /// 등록 값이 가질 수 있는 가장 긴 열쇠 번호와, `-`·`_`·`:`가 모두 든 값이다.
    init() throws {
        let id = Data(repeating: 0xFB, count: 1022) + Data([0xFF, 0xFF])
        let text = id.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        phone = try StudioPasskey(ConsentFixtures.phoneValue(id: text, origin: "https://hejo-1.example.com:8443"))
    }

    @Test func aWrongAccountMakesNoCommand() throws {
        for (uid, gid) in [(-1, 20), (501, -1), (4_294_967_295, 20), (501, 4_294_967_295)] {
            let ticket = try ConsentFixtures.ticket(uid: uid, gid: gid)
            for change in [StudioDeviceRegistry.Change.register(device), .registerPhone(phone), .remove(id: device.id)] {
                #expect(throws: StudioDeviceRegistry.Refusal.server) { try StudioDeviceRegistry.server.command(change, ticket: ticket) }
            }
        }
        // 정수가 아닌 번호는 응답을 읽는 데서 멈춘다.
        for value in [#""501""#, "501.5", "true", "null", #""0; /bin/rm""#] {
            let text = ConsentFixtures.ticketJSON(devices: []).replacingOccurrences(of: #""uid":501"#, with: #""uid":"# + value)
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(StudioConsentTicket.self, from: Data(text.utf8)) }
        }
    }

    @Test func aWrongKeyOrFingerprintMakesNoCommand() throws {
        let ticket = try ConsentFixtures.ticket()
        let key = try #require(Data(base64Encoded: device.publicKey))
        func fingerprint(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
        func named(_ data: Data) -> StudioDevice { StudioDevice(id: fingerprint(data), publicKey: data.base64EncodedString()) }
        let offCurve = key.prefix(1) + Data(repeating: 1, count: 64)
        let wrong = [
            StudioDevice(id: device.id.uppercased(), publicKey: device.publicKey),
            StudioDevice(id: String(device.id.dropLast()), publicKey: device.publicKey),
            StudioDevice(id: device.id + "\n", publicKey: device.publicKey),
            StudioDevice(id: "../" + device.id.dropFirst(3), publicKey: device.publicKey),
            // 짝이 맞지 않는 지문
            StudioDevice(id: StudioDevice(P256.Signing.PrivateKey().publicKey).id, publicKey: device.publicKey),
            StudioDevice(id: device.id, publicKey: device.publicKey + "\n"),
            StudioDevice(id: device.id, publicKey: "'; /bin/rm -rf /tmp/x; '"),
            StudioDevice(id: device.id, publicKey: ""),
            named(key.dropFirst()), named(key + Data([0])), named(Data([2]) + key.dropFirst()), named(offCurve)
        ]
        for device in wrong {
            #expect(throws: StudioDeviceRegistry.Refusal.device, "\(device)") {
                try StudioDeviceRegistry.server.command(.register(device), ticket: ticket)
            }
        }
        for id in ["", "*", "../x", device.id.uppercased(), device.id + " /", device.id + "\n", String(device.id.dropLast())] {
            #expect(throws: StudioDeviceRegistry.Refusal.device, "\(id)") {
                try StudioDeviceRegistry.server.command(.remove(id: id), ticket: ticket)
            }
        }
    }

    @Test func aFullRegistryMakesNoRegistration() throws {
        let full = try ConsentFixtures.ticket(devices: ConsentFixtures.others(16))
        #expect(throws: StudioDeviceRegistry.Refusal.full) {
            try StudioDeviceRegistry.server.command(.register(device), ticket: full)
        }
        // 자리를 비우는 해제는 넘쳐도 된다. 이미 등록된 기기를 다시 등록하는 것은 대수를 늘리지 않는다.
        let over = try ConsentFixtures.ticket(devices: ConsentFixtures.others(17))
        _ = try StudioDeviceRegistry.server.command(.remove(id: over.devices[0].id), ticket: over)
        let mine = try ConsentFixtures.ticket(devices: ConsentFixtures.others(15) + [device.id])
        _ = try StudioDeviceRegistry.server.command(.register(device), ticket: mine)

        // 한도는 맥과 아이폰을 합친 수다.
        #expect(throws: StudioDeviceRegistry.Refusal.full) {
            try StudioDeviceRegistry.server.command(.registerPhone(phone), ticket: full)
        }
        let mixed = try ConsentFixtures.ticket(devices: ConsentFixtures.others(15), phones: [phone.fingerprint])
        #expect(throws: StudioDeviceRegistry.Refusal.full) {
            try StudioDeviceRegistry.server.command(.register(device), ticket: mixed)
        }
        _ = try StudioDeviceRegistry.server.command(.registerPhone(phone), ticket: mixed)
    }

    @Test func commandsUseOnlySystemToolsAndDifferOnlyInRootAndPrivilege() throws {
        let ticket = try ConsentFixtures.ticket(devices: ConsentFixtures.others(2))
        let trial = StudioDeviceRegistry(root: "/tmp/hejo-fixture", asAdministrator: false)
        let changes: [(StudioDeviceRegistry.Change, id: String, content: String?)] = [
            (.register(device), device.id, device.publicKey), (.registerPhone(phone), phone.fingerprint, phone.line),
            (.remove(id: device.id), device.id, nil)
        ]
        for (change, id, content) in changes {
            let command = try StudioDeviceRegistry.server.command(change, ticket: ticket)
            #expect(command.hasPrefix("/usr/bin/sudo /bin/"))
            #expect(command.contains("/private/var/db/hejo-studio/501/Devices/\(id)"))
            for banned in ["$", "`", "\n", "\\", ";", "|", "~", "*", "hejo-repos", "scripts/", ".sh"] {
                #expect(!command.contains(banned), "\(banned)")
            }
            // 내용은 큰따옴표로 감싼 한 덩어리이고, 따옴표는 그 한 쌍과 sh에 주는 글을 감싼 한 쌍뿐이다.
            var outline = command
            if let content {
                #expect(command.filter { $0 == "\"" }.count == 2 && command.filter { $0 == "'" }.count == 2)
                #expect(command.components(separatedBy: " \"\(content)\" > ").count == 2)
                outline = command.replacingOccurrences(of: "\"\(content)\"", with: "content")
            }
            // 나머지 낱말은 절대 경로와 시스템 도구의 선택 사항뿐이다.
            let words = outline.replacingOccurrences(of: "'", with: "").split(separator: " ").map(String.init)
            var expectsTool = true
            for word in words {
                if expectsTool {
                    #expect(FileManager.default.isExecutableFile(atPath: word), "\(word)")
                    #expect(["/bin/", "/usr/bin/"].contains { word.hasPrefix($0) && !word.dropFirst($0.count).contains("/") })
                } else if word.contains("/") {
                    #expect(word.hasPrefix("/private/var/db/hejo-studio"), "\(word)")
                }
                expectsTool = word == "&&" || word == "/usr/bin/sudo" || word == "-c"
            }
            let plain = command.replacingOccurrences(of: "/usr/bin/sudo ", with: "").replacingOccurrences(of: "-o root -g 20 ", with: "")
                .replacingOccurrences(of: "/private/var/db/hejo-studio", with: "/tmp/hejo-fixture")
            #expect(plain == (try trial.command(change, ticket: ticket)))
        }
    }

    /// 복사한 글을 사용자의 셸에 붙여 넣은 것처럼 실행한다. PATH에 기대지 않는지도 함께 본다.
    @discardableResult
    private func run(_ command: String, shell: String) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-c", command]
        process.environment = ["PATH": "/nonexistent"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    private func mode(_ url: URL) throws -> Int {
        try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
    }

    @Test(arguments: ["/bin/zsh", "/bin/bash"], [false, true])
    func commandsRegisterTwiceAndRemove(_ shell: String, isPhone: Bool) throws {
        let change = isPhone ? StudioDeviceRegistry.Change.registerPhone(phone) : .register(device)
        let id = isPhone ? phone.fingerprint : device.id, content = isPhone ? phone.line : device.publicKey
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent("hejo-devices-\(UUID().uuidString)")
        try manager.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: base) }
        let registry = StudioDeviceRegistry(root: base.path + "/registry", asAdministrator: false)
        let ticket = try ConsentFixtures.ticket(uid: Int(getuid()), gid: Int(getgid()))
        let folder = base.appendingPathComponent("registry/\(getuid())/Devices"), file = folder.appendingPathComponent(id)
        let register = try registry.command(change, ticket: ticket)
        for _ in 0..<2 {
            #expect(try run(register, shell: shell) == 0)
            #expect(try manager.contentsOfDirectory(atPath: folder.path) == [id])
            #expect(try Data(contentsOf: file) == Data(content.utf8))
            var info = stat()
            #expect(lstat(file.path, &info) == 0)
            #expect(info.st_mode == S_IFREG | 0o440 && info.st_nlink == 1)
            for part in [folder, folder.deletingLastPathComponent(), base.appendingPathComponent("registry")] {
                #expect(try mode(part) == 0o755)
            }
        }
        // 이미 있는 폴더의 권한은 그대로 둔다.
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: base.appendingPathComponent("registry").path)
        #expect(try run(register, shell: shell) == 0)
        #expect(try mode(base.appendingPathComponent("registry")) == 0o700)

        let remove = try registry.command(.remove(id: id), ticket: ticket)
        for _ in 0..<2 {
            #expect(try run(remove, shell: shell) == 0)
            #expect(try manager.contentsOfDirectory(atPath: folder.path).isEmpty)
        }
        // 중간에 멈추면 기기 이름의 파일이 생기지 않는다.
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        #expect(try run(register, shell: shell) != 0)
        #expect(try manager.contentsOfDirectory(atPath: folder.path).isEmpty)
    }
}

/// 설정 > AI 개발실의 등록·해제 화면이 하는 일.
@MainActor struct StudioEnrollmentTests {
    let keys = SoftwareConsentKeys()
    let server = PetScriptedServer()
    let clipboard = MockClipboard()
    let confirmation = MockConfirmation()

    private func screen(connected: Bool = true) -> StudioDevicesModel {
        let client = petPluginClient(server)
        let api = PluginSettingsAPI(plugin: { connected ? client : nil }, hermesStatus: { nil })
        let agents = AgentSettingsModel(api: api, confirmation: confirmation, studioSigner: StudioConsentSigner(keys: keys))
        return StudioDevicesModel(agents: agents, clipboard: clipboard)
    }

    @Test func registersInFourStepsAndUnregisters() async throws {
        let model = screen()
        server.registerDevices([])
        await model.load()
        // 화면을 여는 것만으로 열쇠를 만들지 않는다.
        #expect(model.enrollment == .notRegistered && model.device == nil && keys.creations == 0)
        model.copyRegistration()
        #expect(clipboard.copied.isEmpty)

        await model.register()
        await model.register()
        #expect(keys.creations == 1)
        let device = try #require(model.device)
        #expect(device == StudioDevice(try #require(try keys.publicKey())))
        model.copyRegistration()
        #expect(clipboard.copied == [try StudioDeviceRegistry.server.command(.register(device), ticket: ConsentFixtures.ticket())])

        await model.check()
        #expect(model.enrollment == .notRegistered && model.message?.contains("아직 등록되지 않았어요") == true)
        server.registerDevices([device.id])
        await model.check()
        #expect(model.enrollment == .ready && model.message == nil)

        // 묻는 창에서 취소하면 그대로다.
        confirmation.answers = [false, true]
        await model.unregister()
        #expect(model.enrollment == .ready)
        await model.unregister()
        #expect(confirmation.asked.count == 2)
        #expect(try keys.publicKey() == nil)
        #expect(model.device == nil && model.enrollment == .notRegistered)
        // 열쇠를 지운 뒤에도 서버 목록에 남은 지문으로 해제 명령을 다시 복사한다.
        #expect(model.message?.contains("Mac \(device.id.prefix(8))의 ‘해제 명령 복사’") == true)
        model.copyRemoval(of: try #require(model.ticket?.devices.first?.id))
        #expect(clipboard.copied.last == (try StudioDeviceRegistry.server.command(.remove(id: device.id), ticket: ConsentFixtures.ticket())))
        #expect(keys.signatures == 0 && server.changes.isEmpty)
    }

    /// 아이폰은 같은 화면에서 등록하고 같은 명령으로 해제한다. 아이폰만 등록돼 있으면 이 Mac은 아직 승인할 수 없다.
    @Test func registersAPhoneWithItsValue() async throws {
        let phone = try StudioPasskey(ConsentFixtures.phoneValue()), model = screen()
        server.registerDevices([])
        await model.load()
        model.copyPhoneRegistration("\n " + ConsentFixtures.phoneValue() + " \n")
        #expect(clipboard.copied == [try StudioDeviceRegistry.server.command(.registerPhone(phone), ticket: ConsentFixtures.ticket())])
        #expect(keys.creations == 0 && model.device == nil)

        await model.register()
        let mac = try #require(model.device)
        server.registerDevices([], phones: [phone.fingerprint])
        await model.check()
        #expect(model.enrollment == .notRegistered && model.message?.hasPrefix("이 Mac은 아직 등록되지 않았어요") == true)
        server.registerDevices([mac.id] + ConsentFixtures.others(1), phones: [phone.fingerprint])
        await model.check()
        #expect(model.enrollment == .ready)
        #expect(model.ticket?.devices.map(model.name) == [
            "Mac \(mac.id.prefix(8)) · 이 Mac", "Mac 00000000", "아이폰 \(phone.fingerprint.prefix(8))"
        ])
        model.copyRemoval(of: phone.fingerprint)
        #expect(clipboard.copied.last == (try StudioDeviceRegistry.server.command(.remove(id: phone.fingerprint), ticket: ConsentFixtures.ticket())))
        #expect(keys.signatures == 0 && server.changes.isEmpty)
    }

    @Test func aWrongPhoneValueShowsTheReasonInsteadOfACommand() async throws {
        let model = screen(), value = ConsentFixtures.phoneValue()
        server.registerDevices([])
        await model.load()
        var offCurve = try #require(Data(base64Encoded: String(value.split(separator: " ")[1])))
        offCurve[64] ^= 1
        let wrong: [(reason: String, values: [String])] = [
            ("모양이", ["", "HEJO-passkey-v1", value + " mac", value + "\n" + value, String(value.dropFirst(16)), "등록 값: " + value,
                    value.replacingOccurrences(of: "v1", with: "v2"), value.replacingOccurrences(of: " ", with: "  ")]),
            ("공개키가", [offCurve.base64EncodedString(), "'", "$(id)", "Y3JlZA=="].map { ConsentFixtures.phoneValue(key: $0) }),
            ("열쇠 번호가", ["", "Y3JlZA==", "+/+/", "$(id)", "`id`", "a\"b", "a';id;'"].map { ConsentFixtures.phoneValue(id: $0) }),
            ("HEJO 주소가", ["http://hejo.example.com", "https://hejo.example.com/", "https://Hejo.example.com", "https://127.0.0.1",
                         "https://hejo.example.com'", "https://hejo.example.com\"", "https://hejo.example.com;id",
                         "https://$(id).example.com", "https://hejo.example.com\\"].map { ConsentFixtures.phoneValue(origin: $0) })
        ]
        for (reason, values) in wrong {
            for value in values {
                model.copyPhoneRegistration(value)
                #expect(clipboard.copied.isEmpty, "\(value)")
                #expect(model.message?.hasPrefix("등록 값의 \(reason) 올바르지 않아 명령을 만들지 않았어요.") == true, "\(value): \(model.message ?? "")")
            }
        }
    }

    @Test func aFullRegistryShowsTheReasonInsteadOfACommand() async throws {
        let model = screen()
        server.registerDevices(ConsentFixtures.others(16))
        await model.register()
        model.copyRegistration()
        #expect(clipboard.copied.isEmpty && model.message == StudioDeviceRegistry.Refusal.full.text)
        // 넘치면 이 Mac이 목록에 있어도 승인할 수 없다.
        server.registerDevices(ConsentFixtures.others(16) + [try #require(model.device).id])
        await model.check()
        #expect(model.enrollment == .tooManyDevices)
    }

    @Test func aWrongAccountShowsTheReasonInsteadOfACommand() async throws {
        let model = screen()
        server.registerDevices([], uid: -1)
        await model.register()
        model.copyRegistration()
        #expect(clipboard.copied.isEmpty && model.message == StudioDeviceRegistry.Refusal.server.text)
    }

    @Test func aFailedReadIsNotShownAsUnregistered() async throws {
        let model = screen()
        server.override { $0.path.hasSuffix("/studio/consent") ? (503, "{}") : nil }
        await model.load()
        #expect(model.enrollment == nil && model.message?.contains("읽지 못했어요") == true)
        let offline = screen(connected: false)
        await offline.load()
        #expect(offline.enrollment == nil && offline.message?.contains("서버에 연결하면") == true)
    }
}
