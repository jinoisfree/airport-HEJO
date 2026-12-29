import AppKit
import Security
import SwiftUI

struct RecallCloudJob: Codable, Sendable {
    let ssd: RecallFolder
    let cloud: RecallFolder
    let archive: RecallArchive
    /// 외부 대화의 이력.
    var cycle = RecallCloudCycle()
    /// HEJO 자료의 이력. 이 값이 없는 옛 설정은 외부 대화만 올린다.
    var data: RecallCloudCycle?

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "hejo.app.recall.cloud",
         kSecAttrAccount as String: "backup-v1",
         kSecAttrSynchronizable as String: false]
    }

    private func save() throws {
        let data = try JSONEncoder().encode(self)
        let value = [kSecValueData as String: data]
        var result = SecItemUpdate(Self.query as CFDictionary, value as CFDictionary)
        if result == errSecItemNotFound {
            var item = Self.query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            result = SecItemAdd(item as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw RecallCloudError.keychain }
    }

    private static func load() throws -> Self {
        var read = query
        read[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(read as CFDictionary, &result) == errSecSuccess, let data = result as? Data
        else { throw RecallCloudError.keychain }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    static func disable() throws {
        // SSD가 빠져 있어도 끌 수 있어야 한다. 남은 표시는 서버가 한 번 더 알리게 할 뿐이다.
        if let job = try? load() { try? job.ssd.access(RecallBackupFiles.unmarkCloud) }
        let result = SecItemDelete(query as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw RecallCloudError.keychain }
    }

    static func enable(ssd: RecallFolder, cloud: RecallFolder, password: String) async throws {
        let job = try Self(ssd: ssd, cloud: cloud, archive: RecallArchive(password: password),
                           data: RecallCloudCycle())
        try job.save()
    }

    static func tick() async throws -> [String] {
        var job = try load()
        let cloud = job.cloud
        return await job.run(now: Date(), drive: { RecallICloudDrive(folder: cloud, kind: $0) },
                             save: { try $0.save() })
    }

    /// 자료를 차례로 올리고 결과를 자료마다 한 줄로 알린다. 한쪽의 오류가 다른 쪽을 막지 않는다.
    mutating func run(now: Date, drive: (RecallBackupKind) -> any RecallDrive,
                      save: (Self) throws -> Void) async -> [String] {
        var lines: [String] = []
        for kind in RecallBackupKind.allCases {
            guard var history = kind == .data ? data : cycle else {
                lines.append("HEJO 자료도 올리려면 자동 백업을 껐다 다시 켜세요")
                continue
            }
            do {
                try await history.run(now: now, calendar: Calendar(identifier: .gregorian), archive: archive,
                                      drive: drive(kind), source: { try ssd.source(kind) }) { state in
                    if kind == .data { data = state } else { cycle = state }
                    try save(self)
                }
                if kind == .data { try ssd.access(RecallBackupFiles.markCloud) }
                if let date = history.completed.map(\.date).max() {
                    lines.append("\(kind.title) · 최근 원격 검증을 마친 예약분 · \(date.formatted())")
                }
            } catch RecallCloudError.unapproved where kind == .conversations {
                // 승인한 외부 대화의 사본이 없으면 올릴 것도 알릴 것도 없다.
            } catch {
                lines.append("\(kind.title) · \(Self.notice(error))")
            }
        }
        return lines
    }

    static func notice(_ error: any Error) -> String {
        switch error as? RecallCloudError {
        case .pending: "업로드와 원격 확인을 기다리고 있어요. 1분 뒤 재시도합니다."
        case .keychain: "기기 키체인에서 백업 설정을 처리할 수 없어요."
        case .capacity: "iCloud에 올리지 못했어요. iCloud 로그인과 남은 공간을 확인하세요."
        case .unapproved: "SSD에 아직 백업이 없어요."
        default: "백업 처리를 멈췄어요. SSD 백업, iCloud 상태와 복구 암호를 확인하세요."
        }
    }

    static func stage(_ url: URL, ssd: RecallFolder, password: String) async throws -> String {
        let parent = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY)
        guard parent >= 0 else { throw RecallCloudError.storage }
        defer { close(parent) }
        let file = try RecallBackupFiles.read(url.lastPathComponent, in: parent, privateFile: false)
        return try ssd.access { try RecallBackupFiles.stage(file, password: password, in: $0, now: Date()) }
    }
}

@MainActor
final class RecallCloudController: ObservableObject {
    static let shared = RecallCloudController()
    private static let enabledKey = "recall.cloud.enabled"
    @Published private(set) var enabled = UserDefaults.standard.bool(forKey: enabledKey)
    @Published private(set) var busy = false
    @Published var message = ""
    private var timer: Task<Void, Never>?

    func start() {
        guard enabled, timer == nil else { return }
        timer = Task {
            while !Task.isCancelled {
                tick()
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
    }

    private func tick() {
        guard enabled, !busy else { return }
        perform { self.message = try await RecallCloudJob.tick().joined(separator: "\n") }
    }

    func enable(ssd: RecallFolder, cloud: RecallFolder, password: String) {
        perform {
            try await RecallCloudJob.enable(ssd: ssd, cloud: cloud, password: password)
            self.enabled = true
            UserDefaults.standard.set(true, forKey: Self.enabledKey)
            self.start()
        }
    }

    func disable() {
        timer?.cancel()
        timer = nil
        enabled = false
        UserDefaults.standard.removeObject(forKey: Self.enabledKey)
        perform {
            try RecallCloudJob.disable()
            self.message = "자동 백업을 껐어요. 기존 iCloud 파일은 남아 있어요."
        }
    }

    func stage(_ url: URL, ssd: RecallFolder, password: String) {
        perform {
            let name = try await RecallCloudJob.stage(url, ssd: ssd, password: password)
            self.message = "\(name) 준비 완료. 연결 상태를 다시 읽고 SSD 복원에서 서버 검증과 반영을 승인하세요."
        }
    }

    private func perform(_ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await work() } catch { message = RecallCloudJob.notice(error) }
        }
    }
}

struct RecallCloudView: View {
    @ObservedObject private var controller = RecallCloudController.shared
    @Local private var ssd: RecallFolder? = nil
    @Local private var cloud: RecallFolder? = nil
    @Local private var password = ""
    @Local private var confirmation = ""
    @Local private var consent = false
    @Local private var estimate = ""

    var body: some View {
        Group {
            VStack(alignment: .leading, spacing: 8) {
                Text("서버 Mac에서만 설정하세요. SSD에 있는 HEJO 자료와 승인한 외부 대화의 사본을 암호화해 iCloud에 올리고, 다시 받아 확인합니다. 켜면 바로 한 번 올리고 그 뒤에는 앱 실행 중 일요일 03시와 매월 1일 04시에 올려요. 자료마다 주간 2개와 월간 12개월을 보관하며 삭제한 대화도 만료 전까지 남을 수 있어요.")
                Text("복구 암호를 따로 보관하세요. 분실하면 복구할 수 없습니다. 파생 키는 이 Mac의 키체인에만 저장합니다.")
                Button(ssd == nil ? "서버 SSD의 recall/backups 선택…" : "복구 폴더 다시 선택…") { chooseSSD() }
                SecureField("복구 암호 12자 이상", text: $password)
                if controller.enabled {
                    Button("자동 백업 끄기 · 키체인 설정과 자동 정리 이력 삭제") { controller.disable() }
                } else {
                    SecureField("복구 암호 확인", text: $confirmation)
                    Button(cloud == nil ? "iCloud Drive 대상 폴더 선택…" : "iCloud 폴더 다시 선택…") {
                        guard let url = choose(directory: true) else { return }
                        consent = false
                        cloud = try? RecallFolder(url, onSSD: false)
                        if cloud == nil { controller.message = "iCloud Drive 안의 폴더를 선택하세요." }
                    }
                    Text(estimate)
                    Toggle("iCloud 전송과 검증 후 만료된 자동본 삭제에 동의합니다.", isOn: $consent)
                    Button("자동 백업 켜기") {
                        if let ssd, let cloud {
                            controller.enable(ssd: ssd, cloud: cloud, password: password)
                            clear()
                        }
                    }.disabled(!consent || cloud == nil || ssd == nil || password.count < 12 || confirmation != password)
                }
                Button("암호화 파일 선택 후 SSD에 새 복구본 만들기…") {
                    if let ssd, let url = choose(directory: false) {
                        controller.stage(url, ssd: ssd, password: password)
                        clear()
                    }
                }.disabled(ssd == nil || password.count < 12)
                Text("여기서는 외부 대화만 되살려요. HEJO 자료 파일(hejo-data-…)은 서버의 되살리기 명령으로 풀어요.").font(.caption)
                Text(controller.message).textSelection(.enabled)
                if controller.busy { ProgressView().controlSize(.small) }
            }.disabled(controller.busy).privacySensitive()
        }.onDisappear { clear() }
    }

    private func clear() {
        password = ""
        confirmation = ""
        consent = false
    }

    private func chooseSSD() {
        guard let url = choose(directory: true) else { return }
        consent = false
        ssd = try? RecallFolder(url, onSSD: true)
        guard let ssd else {
            estimate = ""
            controller.message = "등록한 외장 SSD의 전용 백업 폴더를 확인하세요."
            return
        }
        let sizes = RecallBackupKind.allCases.compactMap { kind in
            (try? ssd.access { try RecallBackupFiles.estimate(kind, in: $0) }).map {
                "\(kind.title) 약 \($0.formatted(.byteCount(style: .file)))"
            }
        }
        estimate = sizes.isEmpty
            ? "현재 SSD에 백업이 없어 크기를 계산할 수 없어요."
            : "현재 1회 업로드 및 재다운로드 각각 \(sizes.joined(separator: ", ")). 자료량에 따라 달라지며 iCloud 잔여 용량은 별도 확인하세요."
    }

    private func choose(directory: Bool) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = directory
        panel.canChooseFiles = !directory
        panel.showsHiddenFiles = true
        return panel.runModal() == .OK ? panel.url : nil
    }
}
