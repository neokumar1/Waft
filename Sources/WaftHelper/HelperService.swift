import FanControl
import Foundation
import IOKit
import IOKit.pwr_mgt
import OSLog
import WaftCore

final class FileMarker: ControlMarker {
    // /var/run is writable by root only and is emptied at startup, as are fan settings.
    private let path = "/var/run/dev.waft.helper.active"

    var isSet: Bool {
        get { access(path, F_OK) == 0 }
        set {
            if newValue { close(open(path, O_CREAT | O_WRONLY | O_NOFOLLOW, 0o600)) } else { unlink(path) }
        }
    }
}

/// Connects the fan rules to XPC, power events and termination.
/// All state is confined to `queue`.
final class HelperService: NSObject, NSXPCListenerDelegate, FanHelperProtocol, @unchecked Sendable {
    private static let idleExit: TimeInterval = 30

    private let queue = DispatchQueue(label: "dev.waft.helper")
    private let listener = NSXPCListener(machServiceName: HelperInfo.label)
    private let controller: FanController
    private var clients = 0
    private var idleSince: TimeInterval = 0
    private var timer: DispatchSourceTimer?
    private var signalSource: DispatchSourceSignal?
    private var powerPort: io_connect_t = 0
    private var powerNotifier: io_object_t = 0
    /// Nobody watches this process, so key moments go to macOS's own log:
    /// /usr/bin/log show --last 1h --predicate 'subsystem == "dev.waft.helper"'
    private let log = Logger(subsystem: HelperInfo.label, category: "fans")
    private var noted = FanControlState.system

    /// Seconds since the Mac started, not counting sleep. Unlike the time of day, nobody can change it.
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(clientRequirement: String) throws {
        let smc = try SMCConnection()
        let chip = MacIdentity.current(smc: smc).chip
        let coreKeys = SensorCatalog.scan(smc, chip: chip)
            .filter { $0.group == .cpu || $0.group == .gpu }
            .map(\.key)
        controller = FanController(smc: smc, marker: FileMarker()) {
            coreKeys.compactMap { smc.number($0) }.filter(SensorCatalog.plausible.contains).max()
        }
        super.init()
        listener.setConnectionCodeSigningRequirement(clientRequirement)
        listener.delegate = self
    }

    func run() {
        log.notice("Started")
        idleSince = now
        queue.sync { controller.recover() }
        watchTermination()
        watchPower()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(200))
        timer.setEventHandler { [self] in tick() }
        timer.activate()
        self.timer = timer
        listener.activate()
    }

    private func tick() {
        controller.tick(now: now)
        note("found while checking")
        if clients > 0 || controller.isControlling || controller.isReleasePending {
            idleSince = now
        } else if now - idleSince > Self.idleExit {
            log.notice("Nothing to do, stopping")
            exit(EXIT_SUCCESS)
        }
    }

    private func note(_ cause: StaticString) {
        guard controller.state != noted else { return }
        noted = controller.state
        log.notice("Fans: \(self.noted.rawValue, privacy: .public), \(String(describing: cause), privacy: .public)")
    }

    // MARK: - XPC

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: FanHelperProtocol.self)
        connection.exportedObject = self
        let closed = { [self] in
            queue.async { [self] in
                clients -= 1
                // Waft quit or crashed. Don't wait for the timeout.
                if clients == 0, controller.isControlling { controller.release() }
                note("Waft disconnected")
            }
        }
        connection.invalidationHandler = closed
        queue.sync { clients += 1 }
        connection.activate()
        return true
    }

    func status(reply: @escaping @Sendable (Data) -> Void) {
        queue.async { [self] in reply(HelperReply(state: controller.state).data) }
    }

    func setSpeeds(_ rpm: [Double], reply: @escaping @Sendable (Data) -> Void) {
        queue.async { [self] in
            reply(HelperReply(state: controller.setSpeeds(rpm, now: now)).data)
            note("Waft asked for speeds")
        }
    }

    func returnToSystem(reply: @escaping @Sendable (Data) -> Void) {
        queue.async { [self] in
            if controller.isControlling { controller.release() }
            reply(HelperReply(state: controller.state).data)
            note("Waft gave them back")
        }
    }

    func update(to program: Data, reply: @escaping @Sendable (Bool) -> Void) {
        nonisolated(unsafe) let connection = NSXPCConnection.current()
        queue.async { [self] in
            do {
                guard let requirement = CodeIdentity.sibling(HelperInfo.label), let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
                else { throw HelperUpdate.Refusal.notOurs }
                try HelperUpdate(place: URL(filePath: HelperInfo.binaryPath), requirement: requirement, version: version).install(program)
            } catch {
                log.error("Update refused: \(String(describing: error), privacy: .public)")
                return reply(false)
            }
            log.notice("Updated")
            reply(true)
            // The next message starts the new one. Waft has to hear about it first.
            guard let connection else { return stop() }
            connection.scheduleSendBarrierBlock { [self] in queue.async { [self] in stop() } }
        }
    }

    // MARK: - System events

    private func stop() {
        if controller.isControlling || controller.isReleasePending { controller.release() }
        note("asked to stop")
        // A failed exit makes launchd start the helper again to finish the job.
        exit(controller.isReleasePending ? EXIT_FAILURE : EXIT_SUCCESS)
    }

    private func watchTermination() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
        source.setEventHandler { [self] in stop() }
        source.activate()
        signalSource = source
    }

    private func watchPower() {
        var port: IONotificationPortRef?
        let context = Unmanaged.passUnretained(self).toOpaque()
        powerPort = IORegisterForSystemPower(context, &port, { context, _, message, argument in
            guard let context else { return }
            // Delivered on `queue`, set below.
            Unmanaged<HelperService>.fromOpaque(context).takeUnretainedValue()
                .powerChanged(message, Int(bitPattern: argument))
        }, &powerNotifier)
        if let port { IONotificationPortSetDispatchQueue(port, queue) }
    }

    private func powerChanged(_ message: UInt32, _ argument: Int) {
        // iokit_common_msg() values, which Swift can't import.
        let canSleep: UInt32 = 0xE000_0270, willSleep: UInt32 = 0xE000_0280, hasPoweredOn: UInt32 = 0xE000_0300
        switch message {
        case willSleep:
            controller.systemWillSleep()
            note("going to sleep")
            IOAllowPowerChange(powerPort, argument)
        case canSleep:
            IOAllowPowerChange(powerPort, argument)
        case hasPoweredOn:
            controller.systemDidWake()
            note("awake again")
        default:
            break
        }
    }
}
