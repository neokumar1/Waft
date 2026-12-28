import Foundation
import WaftCore

/// What Waft can ask of its helper. Tests use a pretend one.
protocol FanHelper: Sendable {
    /// Nil means the helper couldn't be reached.
    func setSpeeds(_ rpm: [Double]) async -> FanControlState?
    func release() async
    /// Starts the helper ahead of the first click, which would otherwise wait for it to launch.
    func wake() async
    /// With no connection and no fans to hold, the helper exits by itself.
    func disconnect() async
    /// Whether the helper made room for another version of itself.
    func update(to program: Data) async -> Bool
}

/// Talks to the root helper. launchd starts the helper on the first message.
actor FanClient: FanHelper {
    private var connection: NSXPCConnection?
    /// How often Waft hung up by itself.
    private var goodbyes = 0

    func setSpeeds(_ rpm: [Double]) async -> FanControlState? {
        let before = goodbyes
        if let state = await send({ $0.setSpeeds(rpm, reply: $1) }) { return state }
        // The helper may have been on its way out, and launchd starts a new one for the second
        // try. Unless Waft hung up in the meantime, because then nobody is waiting for this.
        return goodbyes == before ? await send { $0.setSpeeds(rpm, reply: $1) } : nil
    }

    func release() async {
        guard connection != nil else { return }
        _ = await send { $0.returnToSystem(reply: $1) }
    }

    func update(to program: Data) async -> Bool {
        let isDone = await ask { $0.update(to: program, reply: $1) } == true
        // That one is gone, and the next message starts the new one.
        disconnect()
        return isDone
    }

    func wake() async { _ = await send { $0.status(reply: $1) } }

    func disconnect() {
        goodbyes += 1
        connection?.invalidate()
        connection = nil
    }

    private func send(_ message: (FanHelperProtocol, @escaping @Sendable (Data) -> Void) -> Void) async -> FanControlState? {
        await ask(message).flatMap { HelperReply(data: $0)?.state }
    }

    private func ask<Reply: Sendable>(_ message: (FanHelperProtocol, @escaping @Sendable (Reply) -> Void) -> Void) async -> Reply? {
        let connection = connection ?? makeConnection()
        self.connection = connection
        // Taking the fans can keep the helper busy for half a minute on some Macs. After this long it
        // isn't going to answer, and hanging up lets everyone who's waiting carry on.
        let limit = Task {
            try await Task.sleep(for: .seconds(45))
            // Also keeps setSpeeds from trying again, which would take as long once more.
            goodbyes += 1
            hangUp(connection)
        }
        defer { limit.cancel() }
        let reply: Reply? = await withCheckedContinuation { continuation in
            // XPC calls exactly one of these two.
            let proxy = connection.remoteObjectProxyWithErrorHandler { _ in continuation.resume(returning: nil) }
            guard let helper = proxy as? FanHelperProtocol else { return continuation.resume(returning: nil) }
            message(helper) { continuation.resume(returning: $0) }
        }
        if reply == nil { hangUp(connection) }
        return reply
    }

    private func hangUp(_ connection: NSXPCConnection) {
        connection.invalidate()
        // By now there may be a newer one, which works.
        if self.connection === connection { self.connection = nil }
    }

    private func makeConnection() -> NSXPCConnection {
        let connection = NSXPCConnection(machServiceName: HelperInfo.label, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: FanHelperProtocol.self)
        connection.activate()
        return connection
    }
}
