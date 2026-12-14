import Darwin
import Foundation
import Virtualization

/// 작업 하나의 게스트를 띄우고 (제어 채널, 관측 채널) 기술자를 돌려준다. 끝나면 남는 것이 없어야 한다.
@MainActor protocol StudioGuestBackend: AnyObject {
    func launch(stopped: @escaping @Sendable (String) -> Void) async throws -> (control: Int32, observer: Int32)
    func shutdown() async
}

/// 작업별 장기 VM. 네트워크·저장 장치·공유 폴더 0개, 검증한 봉인 사본의 커널과 initramfs(root)만 읽기 전용으로 쓴다.
/// 채널: 제어 = vsock 4050(호스트가 접속), 관측 = virtio 콘솔 hvc0(게스트 관측 계정 전용, 호스트가 `ack <seq>` 응답),
/// 커널 콘솔 = hvc1(버림). 그 밖의 장치는 없다.
@MainActor final class StudioJobVM: StudioGuestBackend {
    static let controlPort: UInt32 = 4050
    static let commandLine = "console=hvc1 rdinit=/init quiet loglevel=4 panic=-1"

    private let runBase: URL
    private let seal: (URL) throws -> SealedImage
    private var runDirectory: URL?
    private var image: SealedImage?
    private var vm: VZVirtualMachine?
    private var watcher: StopWatcher?
    private var connection: VZVirtioSocketConnection?
    private var guestObserver: FileHandle?

    /// seal은 개인 폴더에 검증된 봉인 사본을 만든다. 제품은 `DevelopmentImage.verified(into:)`다.
    init(runBase: URL, seal: @escaping (URL) throws -> SealedImage = DevelopmentImage.verified(into:)) {
        self.runBase = runBase
        self.seal = seal
    }

    static func configuration(image: SealedImage, observer: FileHandle) throws -> VZVirtualMachineConfiguration {
        let configuration = VZVirtualMachineConfiguration()
        let loader = VZLinuxBootLoader(kernelURL: image.kernel)
        loader.initialRamdiskURL = image.root
        loader.commandLine = commandLine
        configuration.bootLoader = loader
        configuration.platform = VZGenericPlatformConfiguration()
        configuration.cpuCount = 2
        configuration.memorySize = 2048 << 20
        configuration.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
        let observerPort = VZVirtioConsoleDeviceSerialPortConfiguration()
        observerPort.attachment = VZFileHandleSerialPortAttachment(fileHandleForReading: observer,
                                                                   fileHandleForWriting: observer)
        // 커널 콘솔은 버린다. FileHandle.nullDevice는 첨부로 받지 않으므로 실제로 연 /dev/null을 쓴다.
        let discard = open("/dev/null", O_WRONLY | O_CLOEXEC)
        guard discard >= 0 else { throw IsolationError.devices }
        let consolePort = VZVirtioConsoleDeviceSerialPortConfiguration()
        consolePort.attachment = VZFileHandleSerialPortAttachment(
            fileHandleForReading: nil, fileHandleForWriting: FileHandle(fileDescriptor: discard, closeOnDealloc: true))
        configuration.serialPorts = [observerPort, consolePort]
        configuration.socketDevices = [VZVirtioSocketDeviceConfiguration()]
        configuration.networkDevices = []
        configuration.storageDevices = []
        configuration.directorySharingDevices = []
        configuration.consoleDevices = []
        configuration.graphicsDevices = []
        configuration.audioDevices = []
        configuration.keyboards = []
        configuration.pointingDevices = []
        configuration.memoryBalloonDevices = []
        return configuration
    }

    /// 부팅 전에 장치 구성을 다시 확인한다. 하나라도 어긋나면 부팅하지 않는다.
    static func checkDevices(_ configuration: VZVirtualMachineConfiguration, image: SealedImage) throws {
        guard let loader = configuration.bootLoader as? VZLinuxBootLoader,
              loader.kernelURL == image.kernel, loader.initialRamdiskURL == image.root,
              loader.commandLine == commandLine,
              configuration.networkDevices.isEmpty, configuration.storageDevices.isEmpty,
              configuration.directorySharingDevices.isEmpty, configuration.consoleDevices.isEmpty,
              configuration.graphicsDevices.isEmpty, configuration.audioDevices.isEmpty,
              configuration.keyboards.isEmpty, configuration.pointingDevices.isEmpty,
              configuration.memoryBalloonDevices.isEmpty,
              configuration.socketDevices.count == 1, configuration.serialPorts.count == 2
        else { throw IsolationError.devices }
        if #available(macOS 15, *), !configuration.usbControllers.isEmpty { throw IsolationError.devices }
    }

    func launch(stopped: @escaping @Sendable (String) -> Void) async throws -> (control: Int32, observer: Int32) {
        #if arch(arm64)
        guard VZVirtualMachine.isSupported else { throw IsolationError.unsupported }
        let directory = try StudioRunDirectory.create(in: runBase)
        runDirectory = directory
        let image = try seal(directory)
        self.image = image
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw IsolationError.devices }
        _ = fcntl(pair[0], F_SETFD, FD_CLOEXEC)
        _ = fcntl(pair[1], F_SETFD, FD_CLOEXEC)
        var one: Int32 = 1
        _ = setsockopt(pair[0], SOL_SOCKET, SO_NOSIGPIPE, &one, 4)
        let guestSide = FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)
        guestObserver = guestSide
        let hostObserver = pair[0]
        do {
            let configuration = try Self.configuration(image: image, observer: guestSide)
            try Self.checkDevices(configuration, image: image)
            try configuration.validate()
            try DevelopmentImage.verifySealed(image)
            let vm = VZVirtualMachine(configuration: configuration)
            let watcher = StopWatcher(stopped)
            vm.delegate = watcher
            self.vm = vm
            self.watcher = watcher
            try Task.checkCancellation()
            try await vm.start()
            guard let socket = vm.socketDevices.first as? VZVirtioSocketDevice else { throw IsolationError.devices }
            let deadline = ContinuousClock.now + .seconds(60)
            while connection == nil && ContinuousClock.now < deadline {
                try Task.checkCancellation()
                connection = try? await socket.connect(toPort: Self.controlPort)
                if connection == nil { try await Task.sleep(for: .milliseconds(250)) }
            }
            guard let connection else { throw IsolationError.timeout }
            let control = dup(connection.fileDescriptor)
            guard control >= 0 else { throw IsolationError.devices }
            _ = fcntl(control, F_SETFD, FD_CLOEXEC)
            return (control, hostObserver)
        } catch {
            close(hostObserver)
            throw error
        }
        #else
        throw IsolationError.unsupported
        #endif
    }

    /// VM 정지 → 봉인 사본 사후 해시 확인 → 개인 폴더 삭제. 여러 번 불러도 된다.
    func shutdown() async {
        connection?.close()
        connection = nil
        if let vm {
            if vm.canStop { try? await vm.stop() }
            vm.delegate = nil
        }
        vm = nil
        watcher = nil
        try? guestObserver?.close()
        guestObserver = nil
        if let image { _ = try? DevelopmentImage.verifySealed(image) }
        image = nil
        if let runDirectory { StudioRunDirectory.remove(runDirectory) }
        runDirectory = nil
    }

    private final class StopWatcher: NSObject, VZVirtualMachineDelegate {
        private let stopped: @Sendable (String) -> Void
        init(_ stopped: @escaping @Sendable (String) -> Void) { self.stopped = stopped }
        func guestDidStop(_ virtualMachine: VZVirtualMachine) { stopped("guest_stopped") }
        func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: any Error) { stopped("vm_error") }
    }
}
